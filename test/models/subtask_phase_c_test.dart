import 'dart:convert';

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
import 'package:planyr/features/marker/providers/marker_providers.dart';
import 'package:planyr/features/series/domain/recurring_series.dart';
import 'package:planyr/features/series/providers/series_providers.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

/// Phase C coverage for #80 — auto-progress + recurring template.

const _uuid = Uuid();

void main() {
  late PlanyrDatabase db;
  late ProviderContainer container;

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

  Future<({String boardId, List<String> colIds})> seedCurrentWeekBoard() async {
    final boardId = _uuid.v4();
    const firstDay = DateTime.monday;
    final weekStart = startOfWeek(DateTime.now(), firstDay: firstDay);
    final boardRepo = container.read(boardRepositoryProvider);
    await boardRepo.create(
      Board(
        id: boardId,
        name: 'Current week',
        type: BoardType.weekly,
        createdAt: DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
        weekStart: weekStart,
      ),
    );
    final columnRepo = container.read(columnRepositoryProvider);
    final colIds = <String>[];
    final labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S', '>'];
    for (var i = 0; i < labels.length; i++) {
      final id = '$boardId-col-$i';
      colIds.add(id);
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
    return (boardId: boardId, colIds: colIds);
  }

  group('flagInProgressForToday — auto-progress (#80)', () {
    test('drops a / on today\'s column when no marker exists', () async {
      final ctx = await seedCurrentWeekBoard();
      final taskId = _uuid.v4();
      await container
          .read(taskRepositoryProvider)
          .create(
            Task(
              id: taskId,
              boardId: ctx.boardId,
              title: 't',
              position: 0,
              createdAt: DateTime.now().toUtc(),
            ),
          );

      await container
          .read(markerActionsProvider)
          .flagInProgressForToday(boardId: ctx.boardId, taskId: taskId);

      final todayOffset = (DateTime.now().weekday - DateTime.monday + 7) % 7;
      final todayCol = ctx.colIds[todayOffset];
      final marker = await container
          .read(markerRepositoryProvider)
          .get(taskId, todayCol);
      expect(marker?.symbol, MarkerSymbol.slash);
    });

    test('upgrades a dot to / on today\'s column', () async {
      final ctx = await seedCurrentWeekBoard();
      final taskId = _uuid.v4();
      await container
          .read(taskRepositoryProvider)
          .create(
            Task(
              id: taskId,
              boardId: ctx.boardId,
              title: 't',
              position: 0,
              createdAt: DateTime.now().toUtc(),
            ),
          );

      final todayOffset = (DateTime.now().weekday - DateTime.monday + 7) % 7;
      final todayCol = ctx.colIds[todayOffset];
      await container
          .read(markerRepositoryProvider)
          .set(
            Marker(
              id: _uuid.v4(),
              taskId: taskId,
              columnId: todayCol,
              boardId: ctx.boardId,
              symbol: MarkerSymbol.dot,
              updatedAt: DateTime.now().toUtc(),
            ),
          );

      await container
          .read(markerActionsProvider)
          .flagInProgressForToday(boardId: ctx.boardId, taskId: taskId);

      final after = await container
          .read(markerRepositoryProvider)
          .get(taskId, todayCol);
      expect(after?.symbol, MarkerSymbol.slash);
    });

    test('sticky-done: never downgrades a ✓ to /', () async {
      final ctx = await seedCurrentWeekBoard();
      final taskId = _uuid.v4();
      await container
          .read(taskRepositoryProvider)
          .create(
            Task(
              id: taskId,
              boardId: ctx.boardId,
              title: 't',
              position: 0,
              createdAt: DateTime.now().toUtc(),
            ),
          );

      final todayOffset = (DateTime.now().weekday - DateTime.monday + 7) % 7;
      final todayCol = ctx.colIds[todayOffset];
      await container
          .read(markerRepositoryProvider)
          .set(
            Marker(
              id: _uuid.v4(),
              taskId: taskId,
              columnId: todayCol,
              boardId: ctx.boardId,
              symbol: MarkerSymbol.x,
              updatedAt: DateTime.now().toUtc(),
            ),
          );

      await container
          .read(markerActionsProvider)
          .flagInProgressForToday(boardId: ctx.boardId, taskId: taskId);

      final after = await container
          .read(markerRepositoryProvider)
          .get(taskId, todayCol);
      expect(
        after?.symbol,
        MarkerSymbol.x,
        reason:
            'subtask activity must not downgrade a resolved '
            'task back to in-progress',
      );
    });

    test('does nothing for past-week boards (today is not on it)', () async {
      // Seed a board for last week.
      final lastWeek = DateTime.now().subtract(const Duration(days: 7));
      final boardId = _uuid.v4();
      final boardRepo = container.read(boardRepositoryProvider);
      await boardRepo.create(
        Board(
          id: boardId,
          name: 'last',
          type: BoardType.weekly,
          createdAt: lastWeek.toUtc(),
          updatedAt: lastWeek.toUtc(),
          weekStart: startOfWeek(lastWeek),
        ),
      );
      final columnRepo = container.read(columnRepositoryProvider);
      final colIds = <String>[];
      for (var i = 0; i < 7; i++) {
        final id = '$boardId-col-$i';
        colIds.add(id);
        await columnRepo.create(
          BoardColumn(
            id: id,
            boardId: boardId,
            label: 'X',
            position: i,
            type: ColumnType.date,
          ),
        );
      }

      final taskId = _uuid.v4();
      await container
          .read(taskRepositoryProvider)
          .create(
            Task(
              id: taskId,
              boardId: boardId,
              title: 't',
              position: 0,
              createdAt: lastWeek.toUtc(),
            ),
          );

      await container
          .read(markerActionsProvider)
          .flagInProgressForToday(boardId: boardId, taskId: taskId);

      // No markers should exist on this board after the call.
      final markers = await container
          .read(markerRepositoryProvider)
          .getByBoard(boardId);
      expect(
        markers,
        isEmpty,
        reason:
            'past-week boards do not include today; the '
            'auto-progress hook is a no-op',
      );
    });
  });

  group('series subtask template materialization (#80)', () {
    test('materialize spawns subtasks from a non-empty template, '
        'all unchecked', () async {
      // Seed series with 3 template subtasks.
      final seriesRepo = container.read(seriesRepositoryProvider);
      final series = await seriesRepo.create(
        RecurringSeries(
          id: _uuid.v4(),
          title: 'Take out trash',
          recurrenceRule: 'FREQ=WEEKLY;BYDAY=MO',
          createdAt: DateTime.now().toUtc(),
          subtasksTemplate: jsonEncode([
            {'title': 'Empty kitchen', 'position': 0},
            {'title': 'Empty bathroom', 'position': 1},
            {'title': 'Wheel bin out', 'position': 2},
          ]),
        ),
      );

      final ctx = await seedCurrentWeekBoard();
      final task = await container
          .read(seriesActionsProvider)
          .materialize(series: series, boardId: ctx.boardId);

      final subtaskRepo = container.read(subtaskRepositoryProvider);
      final spawned = await subtaskRepo.getByTask(task.id);
      expect(spawned.map((s) => s.title), [
        'Empty kitchen',
        'Empty bathroom',
        'Wheel bin out',
      ]);
      expect(
        spawned.every((s) => !s.done),
        isTrue,
        reason: 'fresh instance starts with all items unchecked',
      );
    });

    test('materialize with an empty template creates no subtasks', () async {
      final seriesRepo = container.read(seriesRepositoryProvider);
      final series = await seriesRepo.create(
        RecurringSeries(
          id: _uuid.v4(),
          title: 'Standalone',
          recurrenceRule: 'FREQ=WEEKLY;BYDAY=MO',
          createdAt: DateTime.now().toUtc(),
        ),
      );

      final ctx = await seedCurrentWeekBoard();
      final task = await container
          .read(seriesActionsProvider)
          .materialize(series: series, boardId: ctx.boardId);

      final spawned = await container
          .read(subtaskRepositoryProvider)
          .getByTask(task.id);
      expect(spawned, isEmpty);
    });

    test('malformed template is gracefully ignored', () async {
      final seriesRepo = container.read(seriesRepositoryProvider);
      final series = await seriesRepo.create(
        RecurringSeries(
          id: _uuid.v4(),
          title: 'Bad template',
          recurrenceRule: 'FREQ=WEEKLY;BYDAY=MO',
          createdAt: DateTime.now().toUtc(),
          subtasksTemplate: 'not json',
        ),
      );

      final ctx = await seedCurrentWeekBoard();
      final task = await container
          .read(seriesActionsProvider)
          .materialize(series: series, boardId: ctx.boardId);

      // No crash; no subtasks. Series is editable to recover.
      final spawned = await container
          .read(subtaskRepositoryProvider)
          .getByTask(task.id);
      expect(spawned, isEmpty);
    });
  });
}
