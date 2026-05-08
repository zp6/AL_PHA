import 'dart:convert';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';
import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/preferences/providers/preferences_providers.dart';
import 'package:planyr/features/series/domain/recurring_series.dart';
import 'package:planyr/features/task/domain/recurrence.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

part 'series_providers.g.dart';

@riverpod
Stream<List<RecurringSeries>> activeSeries(ActiveSeriesRef ref) {
  return ref.watch(seriesRepositoryProvider).watchActive();
}

@riverpod
SeriesActions seriesActions(SeriesActionsRef ref) =>
    SeriesActions(ref);

class SeriesActions {
  final SeriesActionsRef _ref;
  static const _uuid = Uuid();

  SeriesActions(this._ref);

  /// Creates a new recurring series from a task's properties.
  /// [boardWeekStart] anchors the interval calculation — the
  /// series will appear on weeks that are a multiple of the
  /// interval away from this date.
  Future<RecurringSeries> createFromTask(
    Task task, {
    DateTime? boardWeekStart,
  }) async {
    final repo = _ref.read(seriesRepositoryProvider);
    final series = RecurringSeries(
      id: _uuid.v4(),
      title: task.title,
      description: task.description,
      priority: task.priority,
      recurrenceRule: task.recurrenceRule!,
      isEvent: task.isEvent,
      scheduledTime: task.scheduledTime,
      createdAt: (boardWeekStart ?? DateTime.now()).toUtc(),
    );
    await repo.create(series);

    // Copy task tags to series tags.
    final taskTagRepo = _ref.read(taskTagRepositoryProvider);
    final seriesTagRepo = _ref.read(seriesTagRepositoryProvider);
    final tags = await taskTagRepo.getTagsForTask(task.id);
    if (tags.isNotEmpty) {
      await seriesTagRepo.setTagsForSeries(
        series.id,
        tags.map((t) => t.id).toList(),
      );
    }

    // Link the task to the series.
    final taskRepo = _ref.read(taskRepositoryProvider);
    await taskRepo.update(task.copyWith(seriesId: series.id));

    return series;
  }

  /// Materializes a virtual series instance as a real Task on
  /// the given board. Returns the new or existing Task.
  Future<Task> materialize({
    required RecurringSeries series,
    required String boardId,
  }) async {
    final taskRepo = _ref.read(taskRepositoryProvider);

    // Safety check: don't create a duplicate if already materialized.
    // But ensure the existing task has the latest series tags.
    final existing = await taskRepo.getByBoard(boardId);
    final match = existing
        .where((t) => t.seriesId == series.id || t.title == series.title)
        .firstOrNull;
    if (match != null) {
      // Ensure tags are synced even on pre-existing tasks.
      final seriesTagRepo = _ref.read(seriesTagRepositoryProvider);
      final taskTagRepo = _ref.read(taskTagRepositoryProvider);
      final sTags = await seriesTagRepo.getTagsForSeries(series.id);
      if (sTags.isNotEmpty) {
        final existingTags = await taskTagRepo.getTagsForTask(match.id);
        if (existingTags.length != sTags.length) {
          await taskTagRepo.setTagsForTask(
            match.id,
            sTags.map((t) => t.id).toList(),
          );
        }
      }
      return match;
    }

    final markerRepo = _ref.read(markerRepositoryProvider);
    final columnRepo = _ref.read(columnRepositoryProvider);
    final taskTagRepo = _ref.read(taskTagRepositoryProvider);
    final seriesTagRepo = _ref.read(seriesTagRepositoryProvider);

    final existingTasks = await taskRepo.getByBoard(boardId);
    final taskId = _uuid.v4();
    final now = DateTime.now().toUtc();

    final task = Task(
      id: taskId,
      boardId: boardId,
      title: series.title,
      description: series.description,
      priority: series.priority,
      position: existingTasks.length,
      createdAt: now,
      isEvent: series.isEvent,
      scheduledTime: series.scheduledTime,
      recurrenceRule: series.recurrenceRule,
      seriesId: series.id,
    );

    await taskRepo.create(task);

    // Place markers on the days this rule schedules for THIS week.
    // For weekly/biweekly that's the rule's BYDAY. For monthly /
    // yearly it's the day-of-week the anchor date falls on inside
    // this board's week — different from week to week. Earlier this
    // used parseRRule(...).days, which is BYDAY-only and therefore
    // empty for monthly/yearly, so virtual instances would
    // materialize with no markers at all.
    final boardRepo = _ref.read(boardRepositoryProvider);
    final Board? board = await boardRepo.getById(boardId);
    final firstDay = _ref.read(preferencesProvider).firstDayOfWeek;
    final weekStart = board?.weekStart ??
        startOfWeek(board?.createdAt ?? now, firstDay: firstDay);
    final days = scheduledDaysForWeek(
      series.recurrenceRule,
      weekStart,
      series.createdAt,
      firstDay: firstDay,
    );
    if (days.isNotEmpty) {
      final columns = await columnRepo.getByBoard(boardId);
      final sym = series.isEvent
          ? MarkerSymbol.event
          : MarkerSymbol.dot;
      for (final col in columns) {
        if (col.type == ColumnType.date &&
            days.contains(col.position)) {
          await markerRepo.set(
            Marker(
              id: _uuid.v4(),
              taskId: taskId,
              columnId: col.id,
              boardId: boardId,
              symbol: sym,
              updatedAt: now,
            ),
          );
        }
      }
    }

    // Copy series tags to task tags.
    final seriesTags =
        await seriesTagRepo.getTagsForSeries(series.id);
    if (seriesTags.isNotEmpty) {
      await taskTagRepo.setTagsForTask(
        taskId,
        seriesTags.map((t) => t.id).toList(),
      );
    }

    // Spawn subtasks from the series template (#80). Each new
    // instance gets a fresh copy with all items unchecked,
    // regardless of whether the previous instance was completed.
    await _spawnSubtasksFromTemplate(
      series: series,
      taskId: taskId,
      now: now,
    );

    return task;
  }

  /// Materializes the series.subtasksTemplate JSON list into rows in
  /// the subtasks table for [taskId]. Items are checked-off-by-default
  /// false and ordered by their `position` field in the template.
  Future<void> _spawnSubtasksFromTemplate({
    required RecurringSeries series,
    required String taskId,
    required DateTime now,
  }) async {
    if (series.subtasksTemplate.isEmpty ||
        series.subtasksTemplate == '[]') {
      return;
    }
    final List<dynamic> raw;
    try {
      raw = jsonDecode(series.subtasksTemplate) as List<dynamic>;
    } catch (_) {
      // Defensive — malformed template shouldn't break
      // materialization. The series can be repaired by editing.
      return;
    }
    final subtaskRepo = _ref.read(subtaskRepositoryProvider);
    for (final entry in raw) {
      if (entry is! Map<String, dynamic>) continue;
      final title = entry['title'] as String?;
      final position = entry['position'] as int?;
      if (title == null || position == null) continue;
      await subtaskRepo.create(Subtask(
        id: _uuid.v4(),
        taskId: taskId,
        title: title,
        done: false,
        position: position,
        createdAt: now,
        updatedAt: now,
      ));
    }
  }

  /// Updates the series definition. All future virtual instances
  /// automatically reflect the change.
  Future<void> updateSeries(RecurringSeries updated,
      {List<String>? tagIds}) async {
    final repo = _ref.read(seriesRepositoryProvider);
    await repo.update(updated);
    if (tagIds != null) {
      final seriesTagRepo = _ref.read(seriesTagRepositoryProvider);
      await seriesTagRepo.setTagsForSeries(updated.id, tagIds);
    }
  }

  /// Ends the series — no new virtual instances will be generated.
  Future<void> endSeries(String seriesId) async {
    await _ref.read(seriesRepositoryProvider).end(seriesId);
  }

  /// Deletes the series and all materialized instances.
  Future<void> deleteSeries(String seriesId) async {
    final taskRepo = _ref.read(taskRepositoryProvider);
    final noteRepo = _ref.read(taskNoteRepositoryProvider);
    final taskTagRepo = _ref.read(taskTagRepositoryProvider);

    // Delete all materialized instances.
    final instances = await taskRepo.getBySeriesId(seriesId);
    for (final inst in instances) {
      await noteRepo.deleteByTask(inst.id);
      await taskTagRepo.deleteByTask(inst.id);
      await taskRepo.delete(inst.id);
    }

    // Delete the series itself.
    await _ref.read(seriesRepositoryProvider).delete(seriesId);
  }
}
