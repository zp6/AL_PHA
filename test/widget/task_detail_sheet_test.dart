import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/features/task/data/task_note_repository.dart';
import 'package:planyr/features/task/domain/task_note.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/presentation/task_detail_sheet.dart';
import 'package:planyr/features/task/providers/subtask_providers.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';

import '../helpers/test_data.dart';

/// Minimal in-memory note repository that avoids Drift streams.
class _FakeTaskNoteRepository implements TaskNoteRepository {
  @override
  Future<TaskNote> create(TaskNote note) async => note;
  @override
  Future<TaskNote> update(TaskNote note) async => note;
  @override
  Future<void> delete(String id) async {}
  @override
  Future<void> deleteByTask(String taskId) async {}
  @override
  Future<List<TaskNote>> getByTask(String taskId) async => [];
  @override
  Stream<List<TaskNote>> watchByTask(String taskId) =>
      Stream.value(<TaskNote>[]);
}

void main() {
  group('TaskDetailSheet', () {
    late Task task;

    setUp(() {
      task = makeTask(
        title: 'Buy groceries',
        description: 'Milk, eggs, bread',
        priority: 2,
        deadline: DateTime(2026, 3, 20),
      );
    });

    Widget buildSubject(
      WidgetTester tester, {
      Future<void> Function(Task)? onSave,
      VoidCallback? onDelete,
      VoidCallback? onDeleteAll,
    }) {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // #86's initState fires a microtask through taskRepositoryProvider
      // to snapshot updated_at. That requires planyrDatabaseProvider to
      // be overridden — give it an empty in-memory DB. `getUpdatedAt`
      // returns null for a non-existent task and the conflict-detection
      // branch becomes a no-op, which is the right behavior for these
      // tests (they're not testing conflict resolution).
      final db = PlanyrDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      return ProviderScope(
        overrides: [
          planyrDatabaseProvider.overrideWithValue(db),
          taskNoteRepositoryProvider
              .overrideWithValue(_FakeTaskNoteRepository()),
          // SubtaskSection (embedded in the sheet) watches this
          // provider. With the real provider backed by Drift, the
          // stream's close-timer fires during widget dispose and the
          // test framework flags it as a leak. Override with a
          // controllable Stream.value so dispose is clean.
          subtasksByTaskProvider(task.id)
              .overrideWith((_) => Stream.value(const <Subtask>[])),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: TaskDetailSheet(
              task: task,
              onSave: onSave ?? (_) async {},
              onDelete: onDelete ?? () {},
              onDeleteAll: onDeleteAll,
            ),
          ),
        ),
      );
    }

    testWidgets('renders pre-filled fields', (tester) async {
      await tester.pumpWidget(buildSubject(tester));
      await tester.pumpAndSettle();

      expect(find.text('Buy groceries'), findsOneWidget);
      expect(find.text('Milk, eggs, bread'), findsOneWidget);
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('2026-03-20'), findsOneWidget);
    });

    testWidgets('cancel does not call onSave', (tester) async {
      Task? saved;
      await tester.pumpWidget(
        buildSubject(tester, onSave: (t) async => saved = t),
      );
      await tester.pumpAndSettle();

      final titleField = find.widgetWithText(TextField, 'Buy groceries');
      await tester.enterText(titleField, 'Buy snacks');
      await tester.pumpAndSettle();

      // Cancel should discard changes.
      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(saved, isNull);
    });

    testWidgets('delete button shows confirmation dialog', (tester) async {
      await tester.pumpWidget(buildSubject(tester));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete Task'), findsOneWidget);
      expect(
        find.text(
          'Are you sure you want to delete this task? '
          'This cannot be undone.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('confirming delete calls onDelete', (tester) async {
      bool deleted = false;
      await tester.pumpWidget(
        buildSubject(tester, onDelete: () => deleted = true),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(deleted, isTrue);
    });

    testWidgets('cancelling delete does not call onDelete', (tester) async {
      bool deleted = false;
      await tester.pumpWidget(
        buildSubject(tester, onDelete: () => deleted = true),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      // Tap the dialog's Cancel (TextButton), not the sheet's Cancel
      // (OutlinedButton).
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(deleted, isFalse);
    });

    testWidgets('priority dropdown changes value', (tester) async {
      await tester.pumpWidget(buildSubject(tester));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Medium'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();

      expect(find.text('High'), findsOneWidget);
    });

    testWidgets('renders no deadline text when deadline is null', (
      tester,
    ) async {
      task = makeTask(title: 'No deadline task');
      await tester.pumpWidget(buildSubject(tester));
      await tester.pumpAndSettle();

      expect(find.text('No deadline'), findsOneWidget);
    });

    testWidgets(
      'non-recurring task carried forward via > does not trigger '
      'the series prompt on delete',
      (tester) async {
        // Regression: a one-off task migrated forward via the `>`
        // column has migratedFromTaskId set, but it is NOT part of
        // a recurring series. Tapping Delete should go straight to
        // the standard confirmation, not the "Delete Series"
        // prompt.
        task = makeTask(
          title: 'Test task',
          migratedFromTaskId: 'prev-week-task-id',
          migratedFromBoardId: 'prev-week-board-id',
        );
        await tester.pumpWidget(
          buildSubject(tester, onDeleteAll: () {}),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Delete Series'), findsNothing);
        expect(find.text('Delete Task'), findsOneWidget);
      },
    );
  });
}
