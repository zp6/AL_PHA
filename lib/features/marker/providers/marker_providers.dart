import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';
import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/board/domain/board_type.dart';
import 'package:planyr/features/column/domain/board_column.dart';
import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/column/domain/weekly_columns.dart';
import 'package:planyr/features/marker/domain/marker.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/features/task/domain/task_state.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/preferences/providers/preferences_providers.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/features/task/providers/task_providers.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

part 'marker_providers.g.dart';

@riverpod
Stream<Map<String, Marker>> markersByBoard(
  MarkersByBoardRef ref,
  String boardId,
) {
  final repo = ref.watch(markerRepositoryProvider);
  return repo.watchByBoard(boardId).map((markers) {
    return {for (final m in markers) '${m.taskId}_${m.columnId}': m};
  });
}

/// Derived provider for a single cell marker, keyed off the
/// board-level markers map for granular rebuilds.
@riverpod
Marker? markerFromBoard(
  MarkerFromBoardRef ref,
  String boardId,
  String taskId,
  String columnId,
) {
  final markersAsync = ref.watch(markersByBoardProvider(boardId));
  return markersAsync.whenOrNull(
    data: (markers) => markers['${taskId}_$columnId'],
  );
}

/// Helper class for marker mutations. Access via ref.read.
@riverpod
MarkerActions markerActions(MarkerActionsRef ref) {
  return MarkerActions(ref);
}

class MarkerActions {
  final MarkerActionsRef _ref;
  static const _uuid = Uuid();

  MarkerActions(this._ref);

  void _scheduleSync() {
    try {
      final auth = _ref.read(authProvider);
      if (auth.user == null) return;
      _ref.read(syncProvider.notifier).scheduleSyncAfterWrite();
    } catch (_) {
      // Sync provider may not be initialized yet.
    }
  }

  /// Cycles a marker: empty → DOT → SLASH → X → empty.
  /// Migration column: empty → > → empty.
  /// When cycling to X, auto-fills `<` on later scheduled days.
  /// When cycling away from X, reverts `<` back to dots.
  Future<void> cycleMarker({
    required String boardId,
    required String taskId,
    required String columnId,
  }) async {
    final repo = _ref.read(markerRepositoryProvider);
    final existing = await repo.get(taskId, columnId);

    // Migration column only allows > toggle.
    if (await _isMigrationColumn(boardId, columnId)) {
      if (existing == null) {
        await repo.set(
          Marker(
            id: _uuid.v4(),
            taskId: taskId,
            columnId: columnId,
            boardId: boardId,
            symbol: MarkerSymbol.migratedForward,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
        await _migrateTaskToNextWeek(boardId: boardId, taskId: taskId);
      } else {
        await repo.remove(taskId, columnId);
        await _undoMigrateTask(boardId: boardId, taskId: taskId);
      }
      return;
    }

    if (existing == null) {
      await repo.set(
        Marker(
          id: _uuid.v4(),
          taskId: taskId,
          columnId: columnId,
          boardId: boardId,
          symbol: MarkerSymbol.cycleStart,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    } else {
      final wasX = existing.symbol == MarkerSymbol.x;
      final next = existing.symbol.nextInCycle;
      if (next == null) {
        await repo.remove(taskId, columnId);
      } else {
        await repo.set(
          existing.copyWith(symbol: next, updatedAt: DateTime.now().toUtc()),
        );
        if (next == MarkerSymbol.x) {
          await _autoFillDoneEarly(
            boardId: boardId,
            taskId: taskId,
            completedColumnId: columnId,
          );
        }
      }
      if (wasX) {
        await _revertDoneEarly(
          boardId: boardId,
          taskId: taskId,
          changedColumnId: columnId,
        );
      }
    }
    _scheduleSync();
  }

  /// Sets a marker to a specific symbol (used by the picker).
  Future<void> setMarker({
    required String boardId,
    required String taskId,
    required String columnId,
    required MarkerSymbol? symbol,
  }) async {
    if (symbol != null &&
        symbol != MarkerSymbol.migratedForward &&
        await _isMigrationColumn(boardId, columnId)) {
      return;
    }

    final repo = _ref.read(markerRepositoryProvider);
    final existing = await repo.get(taskId, columnId);
    final wasX = existing?.symbol == MarkerSymbol.x;

    if (symbol == null) {
      await repo.remove(taskId, columnId);
    } else if (existing != null) {
      await repo.set(
        existing.copyWith(symbol: symbol, updatedAt: DateTime.now().toUtc()),
      );
    } else {
      await repo.set(
        Marker(
          id: _uuid.v4(),
          taskId: taskId,
          columnId: columnId,
          boardId: boardId,
          symbol: symbol,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
    }

    if (symbol == MarkerSymbol.x) {
      await _autoFillDoneEarly(
        boardId: boardId,
        taskId: taskId,
        completedColumnId: columnId,
      );
    } else if (wasX) {
      await _revertDoneEarly(
        boardId: boardId,
        taskId: taskId,
        changedColumnId: columnId,
      );
    }

    if (symbol == MarkerSymbol.migratedForward &&
        await _isMigrationColumn(boardId, columnId)) {
      await _migrateTaskToNextWeek(boardId: boardId, taskId: taskId);
    }
    _scheduleSync();
  }

  /// Marks the parent task as done (#91) — one-tap shortcut from
  /// the SubtaskSection's "Mark task as done" button. Picks the
  /// target column intelligently:
  ///
  /// - Current-week board: today's column.
  /// - Past or future-week board: the latest day-column that
  ///   already has a marker for this task; fall back to the last
  ///   day-column (Sun) if the row has no markers.
  ///
  /// Then calls setMarker(symbol: x) so _autoFillDoneEarly fires —
  /// past > becomes <, future • becomes <. Same end-state as the
  /// user cycling to ✓ via the radial menu, just one tap from the
  /// detail sheet.
  Future<void> markTaskDone({
    required String boardId,
    required String taskId,
  }) async {
    final boardRepo = _ref.read(boardRepositoryProvider);
    final columnRepo = _ref.read(columnRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);
    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;

    final board = await boardRepo.getById(boardId);
    if (board == null) return;
    final boardWeekStart = board.weekStart ??
        startOfWeek(board.createdAt, firstDay: firstDay);
    final currentWeekStart =
        startOfWeek(DateTime.now(), firstDay: firstDay);

    final columns = await columnRepo.getByBoard(boardId);
    final dayColumns = columns
        .where((c) => c.type == ColumnType.date)
        .toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    if (dayColumns.isEmpty) return;

    String? targetColumnId;
    if (boardWeekStart == currentWeekStart) {
      final todayOffset =
          (DateTime.now().weekday - firstDay + 7) % 7;
      targetColumnId = dayColumns
          .where((c) => c.position == todayOffset)
          .firstOrNull
          ?.id;
    } else {
      // Past / future week: find the latest day-column with a
      // marker for this task. Fall back to the last day-column
      // (typically Sun) if no markers exist.
      final markers = await markerRepo.getByBoard(boardId);
      final taskMarkerColIds = markers
          .where((m) => m.taskId == taskId)
          .map((m) => m.columnId)
          .toSet();
      var bestPosition = -1;
      String? bestId;
      for (final col in dayColumns) {
        if (taskMarkerColIds.contains(col.id) &&
            col.position > bestPosition) {
          bestPosition = col.position;
          bestId = col.id;
        }
      }
      targetColumnId = bestId ?? dayColumns.last.id;
    }

    if (targetColumnId == null) return;
    await setMarker(
      boardId: boardId,
      taskId: taskId,
      columnId: targetColumnId,
      symbol: MarkerSymbol.x,
    );
  }

  /// Auto-progress hook for #80. Called from the subtask UI when
  /// the user toggles a subtask. If the parent task isn't already
  /// resolved (✓ / <), drop a `/` (in-progress) on today's column —
  /// subtask activity is enough signal that this is a working day
  /// for the task. Sticky-done semantics: never downgrades x or <.
  ///
  /// Returns silently if the parent task is wontDo / cancelled, the
  /// caller is on a board that doesn't include today, or there's no
  /// today column to land on.
  Future<void> flagInProgressForToday({
    required String boardId,
    required String taskId,
  }) async {
    final boardRepo = _ref.read(boardRepositoryProvider);
    final columnRepo = _ref.read(columnRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);
    final taskRepo = _ref.read(taskRepositoryProvider);

    final task = await taskRepo.getById(taskId);
    if (task == null) return;
    if (task.state.isTerminal) {
      // Terminal states: complete / migrated / cancelled / wontDo
      // (per task_state.dart). Subtask activity is informational
      // for these — never flip a resolved task back to in-progress.
      return;
    }

    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;
    final board = await boardRepo.getById(boardId);
    if (board == null) return;
    final boardWeekStart = board.weekStart ??
        startOfWeek(board.createdAt, firstDay: firstDay);
    final currentWeekStart =
        startOfWeek(DateTime.now(), firstDay: firstDay);
    if (boardWeekStart != currentWeekStart) {
      // Past or future week — leave markers alone; today doesn't
      // belong to this board.
      return;
    }

    final now = DateTime.now();
    final todayOffset = (now.weekday - firstDay + 7) % 7;
    final columns = await columnRepo.getByBoard(boardId);
    final todayCol = columns
        .where((c) =>
            c.type == ColumnType.date && c.position == todayOffset)
        .firstOrNull;
    if (todayCol == null) return;

    final existing = await markerRepo.get(taskId, todayCol.id);
    // Sticky-done: never downgrade a resolved marker.
    if (existing != null &&
        (existing.symbol == MarkerSymbol.x ||
            existing.symbol == MarkerSymbol.doneEarly)) {
      return;
    }
    if (existing == null) {
      await markerRepo.set(Marker(
        id: _uuid.v4(),
        taskId: taskId,
        columnId: todayCol.id,
        boardId: boardId,
        symbol: MarkerSymbol.slash,
        updatedAt: DateTime.now().toUtc(),
      ));
    } else if (existing.symbol != MarkerSymbol.slash) {
      // dot, event, migratedForward → upgrade to slash
      await markerRepo.set(existing.copyWith(
        symbol: MarkerSymbol.slash,
        updatedAt: DateTime.now().toUtc(),
      ));
    }
  }

  Future<void> _autoFillDoneEarly({
    required String boardId,
    required String taskId,
    required String completedColumnId,
  }) async {
    final columnRepo = _ref.read(columnRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);

    final columns = await columnRepo.getByBoard(boardId);
    final completedCol = columns.firstWhere((c) => c.id == completedColumnId);

    final dateColumns = columns.where((c) => c.type == ColumnType.date);
    final now = DateTime.now();

    // Forward: later scheduled days get < (done before scheduled day).
    for (final col in dateColumns.where(
      (c) => c.position > completedCol.position,
    )) {
      final marker = await markerRepo.get(taskId, col.id);
      if (marker != null && marker.symbol == MarkerSymbol.dot) {
        await markerRepo.set(
          marker.copyWith(symbol: MarkerSymbol.doneEarly, updatedAt: now),
        );
      }
    }

    // Backfill: earlier days that were auto-migrated (>) become <
    // ("done late"). Without this, completing a task later in the
    // week leaves stale > markers that the monthly view counts as
    // missed even though the task is now done.
    for (final col in dateColumns.where(
      (c) => c.position < completedCol.position,
    )) {
      final marker = await markerRepo.get(taskId, col.id);
      if (marker != null &&
          marker.symbol == MarkerSymbol.migratedForward) {
        await markerRepo.set(
          marker.copyWith(symbol: MarkerSymbol.doneEarly, updatedAt: now),
        );
      }
    }
  }

  Future<void> _revertDoneEarly({
    required String boardId,
    required String taskId,
    required String changedColumnId,
  }) async {
    final columnRepo = _ref.read(columnRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);

    final columns = await columnRepo.getByBoard(boardId);
    final changedCol = columns.firstWhere((c) => c.id == changedColumnId);
    final dateColumns = columns.where((c) => c.type == ColumnType.date);
    final now = DateTime.now();

    // Forward: < was originally a •, restore it.
    for (final col in dateColumns.where(
      (c) => c.position > changedCol.position,
    )) {
      final marker = await markerRepo.get(taskId, col.id);
      if (marker != null && marker.symbol == MarkerSymbol.doneEarly) {
        await markerRepo.set(
          marker.copyWith(symbol: MarkerSymbol.dot, updatedAt: now),
        );
      }
    }

    // Backward: < was originally a > (auto-migrated), restore it.
    for (final col in dateColumns.where(
      (c) => c.position < changedCol.position,
    )) {
      final marker = await markerRepo.get(taskId, col.id);
      if (marker != null && marker.symbol == MarkerSymbol.doneEarly) {
        await markerRepo.set(
          marker.copyWith(
            symbol: MarkerSymbol.migratedForward, updatedAt: now,
          ),
        );
      }
    }
  }

  /// Copies tag assignments from one task to another.
  Future<void> _copyTags(String sourceTaskId, String destTaskId) async {
    final tagRepo = _ref.read(taskTagRepositoryProvider);
    final tags = await tagRepo.getTagsForTask(sourceTaskId);
    if (tags.isNotEmpty) {
      await tagRepo.setTagsForTask(
        destTaskId,
        tags.map((t) => t.id).toList(),
      );
    }
  }

  /// Copies subtasks from one task to another, preserving checked
  /// state (#89). Each copy gets a fresh uuid — the source row still
  /// exists on the old board, so reusing the id would collide.
  ///
  /// Done-state is preserved per the #80 spec: "checklist carries
  /// with the task; checked-state preserved (so you can see what
  /// you got done before you ran out of time)."
  Future<void> _copySubtasks(
    String sourceTaskId,
    String destTaskId,
  ) async {
    final repo = _ref.read(subtaskRepositoryProvider);
    final source = await repo.getByTask(sourceTaskId);
    if (source.isEmpty) return;
    final now = DateTime.now().toUtc();
    for (final s in source) {
      await repo.create(Subtask(
        id: _uuid.v4(),
        taskId: destTaskId,
        title: s.title,
        done: s.done,
        position: s.position,
        createdAt: now,
        updatedAt: now,
      ));
    }
  }

  Future<bool> _isMigrationColumn(String boardId, String columnId) async {
    final columnRepo = _ref.read(columnRepositoryProvider);
    final columns = await columnRepo.getByBoard(boardId);
    final col = columns.firstWhere((c) => c.id == columnId);
    return col.type != ColumnType.date;
  }

  /// Looks up or creates a weekly board for the given week start,
  /// bypassing the Riverpod provider to avoid caching issues.
  Future<String> _getOrCreateWeeklyBoard(DateTime weekStart) async {
    final boardRepo = _ref.read(boardRepositoryProvider);
    final existing = await boardRepo.getByWeekStart(weekStart);
    if (existing != null) return existing.id;

    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;
    final columnRepo = _ref.read(columnRepositoryProvider);
    final boardId = _uuid.v4();
    final now = DateTime.now().toUtc();

    await boardRepo.create(
      Board(
        id: boardId,
        name: weekBoardName(weekStart),
        type: BoardType.weekly,
        weekStart: weekStart,
        createdAt: now,
        updatedAt: now,
      ),
    );

    for (final col in weeklyColumnDefs(firstDay: firstDay)) {
      await columnRepo.create(
        BoardColumn(
          id: _uuid.v4(),
          boardId: boardId,
          label: col.label,
          position: col.position,
          type: col.type,
        ),
      );
    }

    return boardId;
  }

  /// Migrates a single task to the next week's board.
  /// Copies the task's day-of-week dot schedule to the new board.
  Future<void> _migrateTaskToNextWeek({
    required String boardId,
    required String taskId,
  }) async {
    final taskRepo = _ref.read(taskRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);
    final columnRepo = _ref.read(columnRepositoryProvider);
    final boardRepo = _ref.read(boardRepositoryProvider);

    final task = await taskRepo.getById(taskId);
    if (task == null) return;
    if (task.state == TaskState.wontDo ||
        task.state == TaskState.cancelled) {
      return;
    }

    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;
    final board = await boardRepo.getById(boardId);
    if (board == null) return;
    final boardWeekStart = board.weekStart ??
        startOfWeek(board.createdAt, firstDay: firstDay);
    final nextWeekStart = DateTime(
      boardWeekStart.year,
      boardWeekStart.month,
      boardWeekStart.day + 7,
    );

    final targetBoardId =
        await _getOrCreateWeeklyBoard(nextWeekStart);

    final targetTasks = await taskRepo.getByBoard(targetBoardId);
    // #70: dedup on migratedFromTaskId alone within the target
    // board. The source-board id can drift (BoardDeduper merge,
    // recovery wipe + pull recreates source under a new uuid),
    // and a stale migratedFromBoardId on the existing row would
    // make a `migratedFromBoardId == boardId` predicate miss it
    // and create a duplicate.
    final alreadyMigrated = targetTasks.any(
      (t) => t.migratedFromTaskId == taskId,
    );
    if (alreadyMigrated) return;

    final sourceColumns = await columnRepo.getByBoard(boardId);
    final sourceMarkers = await markerRepo.getByBoard(boardId);
    final dotPositions = <int>{};
    for (final col in sourceColumns) {
      if (col.type != ColumnType.date) continue;
      final hasMarker = sourceMarkers.any(
        (m) => m.taskId == taskId && m.columnId == col.id,
      );
      if (hasMarker) dotPositions.add(col.position);
    }

    final now = DateTime.now().toUtc();

    final newTaskId = _uuid.v4();
    await taskRepo.create(
      Task(
        id: newTaskId,
        boardId: targetBoardId,
        title: task.title,
        description: task.description,
        priority: task.priority,
        position: targetTasks.length,
        createdAt: now,
        deadline: task.deadline,
        migratedFromBoardId: boardId,
        migratedFromTaskId: task.id,
        isEvent: task.isEvent,
        scheduledTime: task.scheduledTime,
        recurrenceRule: task.recurrenceRule,
        seriesId: task.seriesId,
      ),
    );
    await _copyTags(task.id, newTaskId);
    await _copySubtasks(task.id, newTaskId);

    final markerSymbol =
        MarkerSymbol.defaultFor(isEvent: task.isEvent);

    // #71: migrated tasks always land on the first day of the new
    // week (pos 0), regardless of which day(s) the source had
    // markers on. The source position is unreliable as a "scheduled
    // day" hint anyway — the within-week carry-forward walks the
    // dot day-by-day until the week boundary, so by Monday of the
    // new week the source dot is typically pinned to Sunday. Users
    // who want a day-of-week pattern should use a recurring task.
    if (dotPositions.isNotEmpty) {
      final targetColumns = await columnRepo.getByBoard(targetBoardId);
      final firstDayCol = targetColumns
          .where((c) => c.type == ColumnType.date && c.position == 0)
          .firstOrNull;
      if (firstDayCol != null) {
        await markerRepo.set(
          Marker(
            id: _uuid.v4(),
            taskId: newTaskId,
            columnId: firstDayCol.id,
            boardId: targetBoardId,
            symbol: markerSymbol,
            updatedAt: now,
          ),
        );
      }
    }

    _ref.invalidate(taskListProvider(targetBoardId));
    _ref.invalidate(markersByBoardProvider(targetBoardId));
  }

  /// Removes a previously migrated task from the next week's board
  /// when the user toggles off the > marker.
  Future<void> _undoMigrateTask({
    required String boardId,
    required String taskId,
  }) async {
    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;
    final taskRepo = _ref.read(taskRepositoryProvider);
    final boardRepo = _ref.read(boardRepositoryProvider);

    final board = await boardRepo.getById(boardId);
    if (board == null) return;
    final boardWeekStart = board.weekStart ??
        startOfWeek(board.createdAt, firstDay: firstDay);
    final nextWeekStart = DateTime(
      boardWeekStart.year,
      boardWeekStart.month,
      boardWeekStart.day + 7,
    );

    final targetBoard =
        await boardRepo.getByWeekStart(nextWeekStart);
    if (targetBoard == null) return;

    final targetTasks = await taskRepo.getByBoard(targetBoard.id);
    final migrated = targetTasks.where(
      (t) =>
          t.migratedFromBoardId == boardId &&
          t.migratedFromTaskId == taskId,
    );

    for (final t in migrated) {
      final markerRepo = _ref.read(markerRepositoryProvider);
      final markers = await markerRepo.getByBoard(targetBoard.id);
      for (final m in markers.where((m) => m.taskId == t.id)) {
        await markerRepo.remove(m.taskId, m.columnId);
      }
      await taskRepo.delete(t.id);
    }

    if (migrated.isNotEmpty) {
      _ref.invalidate(taskListProvider(targetBoard.id));
      _ref.invalidate(markersByBoardProvider(targetBoard.id));
    }
  }

  /// Retroactively cleans up stale `>` markers on day cells for
  /// tasks that were eventually completed in the same week.
  ///
  /// Pre-fix, marking a task done after auto-migration left those
  /// past `>` markers behind, so the monthly view counted those
  /// days as "missed." This sweep runs `_autoFillDoneEarly` for
  /// every existing `x` marker on the board, which now also
  /// backfills past `>` to `<`. Idempotent — safe to call on every
  /// board open.
  Future<void> backfillCompletedMigrations({
    required String boardId,
  }) async {
    final markerRepo = _ref.read(markerRepositoryProvider);
    final markers = await markerRepo.getByBoard(boardId);
    final completedMarkers =
        markers.where((m) => m.symbol == MarkerSymbol.x).toList();
    for (final m in completedMarkers) {
      await _autoFillDoneEarly(
        boardId: boardId,
        taskId: m.taskId,
        completedColumnId: m.columnId,
      );
    }
  }

  /// Auto-fills `>` (migrated) on past day columns where a task
  /// still has a dot (scheduled but not acted on).
  /// Also marks the migration column and creates the task on
  /// the next week's board.
  Future<void> autoFillMissedDays({required String boardId}) async {
    final boardRepo = _ref.read(boardRepositoryProvider);
    final columnRepo = _ref.read(columnRepositoryProvider);
    final markerRepo = _ref.read(markerRepositoryProvider);
    final taskRepo = _ref.read(taskRepositoryProvider);

    final firstDay =
        _ref.read(preferencesProvider).firstDayOfWeek;
    final board = await boardRepo.getById(boardId);
    if (board == null) return;

    final columns = await columnRepo.getByBoard(boardId);
    final dayColumns = columns.where((c) => c.type == ColumnType.date);
    if (dayColumns.isEmpty) return;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final boardWeekStart = board.weekStart ??
        startOfWeek(board.createdAt, firstDay: firstDay);
    final currentWeekStart =
        startOfWeek(today, firstDay: firstDay);

    final todayOffset = (now.weekday - firstDay + 7) % 7;

    Iterable<dynamic> pastDayColumns;
    if (boardWeekStart.isBefore(currentWeekStart)) {
      pastDayColumns = dayColumns;
    } else if (boardWeekStart == currentWeekStart) {
      pastDayColumns =
          dayColumns.where((c) => c.position < todayOffset);
    } else {
      return;
    }

    if (pastDayColumns.isEmpty) return;

    final allMarkers = await markerRepo.getByBoard(boardId);
    final allTasks = await taskRepo.getByBoard(boardId);
    // A task is "done for the week" if any of its markers is x or <.
    // _autoFillDoneEarly reconciles dots-after-x at the moment x is
    // placed, but dots can appear AFTER an x exists (editor picker
    // re-tick, sync pull, materializer) and there's no second pass
    // to clean those up — pre-fix the catch-up would convert that
    // stray dot to > and migrate a row the user already finished
    // (#72).
    final completedTaskIds = allMarkers
        .where((m) =>
            m.symbol == MarkerSymbol.x ||
            m.symbol == MarkerSymbol.doneEarly)
        .map((m) => m.taskId)
        .toSet();
    final migratedTaskIds = <String>{};
    final taskDotPositions = <String, Set<int>>{};
    // #88: a / on a past day is "started but not done." Without
    // this set, a task whose only past-week marker is / would never
    // qualify for carry-forward and the row would visually-stuck on
    // whichever day got the slash. Phase C's flagInProgressForToday
    // (subtask hook) is the most common writer; manual radial-menu
    // / cycle paths reach here too.
    //
    // Important: we DON'T rewrite the past / itself. Unlike a dot
    // (which represents "scheduled but not done" and is correctly
    // rewritten to >), a / represents real work — preserve it.
    final pastSlashTaskIds = <String>{};

    for (final col in pastDayColumns) {
      // Only DOT markers migrate. Event markers (the open-circle ○
      // for scheduled events) are date-specific by spec and must
      // never auto-roll forward — see CLAUDE.md "one-time events
      // don't migrate." Filtering at the marker-symbol layer here
      // (instead of relying on a task-level skip below) means we
      // can't accidentally migrate an event marker even if its
      // parent task lookup returns null or has surprising fields
      // (#42).
      final dotsInCol = allMarkers.where(
        (m) =>
            m.columnId == col.id &&
            m.symbol == MarkerSymbol.dot,
      );
      for (final marker in dotsInCol) {
        // #72 guard: don't touch dots on rows that already have an
        // x or < anywhere in the same week. Skipping the dot→>
        // conversion here also keeps the task out of migratedTaskIds,
        // so the migration-column write and next-week task-create
        // paths below never fire for it either.
        if (completedTaskIds.contains(marker.taskId)) continue;
        final task = allTasks
            .where((t) => t.id == marker.taskId)
            .firstOrNull;
        // Defensive: an orphan marker (task missing from this
        // board, possibly migrated elsewhere) — skip rather than
        // converting to >. Migrating something we can't identify
        // is exactly the class of footgun that bit us in #62.
        if (task == null) continue;
        // Skip recurring tasks — the virtual instance system
        // handles their carry-forward automatically.
        if (task.isRecurring) continue;
        // Belt-and-braces: events would already be filtered at
        // the marker-symbol layer above, but the data path could
        // also reach here via a task that's `isEvent = true` with
        // a stray `dot` marker (legacy / corrupt data). Skip any
        // such case for the same "events don't migrate" rule.
        if (task.isEvent) continue;

        await markerRepo.set(
          marker.copyWith(
            symbol: MarkerSymbol.migratedForward,
            updatedAt: now,
          ),
        );
        migratedTaskIds.add(marker.taskId);
        taskDotPositions
            .putIfAbsent(marker.taskId, () => {})
            .add(col.position);
      }

      // #88: separately collect tasks with a / on this past column.
      // Same task-eligibility checks (orphan / recurring / event /
      // completed) but no marker rewrite — the / is preserved.
      final slashesInCol = allMarkers.where(
        (m) =>
            m.columnId == col.id &&
            m.symbol == MarkerSymbol.slash,
      );
      for (final marker in slashesInCol) {
        if (completedTaskIds.contains(marker.taskId)) continue;
        final task = allTasks
            .where((t) => t.id == marker.taskId)
            .firstOrNull;
        if (task == null) continue;
        if (task.isRecurring) continue;
        if (task.isEvent) continue;
        pastSlashTaskIds.add(marker.taskId);
      }
    }

    final isPastWeek = boardWeekStart.isBefore(currentWeekStart);

    // Tasks needing carry-forward attention: those whose past dots
    // got rewritten to > AND those with a past / (still in progress).
    final candidateTaskIds = {
      ...migratedTaskIds,
      ...pastSlashTaskIds,
    };

    if (candidateTaskIds.isEmpty) return;

    final updatedMarkers = await markerRepo.getByBoard(boardId);

    final futureDayColumns = dayColumns.where(
      (c) => c.position >= todayOffset,
    );

    final tasksToMigrate = <String>{};
    for (final taskId in candidateTaskIds) {
      final hasFutureDot = futureDayColumns.any((col) {
        return updatedMarkers.any(
          (m) =>
              m.taskId == taskId &&
              m.columnId == col.id &&
              (m.symbol == MarkerSymbol.dot ||
                  m.symbol == MarkerSymbol.event),
        );
      });
      if (!hasFutureDot) {
        tasksToMigrate.add(taskId);
      }
    }

    // For a CURRENT-week board, "missed Tuesday, today is Wednesday"
    // doesn't mean "migrate to next week" — the user just wants the
    // task to roll forward to today. Add a fresh dot on today's
    // column for each task that had no later dot this week, then
    // bail out before the migration-column / next-week-duplicate
    // path that's only correct for past-week boards.
    if (!isPastWeek) {
      final todayCol = dayColumns
          .where((c) => c.position == todayOffset)
          .firstOrNull;
      if (todayCol == null) return;
      for (final taskId in tasksToMigrate) {
        final existing = await markerRepo.get(taskId, todayCol.id);
        if (existing != null) continue;
        final task =
            allTasks.where((t) => t.id == taskId).firstOrNull;
        if (task == null) continue;
        await markerRepo.set(
          Marker(
            id: _uuid.v4(),
            taskId: taskId,
            columnId: todayCol.id,
            boardId: boardId,
            symbol: MarkerSymbol.defaultFor(isEvent: task.isEvent),
            updatedAt: now,
          ),
        );
      }
      return;
    }

    // Past-week board only: mark the migration column for missed
    // tasks. (Mid-week catch-up never sets the migration column —
    // see the early return above.)
    final migrationCol = columns
        .where((c) => c.type != ColumnType.date)
        .firstOrNull;
    if (migrationCol != null) {
      for (final taskId in tasksToMigrate) {
        final existing = await markerRepo.get(taskId, migrationCol.id);
        if (existing == null) {
          await markerRepo.set(
            Marker(
              id: _uuid.v4(),
              taskId: taskId,
              columnId: migrationCol.id,
              boardId: boardId,
              symbol: MarkerSymbol.migratedForward,
              updatedAt: now,
            ),
          );
        }
      }
    }

    final targetWeekStart = currentWeekStart;

    final targetBoardId =
        await _getOrCreateWeeklyBoard(targetWeekStart);

    final targetTasks = await taskRepo.getByBoard(targetBoardId);
    // #70: dedup on migratedFromTaskId alone, scoped to the target
    // board. See _migrateTaskToNextWeek for the rationale.
    final existingMigrationSources = targetTasks
        .map((t) => t.migratedFromTaskId)
        .whereType<String>()
        .toSet();
    var nextPosition = targetTasks.length;
    var didMigrate = false;

    // Migrate missed non-recurring tasks. Recurring tasks are
    // handled by the virtual instance system.
    for (final taskId in tasksToMigrate) {
      if (existingMigrationSources.contains(taskId)) continue;

      final task = await taskRepo.getById(taskId);
      if (task == null) continue;
      if (task.isRecurring) continue;
      if (task.state != TaskState.open &&
          task.state != TaskState.inProgress) {
        continue;
      }

      final newTaskId = _uuid.v4();
      await taskRepo.create(
        Task(
          id: newTaskId,
          boardId: targetBoardId,
          title: task.title,
          description: task.description,
          priority: task.priority,
          position: nextPosition,
          createdAt: now,
          deadline: task.deadline,
          migratedFromBoardId: boardId,
          migratedFromTaskId: task.id,
          isEvent: task.isEvent,
          scheduledTime: task.scheduledTime,
          recurrenceRule: task.recurrenceRule,
          seriesId: task.seriesId,
        ),
      );
      await _copyTags(task.id, newTaskId);
      await _copySubtasks(task.id, newTaskId);
      nextPosition++;
      didMigrate = true;

      final markerSymbol =
          MarkerSymbol.defaultFor(isEvent: task.isEvent);
      // #71: drop one dot at pos 0 (Mon) regardless of source
      // position. Same rationale as _migrateTaskToNextWeek above —
      // see that comment for why the source position is unreliable.
      // Pre-#88 this was gated on `taskDotPositions[taskId]` being
      // non-empty, but #88 brought slash-only tasks into the
      // migration path (no dot conversions → empty positions map),
      // and a migrated task with no dot on the new week is just a
      // row with no schedule. Always drop the Mon dot for any task
      // we migrate.
      final targetColumns = await columnRepo.getByBoard(targetBoardId);
      final firstDayCol = targetColumns
          .where((c) => c.type == ColumnType.date && c.position == 0)
          .firstOrNull;
      if (firstDayCol != null) {
        await markerRepo.set(
          Marker(
            id: _uuid.v4(),
            taskId: newTaskId,
            columnId: firstDayCol.id,
            boardId: targetBoardId,
            symbol: markerSymbol,
            updatedAt: now,
          ),
        );
      }
    }

    if (didMigrate) {
      _ref.invalidate(taskListProvider(targetBoardId));
      _ref.invalidate(markersByBoardProvider(targetBoardId));
    }
  }

}
