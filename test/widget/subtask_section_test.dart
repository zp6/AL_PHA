import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/task/data/subtask_repository.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/domain/task_state.dart';
import 'package:planyr/features/task/presentation/subtask_section.dart';
import 'package:planyr/shared/providers.dart';

import '../helpers/helpers.dart';

/// Coverage for #80 Phase B — SubtaskSection widget.

void main() {
  const taskId = 'task-1';
  const boardId = 'board-1';
  const uuid = Uuid();

  Future<ProviderContainer> pumpSection(
    WidgetTester tester, {
    bool isLocked = false,
  }) async {
    final container = await tester.pumpApp(
      SubtaskSection(
        taskId: taskId,
        boardId: boardId,
        isLocked: isLocked,
      ),
    );
    await seedBoard(container, board: makeBoard(id: boardId));
    await seedTask(
      container,
      task: makeTask(id: taskId, boardId: boardId),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<Subtask> seedSubtask(
    SubtaskRepository repo, {
    required String title,
    required int position,
    bool done = false,
  }) {
    final now = DateTime.now().toUtc();
    return repo.create(Subtask(
      id: uuid.v4(),
      taskId: taskId,
      title: title,
      done: done,
      position: position,
      createdAt: now,
      updatedAt: now,
    ));
  }

  testWidgets('Add subtask via the bottom field creates a row',
      (tester) async {
    final container = await pumpSection(tester);

    expect(find.text('Add subtask'), findsOneWidget);

    // Type into the add field and submit.
    await tester.enterText(find.byType(TextField).last, 'Empty kitchen');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final repo = container.read(subtaskRepositoryProvider);
    final subtasks = await repo.getByTask(taskId);
    expect(subtasks, hasLength(1));
    expect(subtasks.first.title, 'Empty kitchen');
    expect(subtasks.first.done, isFalse);
  });

  testWidgets('Tapping the checkbox toggles done state', (tester) async {
    final container = await pumpSection(tester);
    final repo = container.read(subtaskRepositoryProvider);
    await seedSubtask(repo, title: 'Wheel bin out', position: 0);
    await tester.pumpAndSettle();

    expect(find.byType(Checkbox), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();

    final subtasks = await repo.getByTask(taskId);
    expect(subtasks.single.done, isTrue);
  });

  testWidgets('Delete button removes the subtask', (tester) async {
    final container = await pumpSection(tester);
    final repo = container.read(subtaskRepositoryProvider);
    await seedSubtask(repo, title: 'Doomed item', position: 0);
    await tester.pumpAndSettle();

    expect(find.text('Doomed item'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(await repo.getByTask(taskId), isEmpty);
  });

  testWidgets('isLocked hides Add field, hides delete, disables checkbox',
      (tester) async {
    final container = await pumpSection(tester, isLocked: true);
    final repo = container.read(subtaskRepositoryProvider);
    await seedSubtask(repo, title: 'Locked item', position: 0);
    await tester.pumpAndSettle();

    // Add field is gone.
    expect(find.text('Add subtask'), findsNothing);
    // Delete icon is gone.
    expect(find.byIcon(Icons.close), findsNothing);
    // Checkbox is rendered but disabled (onChanged is null).
    final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
    expect(checkbox.onChanged, isNull);
  });

  testWidgets('onToggled callback fires when a subtask is checked',
      (tester) async {
    Subtask? toggled;
    final container = await tester.pumpApp(
      SubtaskSection(
        taskId: taskId,
        boardId: boardId,
        onToggled: (s) => toggled = s,
      ),
    );
    await seedBoard(container, board: makeBoard(id: boardId));
    await seedTask(
      container,
      task: makeTask(id: taskId, boardId: boardId),
    );
    final repo = container.read(subtaskRepositoryProvider);
    await seedSubtask(repo, title: 'item', position: 0);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();

    expect(toggled, isNotNull);
    expect(toggled!.done, isTrue,
        reason: 'callback fires with the post-toggle state, '
            'driving Phase C auto-progress wiring');
  });

  group('won\'t-do/cancelled parent locks subtasks', () {
    testWidgets('locked when task.state == wontDo', (tester) async {
      final container = await tester.pumpApp(
        Builder(builder: (context) {
          // Locked is determined by the host (task_detail_sheet), so
          // the section just gets isLocked=true here.
          return const SubtaskSection(
            taskId: taskId,
            boardId: boardId,
            isLocked: true,
          );
        }),
      );
      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(
          id: taskId,
          boardId: boardId,
          state: TaskState.wontDo,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add subtask'), findsNothing);
    });
  });

  group("inline 'Mark task as done' button (#91)", () {
    testWidgets('hidden when there are no subtasks', (tester) async {
      await pumpSection(tester);
      expect(find.text('Mark task as done'), findsNothing);
    });

    testWidgets('hidden when at least one subtask is unchecked',
        (tester) async {
      final container = await pumpSection(tester);
      final repo = container.read(subtaskRepositoryProvider);
      await seedSubtask(repo, title: 'a', position: 0, done: true);
      await seedSubtask(repo, title: 'b', position: 1);
      await tester.pumpAndSettle();
      expect(find.text('Mark task as done'), findsNothing);
    });

    testWidgets('visible when every subtask is done', (tester) async {
      final container = await pumpSection(tester);
      final repo = container.read(subtaskRepositoryProvider);
      await seedSubtask(repo, title: 'a', position: 0, done: true);
      await seedSubtask(repo, title: 'b', position: 1, done: true);
      await tester.pumpAndSettle();
      expect(find.text('Mark task as done'), findsOneWidget);
    });

    testWidgets('hidden when isLocked even if all subtasks done',
        (tester) async {
      final container = await pumpSection(tester, isLocked: true);
      final repo = container.read(subtaskRepositoryProvider);
      await seedSubtask(repo, title: 'a', position: 0, done: true);
      await tester.pumpAndSettle();
      expect(find.text('Mark task as done'), findsNothing);
    });

    testWidgets('tapping the button drops x on today\'s column '
        '(current-week board)', (tester) async {
      // Real wall-clock today + a board whose weekStart matches
      // startOfWeek(now) so MarkerActions.markTaskDone treats it
      // as current week.
      final container = await tester.pumpApp(
        const SubtaskSection(
          taskId: taskId,
          boardId: boardId,
        ),
      );
      await seedBoard(
        container,
        board: makeBoard(id: boardId).copyWith(
          weekStart: _startOfThisWeek(),
        ),
      );
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      // Seed 7 day-columns with the right positions so markTaskDone
      // can find today's column.
      for (var i = 0; i < 7; i++) {
        await seedColumn(
          container,
          column: makeColumn(
            id: 'col-$i',
            boardId: boardId,
            position: i,
            type: ColumnType.date,
          ),
        );
      }
      final repo = container.read(subtaskRepositoryProvider);
      await seedSubtask(repo, title: 'a', position: 0, done: true);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mark task as done'));
      await tester.pumpAndSettle();

      final todayOffset =
          (DateTime.now().weekday - DateTime.monday + 7) % 7;
      final marker = await container
          .read(markerRepositoryProvider)
          .get(taskId, 'col-$todayOffset');
      expect(marker?.symbol, MarkerSymbol.x,
          reason: 'markTaskDone drops ✓ on today\'s column');
    });
  });
}

DateTime _startOfThisWeek() {
  final now = DateTime.now();
  final diff = (now.weekday - DateTime.monday + 7) % 7;
  final mon = DateTime(now.year, now.month, now.day - diff);
  return DateTime.utc(mon.year, mon.month, mon.day);
}
