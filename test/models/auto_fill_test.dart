import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/board/domain/board_type.dart';
import 'package:planyr/features/column/domain/board_column.dart';
import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/marker/providers/marker_providers.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

const _uuid = Uuid();

void main() {
  late ProviderContainer container;
  late PlanyrDatabase db;

  setUp(() {
    db = PlanyrDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [planyrDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// Creates a board with 8 fixed weekly columns (M T W T F S S >).
  /// Returns the list of column IDs in order.
  Future<List<String>> seedWeeklyBoard({
    required String boardId,
    DateTime? createdAt,
  }) async {
    final now = createdAt ?? DateTime.now();
    // Align with startOfWeek (Mon-start) so the seeded board's
    // weekStart matches the target weekStart autoFillMissedDays
    // computes — otherwise tests pass only when run on a Monday
    // and fail mid-week because the migration target lands on a
    // freshly-created board with weekStart=Mon while the test's
    // newBoardId has weekStart=today (e.g. Thu).
    final weekStart = startOfWeek(now);
    final boardRepo = container.read(boardRepositoryProvider);
    await boardRepo.create(
      Board(
        id: boardId,
        name: 'Test Week',
        type: BoardType.weekly,
        createdAt: now,
        updatedAt: now,
        weekStart: weekStart,
      ),
    );

    final columnRepo = container.read(columnRepositoryProvider);
    final labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S', '>'];
    final columnIds = <String>[];
    for (var i = 0; i < labels.length; i++) {
      // Prefix by board id so multi-board tests don't collide on
      // the board_columns.id PRIMARY KEY.
      final id = '$boardId-col-$i';
      columnIds.add(id);
      await columnRepo.create(
        BoardColumn(
          id: id,
          boardId: boardId,
          label: labels[i],
          position: i,
          type: i < 7 ? ColumnType.date : ColumnType.custom,
        ),
      );
    }
    return columnIds;
  }

  Future<void> seedMarker({
    required String taskId,
    required String columnId,
    required String boardId,
    required MarkerSymbol symbol,
  }) async {
    final repo = container.read(markerRepositoryProvider);
    await repo.set(
      Marker(
        id: _uuid.v4(),
        taskId: taskId,
        columnId: columnId,
        boardId: boardId,
        symbol: symbol,
        updatedAt: DateTime.now(),
      ),
    );
  }

  group('auto-fill done early (<)', () {
    test('marking X auto-fills < on later day columns with dots', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Schedule task for Mon, Wed, Fri (dots)
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot, // Mon
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.dot, // Wed
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot, // Fri
      );

      // Mark Monday as done (cycle dot→slash→x)
      final actions = container.read(markerActionsProvider);
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
      ); // dot → slash
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
      ); // slash → x

      // Wed and Fri should now be < (done early)
      final markerRepo = container.read(markerRepositoryProvider);
      final wed = await markerRepo.get(taskId, colIds[2]);
      final fri = await markerRepo.get(taskId, colIds[4]);

      expect(wed!.symbol, MarkerSymbol.doneEarly);
      expect(fri!.symbol, MarkerSymbol.doneEarly);
    });

    test('cycling X to empty reverts < back to dots', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Dots on Mon, Wed, Fri
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      // Cycle Mon: dot → slash → x (auto-fills < on Wed, Fri)
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
      );
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
      );

      final markerRepo = container.read(markerRepositoryProvider);
      expect(
        (await markerRepo.get(taskId, colIds[2]))!.symbol,
        MarkerSymbol.doneEarly,
      );

      // Now cycle Mon: x → empty (should revert < to dots)
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
      );

      final wedAfter = await markerRepo.get(taskId, colIds[2]);
      final friAfter = await markerRepo.get(taskId, colIds[4]);
      expect(wedAfter!.symbol, MarkerSymbol.dot);
      expect(friAfter!.symbol, MarkerSymbol.dot);
    });

    test('setMarker clearing X reverts < back to dots', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      // Set Mon to X (auto-fills < on Fri)
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
        symbol: MarkerSymbol.x,
      );

      final markerRepo = container.read(markerRepositoryProvider);
      expect(
        (await markerRepo.get(taskId, colIds[4]))!.symbol,
        MarkerSymbol.doneEarly,
      );

      // Clear Mon via picker (should revert < to dot)
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
        symbol: null,
      );

      final friAfter = await markerRepo.get(taskId, colIds[4]);
      expect(friAfter!.symbol, MarkerSymbol.dot);
    });

    test('marking X does not affect earlier day columns', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Dot on Mon and Wed
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      // Mark Wed as done via setMarker
      final actions = container.read(markerActionsProvider);
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[2],
        symbol: MarkerSymbol.x,
      );

      // Mon should still be a dot (it's before Wed)
      final markerRepo = container.read(markerRepositoryProvider);
      final mon = await markerRepo.get(taskId, colIds[0]);
      expect(mon!.symbol, MarkerSymbol.dot);
    });

    test('marking X does not affect the migration column', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Dot on Fri and > column
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[7],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      // Mark Fri as done
      final actions = container.read(markerActionsProvider);
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[4],
        symbol: MarkerSymbol.x,
      );

      // > column should still be a dot (it's ColumnType.custom, not date)
      final markerRepo = container.read(markerRepositoryProvider);
      final migration = await markerRepo.get(taskId, colIds[7]);
      expect(migration!.symbol, MarkerSymbol.dot);
    });

    test('only converts dots, not other symbols', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Mon=dot, Wed=slash (in progress), Fri=dot
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.slash,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      // Mark Mon as X
      final actions = container.read(markerActionsProvider);
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[0],
        symbol: MarkerSymbol.x,
      );

      final markerRepo = container.read(markerRepositoryProvider);
      final wed = await markerRepo.get(taskId, colIds[2]);
      final fri = await markerRepo.get(taskId, colIds[4]);

      // Slash should remain unchanged; dot should become <
      expect(wed!.symbol, MarkerSymbol.slash);
      expect(fri!.symbol, MarkerSymbol.doneEarly);
    });

    test('marking X backfills earlier > markers to <', () async {
      // Regression: when a task is auto-migrated (> on past days)
      // and the user later marks it done, monthly view used to
      // count the past days as missed. Backfill > → < so the day
      // summary reflects that the task was completed.
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      // Task was scheduled Mon-Wed but auto-migrated those past
      // days to >. User comes back Wed and marks done.
      await seedMarker(
        taskId: taskId,
        boardId: boardId,
        columnId: colIds[0],
        symbol: MarkerSymbol.migratedForward,
      );
      await seedMarker(
        taskId: taskId,
        boardId: boardId,
        columnId: colIds[1],
        symbol: MarkerSymbol.migratedForward,
      );
      await seedMarker(
        taskId: taskId,
        boardId: boardId,
        columnId: colIds[2],
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[2],
        symbol: MarkerSymbol.x,
      );

      final markerRepo = container.read(markerRepositoryProvider);
      // Past > markers should now be < (done late).
      expect(
        (await markerRepo.get(taskId, colIds[0]))!.symbol,
        MarkerSymbol.doneEarly,
      );
      expect(
        (await markerRepo.get(taskId, colIds[1]))!.symbol,
        MarkerSymbol.doneEarly,
      );
    });

    test('reverting X restores earlier < back to >', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);

      await seedMarker(
        taskId: taskId,
        boardId: boardId,
        columnId: colIds[0],
        symbol: MarkerSymbol.migratedForward,
      );
      await seedMarker(
        taskId: taskId,
        boardId: boardId,
        columnId: colIds[2],
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      // Mark Wed done — Mon's > becomes <
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[2],
        symbol: MarkerSymbol.x,
      );
      final markerRepo = container.read(markerRepositoryProvider);
      expect(
        (await markerRepo.get(taskId, colIds[0]))!.symbol,
        MarkerSymbol.doneEarly,
      );

      // Clear Wed — Mon's < should restore to >
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: colIds[2],
        symbol: null,
      );
      expect(
        (await markerRepo.get(taskId, colIds[0]))!.symbol,
        MarkerSymbol.migratedForward,
      );
    });
  });

  group('auto-fill missed days (>)', () {
    test('dots on past days become > for current week board', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';

      // Create board for the current week (Monday of this week)
      final now = DateTime.now();
      final monday = now.subtract(Duration(days: now.weekday - 1));
      final colIds = await seedWeeklyBoard(boardId: boardId, createdAt: monday);

      // Only test if today is not Monday (otherwise no past days)
      if (now.weekday > 1) {
        // Real task row required — autoFillMissedDays defensively
        // skips markers whose task isn't on the board (#42 fix).
        final taskRepo = container.read(taskRepositoryProvider);
        await taskRepo.create(
          Task(
            id: taskId,
            boardId: boardId,
            title: 'task-1',
            position: 0,
            createdAt: monday,
          ),
        );
        // Put a dot on Monday (position 0, which is in the past)
        await seedMarker(
          taskId: taskId,
          columnId: colIds[0],
          boardId: boardId,
          symbol: MarkerSymbol.dot,
        );

        final actions = container.read(markerActionsProvider);
        await actions.autoFillMissedDays(boardId: boardId);

        final markerRepo = container.read(markerRepositoryProvider);
        final mon = await markerRepo.get(taskId, colIds[0]);
        expect(mon!.symbol, MarkerSymbol.migratedForward);
      }
    });

    test('dots on past week board all become >', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';

      // Create board from last week
      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: boardId,
        createdAt: lastWeek,
      );

      // Real task row required — autoFillMissedDays defensively
      // skips markers whose task isn't on the board (#42 fix).
      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'task-1',
          position: 0,
          createdAt: lastWeek,
        ),
      );

      // Put dots on Mon and Fri
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[4],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final mon = await markerRepo.get(taskId, colIds[0]);
      final fri = await markerRepo.get(taskId, colIds[4]);

      expect(mon!.symbol, MarkerSymbol.migratedForward);
      expect(fri!.symbol, MarkerSymbol.migratedForward);
    });

    test('one-time event markers are NEVER migrated to > (#42)', () async {
      // Spec: one-time events are date-specific and don't migrate.
      // Pre-fix, autoFillMissedDays filtered markers by
      // m.symbol.isScheduled which included MarkerSymbol.event,
      // and the task-level skip used `task != null && ...` so a
      // missing task lookup let the migration through. Audit
      // script "scripts/cloud_audit.py" was emitting the warning
      // "events with migratedForward markers (auto-fill bug)" on
      // every run.
      const boardId = 'board-1';
      const taskId = 'jackson-hewitt';
      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: boardId,
        createdAt: lastWeek,
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'Jackson Hewitt - Drop off and Go',
          position: 0,
          createdAt: lastWeek,
          isEvent: true,
          scheduledTime: '23:00',
        ),
      );

      // Open-circle event marker on a past day.
      await seedMarker(
        taskId: taskId,
        columnId: colIds[1],
        boardId: boardId,
        symbol: MarkerSymbol.event,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final tueMarker = await markerRepo.get(taskId, colIds[1]);
      expect(
        tueMarker?.symbol,
        MarkerSymbol.event,
        reason: 'event markers must stay event, never become >',
      );

      // Migration column on the past board must NOT have flagged
      // this event for next-week carry-forward either.
      final migCol = await markerRepo.get(taskId, colIds[7]);
      expect(
        migCol,
        isNull,
        reason: 'one-time events do not migrate to next week',
      );
    });

    test('orphan dot marker (task missing from board) is NOT migrated '
        '(defensive — covers stale data after re-FK / migration)', () async {
      // If a marker references a task that no longer exists on
      // this board (e.g. the task was moved by a previous merge or
      // the row was deleted directly), the autofill must skip it
      // rather than blindly converting to >. Same family of "don't
      // migrate something we can't identify" defensiveness as #62.
      const boardId = 'board-1';
      const orphanTaskId = 'gone-task';
      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: boardId,
        createdAt: lastWeek,
      );

      // Marker whose task_id has no corresponding row.
      await seedMarker(
        taskId: orphanTaskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final wedMarker = await markerRepo.get(orphanTaskId, colIds[2]);
      expect(
        wedMarker?.symbol,
        MarkerSymbol.dot,
        reason:
            'orphan markers must stay as-is (no migration '
            'path can identify the right next-week target)',
      );
    });

    test('does not touch non-dot symbols', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: boardId,
        createdAt: lastWeek,
      );

      // Mon=x (done), Wed=slash (in progress)
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.x,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: boardId,
        symbol: MarkerSymbol.slash,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final mon = await markerRepo.get(taskId, colIds[0]);
      final wed = await markerRepo.get(taskId, colIds[2]);

      expect(mon!.symbol, MarkerSymbol.x);
      expect(wed!.symbol, MarkerSymbol.slash);
    });

    test('current-week missed dot rolls forward to today, no '
        'migration-column flag', () async {
      // Regression for the user-reported scenario on 2026-04-29:
      // dot on Tuesday, today is Wednesday, current-week board.
      // Used to set > in the migration column AND duplicate the
      // task to next week's board. New behavior: convert Tuesday's
      // dot to >, add a fresh dot on today's column, leave the
      // migration column empty.
      const boardId = 'board-1';
      const taskId = 'test-task';

      final now = DateTime.now();
      final monday = now.subtract(Duration(days: now.weekday - 1));
      final colIds = await seedWeeklyBoard(boardId: boardId, createdAt: monday);

      // Need a task row — autoFillMissedDays only adds the carry-
      // forward dot if it can resolve the task to determine
      // dot/event symbol.
      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'test',
          position: 0,
          createdAt: now,
        ),
      );

      // Need at least one past day on the current week and at least
      // one future day for the test to be meaningful — skip if
      // today is Mon (no past) or Sun (no future).
      if (now.weekday <= 1 || now.weekday >= 7) return;
      const pastPos = 0; // Mon
      final todayPos = (now.weekday - 1); // Mon=0..Sun=6
      await seedMarker(
        taskId: taskId,
        columnId: colIds[pastPos],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      // Past-day dot flipped to >.
      final past = await markerRepo.get(taskId, colIds[pastPos]);
      expect(past!.symbol, MarkerSymbol.migratedForward);
      // Today gets a fresh dot.
      final today = await markerRepo.get(taskId, colIds[todayPos]);
      expect(
        today,
        isNotNull,
        reason: 'today should pick up a carry-forward dot',
      );
      expect(today!.symbol, MarkerSymbol.dot);
      // Migration column (position 7) stays empty.
      final migCol = await markerRepo.get(taskId, colIds[7]);
      expect(
        migCol,
        isNull,
        reason: 'mid-week catch-up must not write the migration column',
      );
    });

    test('past-week board still sets the migration-column > '
        '(existing behavior preserved)', () async {
      const boardId = 'board-1';
      const taskId = 'test-task';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: boardId,
        createdAt: lastWeek,
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'test',
          position: 0,
          createdAt: lastWeek,
        ),
      );

      // A dot somewhere in the past week with no future dot — the
      // task should be flagged for migration to the current week.
      await seedMarker(
        taskId: taskId,
        columnId: colIds[0],
        boardId: boardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final migCol = await markerRepo.get(taskId, colIds[7]);
      expect(
        migCol,
        isNotNull,
        reason: 'past-week boards still flag the migration column',
      );
      expect(migCol!.symbol, MarkerSymbol.migratedForward);
    });
  });

  group('cold-launch catch-up (#69)', () {
    test('autofill on the previous-week board (BoardGridBody catch-up) '
        'migrates a dotted-but-not-completed task forward to the '
        'current week', () async {
      // The user-reported bug: cold-launch on Monday into the new
      // week never visits last week's board, so its dots-on-past-
      // days stay as dots and the corresponding tasks never reach
      // the new week's board. The fix in BoardGridBody runs
      // autoFillMissedDays against the previous-week board on
      // mount; this test verifies the underlying actions-layer
      // behavior the catch-up depends on.
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'rochester-tickets';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      // Current week board exists and is empty (the cold-launch
      // shape — user mounts the new week, never visits the old).
      await seedWeeklyBoard(boardId: newBoardId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'Buy tickets to Rochester',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      // Dot on Wednesday, never marked done.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[2],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      // The catch-up: autofill against last week's board.
      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      // Last week: dot → >.
      final markerRepo = container.read(markerRepositoryProvider);
      final lastWedMarker = await markerRepo.get(taskId, lastColIds[2]);
      expect(lastWedMarker?.symbol, MarkerSymbol.migratedForward);

      // The migrated task arrived on the current week's board
      // (the carry-forward target for past-week autofill).
      final newTasks = await taskRepo.getByBoard(newBoardId);
      expect(
        newTasks.any((t) => t.title == 'Buy tickets to Rochester'),
        isTrue,
        reason:
            'Catch-up autofill on last week must create the '
            'forward-migrated task on this week',
      );
    });

    test('catch-up is idempotent: running autofill twice on the '
        'same past board does not duplicate the migrated task', () async {
      // BoardGridBody re-runs _runDailyMaintenance on every
      // AppLifecycleState.resumed, so the catch-up may fire many
      // times. The carry-forward must dedupe by
      // (migratedFromBoardId, migratedFromTaskId) — proving that
      // here so future regressions get caught at unit-test speed.
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'task-x';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      await seedWeeklyBoard(boardId: newBoardId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'task-x',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[1],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: lastBoardId);
      await actions.autoFillMissedDays(boardId: lastBoardId);
      await actions.autoFillMissedDays(boardId: lastBoardId);

      final newTasks = await taskRepo.getByBoard(newBoardId);
      final matches = newTasks.where((t) => t.title == 'task-x').toList();
      expect(
        matches,
        hasLength(1),
        reason:
            'autoFillMissedDays must dedupe by '
            'migratedFromBoardId + migratedFromTaskId',
      );
    });
  });

  group('completed tasks are never migrated (#72)', () {
    test('past-week task with x on Sat + stray dot on Sun: '
        'autoFillMissedDays must NOT migrate the task', () async {
      // Reproduces the SUS bug observed on 2026-05-05:
      //   source row had x at pos 5 (Sat) and a stray dot at pos 6
      //   (Sun) — the dot appeared after the x was placed (editor
      //   picker re-tick / sync pull / etc., #72 enumerates the
      //   possible paths). Pre-fix, the catch-up converted Sun's
      //   dot to > and migrated the task forward despite the row
      //   already being "done" for the week.
      const lastBoardId = 'apr-27';
      const newBoardId = 'may-04';
      const taskId = 'sus';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      await seedWeeklyBoard(boardId: newBoardId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'Edit video about SUS',
          position: 0,
          createdAt: lastWeek,
        ),
      );

      // x on Sat (pos 5) — task is done for the week.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[5],
        boardId: lastBoardId,
        symbol: MarkerSymbol.x,
      );
      // Stray dot on Sun (pos 6) — appeared after the x. The exact
      // path doesn't matter; what matters is the catch-up's reaction.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[6],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      final actions = container.read(markerActionsProvider);
      await actions.autoFillMissedDays(boardId: lastBoardId);

      final markerRepo = container.read(markerRepositoryProvider);

      // 1. No new task should appear on next week's board.
      final newTasks = await taskRepo.getByBoard(newBoardId);
      expect(
        newTasks.where((t) => t.title == 'Edit video about SUS'),
        isEmpty,
        reason: 'a row with x on it must NOT migrate to next week',
      );

      // 2. The Sat x must remain untouched.
      final satMarker = await markerRepo.get(taskId, lastColIds[5]);
      expect(satMarker?.symbol, MarkerSymbol.x);

      // 3. The Sun dot must NOT have been converted to migratedForward.
      //    Acceptable resolutions: stays as dot, OR _autoFillDoneEarly-
      //    style backfill converts it to doneEarly. Either way, no >.
      final sunMarker = await markerRepo.get(taskId, lastColIds[6]);
      expect(
        sunMarker?.symbol,
        isNot(MarkerSymbol.migratedForward),
        reason:
            'completed-row guard must prevent the dot→> '
            'conversion that triggers migration',
      );

      // 4. The migration column (>) must remain empty.
      final migCol = await markerRepo.get(taskId, lastColIds[7]);
      expect(
        migCol,
        isNull,
        reason: 'a done row should not get a > on the migration column',
      );
    });
  });

  group('migrated dot lands on first day of new week (#71)', () {
    test('past-week task with single dot at pos 6 (Sun, end of week) '
        'migrates to the new week with dot at pos 0 (Mon, start of '
        'new week) — not pos 6', () async {
      // Reproduces the test2 scenario observed on 2026-05-05:
      //   the within-week carry-forward path walks an uncompleted
      //   task's dot from its original day → next day → … → last day
      //   of the week. By Monday of the new week, the source dot is
      //   at pos 6 (Sun). Pre-fix, the migration step copied that
      //   position verbatim onto the target board, so the user saw
      //   their migrated task scheduled for Sunday of the new week
      //   instead of Monday.
      const lastBoardId = 'apr-27';
      const newBoardId = 'may-04';
      const taskId = 'test2';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      final newColIds = await seedWeeklyBoard(
        boardId: newBoardId,
        createdAt: DateTime.now(),
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'test2',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      // Seed the end-state of the carry-forward: a single dot at
      // pos 6 (Sun). The within-week walk that produced this is
      // covered by other tests; here we focus on what migration
      // does with it.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[6],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      final markerRepo = container.read(markerRepositoryProvider);

      // Migrated copy exists on next week's board.
      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere(
        (t) => t.title == 'test2',
        orElse: () =>
            throw StateError('expected a migrated test2 on the new board'),
      );

      // The migrated copy's dot must be at pos 0 (Mon), not pos 6.
      final mon = await markerRepo.get(migrated.id, newColIds[0]);
      final sun = await markerRepo.get(migrated.id, newColIds[6]);
      expect(
        mon?.symbol,
        MarkerSymbol.dot,
        reason:
            'migrated task should land on the first day '
            "of the new week, not preserve last week's "
            'rolled-forward end-of-week position',
      );
      expect(
        sun,
        isNull,
        reason: 'no leftover marker on Sunday of the new week',
      );
    });

    test('multi-day source schedule still produces ONE dot at pos 0 '
        '(option-a semantic: collapse to first day, do not preserve '
        'day-of-week pattern)', () async {
      // Locks in the design choice from #71. If a user wants
      // day-of-week patterns to survive across weeks, that's what
      // recurring tasks are for — migration is for "you missed it,
      // try again next week."
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'multi-day';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      final newColIds = await seedWeeklyBoard(
        boardId: newBoardId,
        createdAt: DateTime.now(),
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'multi-day',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      // Dots on Tue (1), Thu (3), Sat (5).
      for (final pos in [1, 3, 5]) {
        await seedMarker(
          taskId: taskId,
          columnId: lastColIds[pos],
          boardId: lastBoardId,
          symbol: MarkerSymbol.dot,
        );
      }

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere((t) => t.title == 'multi-day');
      final markerRepo = container.read(markerRepositoryProvider);

      // Exactly one dot, at pos 0.
      final mon = await markerRepo.get(migrated.id, newColIds[0]);
      expect(mon?.symbol, MarkerSymbol.dot);
      for (final pos in [1, 2, 3, 4, 5, 6]) {
        final m = await markerRepo.get(migrated.id, newColIds[pos]);
        expect(
          m,
          isNull,
          reason:
              'pos $pos should NOT have a marker — option-a '
              'collapses every source position to one Mon dot',
        );
      }
    });

    test('manual > toggle on the migration column also lands on '
        'pos 0 of the new week (#71 fix applies to both paths)', () async {
      // _migrateTaskToNextWeek is reached via cycleMarker on the >
      // column; the user explicitly chose to carry the row forward.
      // The same option-(a) rule applies — the migrated copy gets
      // one dot at pos 0, regardless of source positions.
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'manual';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      final newColIds = await seedWeeklyBoard(
        boardId: newBoardId,
        createdAt: DateTime.now(),
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'manual',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      // Source has a dot at pos 4 (Fri); user explicitly toggles >.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[4],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      // Cycle the migration column (pos 7) — empty → >.
      // This is the path that calls _migrateTaskToNextWeek.
      await container
          .read(markerActionsProvider)
          .cycleMarker(
            boardId: lastBoardId,
            taskId: taskId,
            columnId: lastColIds[7],
          );

      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere((t) => t.title == 'manual');
      final markerRepo = container.read(markerRepositoryProvider);

      final mon = await markerRepo.get(migrated.id, newColIds[0]);
      final fri = await markerRepo.get(migrated.id, newColIds[4]);
      expect(
        mon?.symbol,
        MarkerSymbol.dot,
        reason: 'manual > toggle migration also lands on Mon',
      );
      expect(fri, isNull, reason: 'source position (Fri) is not preserved');
    });
  });

  group('in-progress (/) carries forward to today (#88)', () {
    test('past-day / on current week + no x → today gets a fresh dot, '
        'past / preserved', () async {
      // Reproduces the test2 scenario observed on 2026-05-09 Sat:
      //   Phase C's flagInProgressForToday wrote / on Fri (pos 4)
      //   when the user toggled a subtask. The next morning (Sat,
      //   pos 5) the daily catch-up didn't drop a dot on today,
      //   leaving the row visually-stuck on Friday's /.
      const boardId = 'this-week';
      const taskId = 'test2';

      // Seed a CURRENT-week board so the carry-forward target is
      // today's column (not next week). seedWeeklyBoard uses
      // startOfWeek(now) for weekStart so the autoFill's
      // boardWeekStart == currentWeekStart check passes.
      final colIds = await seedWeeklyBoard(boardId: boardId);

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'test2',
          position: 0,
          createdAt: DateTime.now().toUtc(),
        ),
      );

      // Place / on a past-day column. Pick the column right before
      // today. Skip the test on Mon (no past) since there's no past
      // day to put / on.
      final now = DateTime.now();
      final todayPos = (now.weekday - DateTime.monday + 7) % 7;
      if (todayPos == 0) return;
      final slashPos = todayPos - 1;
      await seedMarker(
        taskId: taskId,
        columnId: colIds[slashPos],
        boardId: boardId,
        symbol: MarkerSymbol.slash,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);

      // Past / preserved (history of "I started this").
      final past = await markerRepo.get(taskId, colIds[slashPos]);
      expect(
        past?.symbol,
        MarkerSymbol.slash,
        reason:
            'past-day / represents real work — never rewritten '
            'to > by the catch-up',
      );

      // Today gets a fresh dot.
      final today = await markerRepo.get(taskId, colIds[todayPos]);
      expect(
        today?.symbol,
        MarkerSymbol.dot,
        reason:
            'in-progress task on a past day + no done marker '
            'must carry forward to today',
      );

      // Migration column stays empty — this is current-week
      // carry-forward, not next-week migration.
      final migCol = await markerRepo.get(taskId, colIds[7]);
      expect(migCol, isNull);
    });

    test('past / + x in the same week → today does NOT get a dot '
        '(sticky-done via #72 still applies)', () async {
      const boardId = 'this-week';
      const taskId = 'test2-done';

      final colIds = await seedWeeklyBoard(boardId: boardId);

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'test2-done',
          position: 0,
          createdAt: DateTime.now().toUtc(),
        ),
      );

      final now = DateTime.now();
      final todayPos = (now.weekday - DateTime.monday + 7) % 7;
      if (todayPos < 2) return;
      const slashPos = 0;
      const donePos = 1;

      await seedMarker(
        taskId: taskId,
        columnId: colIds[slashPos],
        boardId: boardId,
        symbol: MarkerSymbol.slash,
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[donePos],
        boardId: boardId,
        symbol: MarkerSymbol.x,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: boardId);

      final markerRepo = container.read(markerRepositoryProvider);
      final today = await markerRepo.get(taskId, colIds[todayPos]);
      expect(
        today,
        isNull,
        reason:
            'completed-row guard from #72 trumps the slash '
            'carry-forward — done is sticky',
      );
    });

    test('past-WEEK board with only / → task migrates to current '
        'week (Mon dot via #71)', () async {
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'in-progress-task';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      final newColIds = await seedWeeklyBoard(
        boardId: newBoardId,
        createdAt: DateTime.now(),
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'in-progress-task',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      // Only marker is / on Wed (pos 2) of last week.
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[2],
        boardId: lastBoardId,
        symbol: MarkerSymbol.slash,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere(
        (t) => t.title == 'in-progress-task',
        orElse: () => throw StateError('expected a migration'),
      );
      final markerRepo = container.read(markerRepositoryProvider);
      final mon = await markerRepo.get(migrated.id, newColIds[0]);
      expect(
        mon?.symbol,
        MarkerSymbol.dot,
        reason:
            'past-week / triggers full migration; per #71 the '
            'dot lands on Monday of the new week',
      );

      final past = await markerRepo.get(taskId, lastColIds[2]);
      expect(past?.symbol, MarkerSymbol.slash);
    });
  });

  group('subtasks carry forward on migration (#89)', () {
    test('autoFillMissedDays migration copies subtasks with '
        'preserved checked state', () async {
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'task-with-subtasks';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      await seedWeeklyBoard(boardId: newBoardId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'task-with-subtasks',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[2],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      // Seed 3 subtasks — two unchecked, one done.
      final subtaskRepo = container.read(subtaskRepositoryProvider);
      final t0 = DateTime.utc(2026, 5, 4);
      await subtaskRepo.create(
        Subtask(
          id: 'st-a',
          taskId: taskId,
          title: 'a',
          done: true,
          position: 0,
          createdAt: t0,
          updatedAt: t0,
        ),
      );
      await subtaskRepo.create(
        Subtask(
          id: 'st-b',
          taskId: taskId,
          title: 'b',
          position: 1,
          createdAt: t0,
          updatedAt: t0,
        ),
      );
      await subtaskRepo.create(
        Subtask(
          id: 'st-c',
          taskId: taskId,
          title: 'c',
          position: 2,
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      // Migrated copy on the new board.
      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere(
        (t) => t.title == 'task-with-subtasks',
        orElse: () => throw StateError('expected a migration'),
      );

      // Subtasks copied with titles, positions, AND done state.
      final copied = await subtaskRepo.getByTask(migrated.id);
      expect(copied.map((s) => s.title), ['a', 'b', 'c']);
      expect(
        copied.map((s) => s.done),
        [true, false, false],
        reason:
            'preserve done-state so the user sees what they '
            'got done before running out of time (#80 spec)',
      );

      // Copies have new uuids — never reuse the source ids.
      expect(copied.map((s) => s.id).toSet(), isNot(contains('st-a')));

      // Source task's subtasks are untouched.
      final source = await subtaskRepo.getByTask(taskId);
      expect(source, hasLength(3));
      expect(source.map((s) => s.id), containsAll(['st-a', 'st-b', 'st-c']));
    });

    test('task with no subtasks migrates cleanly — no crash, no '
        'spurious rows', () async {
      const lastBoardId = 'last-week';
      const newBoardId = 'this-week';
      const taskId = 'no-subtasks';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );
      await seedWeeklyBoard(boardId: newBoardId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'no-subtasks',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      await seedMarker(
        taskId: taskId,
        columnId: lastColIds[2],
        boardId: lastBoardId,
        symbol: MarkerSymbol.dot,
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: lastBoardId);

      final newTasks = await taskRepo.getByBoard(newBoardId);
      final migrated = newTasks.firstWhere((t) => t.title == 'no-subtasks');
      final subtaskRepo = container.read(subtaskRepositoryProvider);
      final copied = await subtaskRepo.getByTask(migrated.id);
      expect(copied, isEmpty);
    });

    test('manual > toggle path (_migrateTaskToNextWeek) also copies '
        'subtasks', () async {
      const lastBoardId = 'last-week';
      const taskId = 'manual-migrate';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final lastColIds = await seedWeeklyBoard(
        boardId: lastBoardId,
        createdAt: lastWeek,
      );

      final taskRepo = container.read(taskRepositoryProvider);
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: lastBoardId,
          title: 'manual-migrate',
          position: 0,
          createdAt: lastWeek,
        ),
      );

      final subtaskRepo = container.read(subtaskRepositoryProvider);
      final t0 = DateTime.utc(2026, 5, 4);
      await subtaskRepo.create(
        Subtask(
          id: 'mst-1',
          taskId: taskId,
          title: 'step 1',
          position: 0,
          createdAt: t0,
          updatedAt: t0,
        ),
      );
      await subtaskRepo.create(
        Subtask(
          id: 'mst-2',
          taskId: taskId,
          title: 'step 2',
          position: 1,
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      // Cycle the migration column (pos 7) — empty → >, which
      // triggers _migrateTaskToNextWeek.
      await container
          .read(markerActionsProvider)
          .cycleMarker(
            boardId: lastBoardId,
            taskId: taskId,
            columnId: lastColIds[7],
          );

      // Manual migration's target is "next week from this board" =
      // current week (last week + 7 days).
      final boards = await container.read(boardRepositoryProvider).listAll();
      final newBoard = boards.firstWhere(
        (b) => b.id != lastBoardId,
        orElse: () => throw StateError('expected next-week board created'),
      );
      final newTasks = await taskRepo.getByBoard(newBoard.id);
      final migrated = newTasks.firstWhere(
        (t) => t.title == 'manual-migrate',
        orElse: () => throw StateError('expected migrated copy'),
      );

      final copied = await subtaskRepo.getByTask(migrated.id);
      expect(copied.map((s) => s.title), ['step 1', 'step 2']);
    });
  });

  group('dedup is robust to stale migratedFromBoardId (#70 H2)', () {
    test('existing migration on target with stale '
        'migratedFromBoardId still blocks a duplicate when the same '
        'source task is re-encountered', () async {
      // Reproduces the most likely root cause of the duplicate-
      // migration bug observed on 2026-05-05: an existing migration
      // on the target board pointed at a source-board id ("x_OLD")
      // that no longer matches the current source-board id ("x1") —
      // possibly because BoardDeduper merged a duplicate source
      // board, or a recovery wipe + pull recreated the source under
      // a new uuid. The current dedup filters on migratedFromBoardId
      // == boardId, so a stale id means dedup misses the existing
      // migration and a duplicate is created.
      //
      // The fix: match on migratedFromTaskId alone, scoped to the
      // target board. Source-task uuids are globally unique, so a
      // task migrating into the same target week is unique even if
      // the source board uuid has drifted.
      const sourceId = 'x1';
      const staleSourceId = 'x_OLD';
      const targetId = 'this-week';
      const taskId = 't1';
      const existingMigrationId = 'pre-existing-migration';

      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final colIds = await seedWeeklyBoard(
        boardId: sourceId,
        createdAt: lastWeek,
      );
      await seedWeeklyBoard(boardId: targetId, createdAt: DateTime.now());

      final taskRepo = container.read(taskRepositoryProvider);

      // Source task with a dot — about to trigger migration.
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: sourceId,
          title: 'recovered task',
          position: 0,
          createdAt: lastWeek,
        ),
      );
      await seedMarker(
        taskId: taskId,
        columnId: colIds[2],
        boardId: sourceId,
        symbol: MarkerSymbol.dot,
      );

      // Pre-existing migration on the target board, pointing at a
      // stale source-board id (the duplicated/merged-away one).
      await taskRepo.create(
        Task(
          id: existingMigrationId,
          boardId: targetId,
          title: 'recovered task',
          position: 0,
          createdAt: DateTime.now(),
          migratedFromBoardId: staleSourceId,
          migratedFromTaskId: taskId,
        ),
      );

      await container
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: sourceId);

      // After the catch-up: target should have ONE migration for
      // this source task, not two.
      final targetTasks = await taskRepo.getByBoard(targetId);
      final matches = targetTasks
          .where((t) => t.migratedFromTaskId == taskId)
          .toList();
      expect(
        matches,
        hasLength(1),
        reason:
            'dedup must catch the existing migration even '
            'when its migratedFromBoardId is stale — otherwise a '
            'duplicate row appears with the same source task id',
      );
    });
  });

  group('migration column constraint', () {
    test('cycleMarker on > column toggles empty ↔ migratedForward', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);
      final migrationColId = colIds[7]; // > column

      final actions = container.read(markerActionsProvider);
      final markerRepo = container.read(markerRepositoryProvider);

      // Empty → >
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: migrationColId,
      );
      final after1 = await markerRepo.get(taskId, migrationColId);
      expect(after1!.symbol, MarkerSymbol.migratedForward);

      // > → empty
      await actions.cycleMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: migrationColId,
      );
      final after2 = await markerRepo.get(taskId, migrationColId);
      expect(after2, isNull);
    });

    test('setMarker rejects non-> symbols on migration column', () async {
      const boardId = 'board-1';
      const taskId = 'task-1';
      final colIds = await seedWeeklyBoard(boardId: boardId);
      final migrationColId = colIds[7];

      final actions = container.read(markerActionsProvider);
      final markerRepo = container.read(markerRepositoryProvider);

      // Try to set a dot — should be silently rejected.
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: migrationColId,
        symbol: MarkerSymbol.dot,
      );
      final after = await markerRepo.get(taskId, migrationColId);
      expect(after, isNull);

      // Setting > should work.
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: migrationColId,
        symbol: MarkerSymbol.migratedForward,
      );
      final afterSet = await markerRepo.get(taskId, migrationColId);
      expect(afterSet!.symbol, MarkerSymbol.migratedForward);

      // Clearing should work.
      await actions.setMarker(
        boardId: boardId,
        taskId: taskId,
        columnId: migrationColId,
        symbol: null,
      );
      final afterClear = await markerRepo.get(taskId, migrationColId);
      expect(afterClear, isNull);
    });
  });
}
