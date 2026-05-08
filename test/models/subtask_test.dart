import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/board/domain/board_type.dart';
import 'package:planyr/features/sync/data/change_tracker.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';

/// Coverage for #80 Phase A — subtasks data layer.

void main() {
  late PlanyrDatabase db;
  late ProviderContainer container;
  const uuid = Uuid();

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

  Future<void> seedTask(String taskId) async {
    final boardId = uuid.v4();
    final boardRepo = container.read(boardRepositoryProvider);
    await boardRepo.create(Board(
      id: boardId,
      name: 'b',
      type: BoardType.weekly,
      createdAt: DateTime.utc(2026, 5, 8),
      updatedAt: DateTime.utc(2026, 5, 8),
      weekStart: DateTime.utc(2026, 5, 4),
    ));
    final taskRepo = container.read(taskRepositoryProvider);
    await taskRepo.create(Task(
      id: taskId,
      boardId: boardId,
      title: 'Take out trash',
      position: 0,
      createdAt: DateTime.utc(2026, 5, 8),
    ));
  }

  Subtask makeSubtask({
    required String taskId,
    String? id,
    String title = 'item',
    bool done = false,
    int position = 0,
  }) {
    final now = DateTime.utc(2026, 5, 8);
    return Subtask(
      id: id ?? uuid.v4(),
      taskId: taskId,
      title: title,
      done: done,
      position: position,
      createdAt: now,
      updatedAt: now,
    );
  }

  group('SubtaskRepository', () {
    test('CRUD + watch', () async {
      final taskId = uuid.v4();
      await seedTask(taskId);

      final repo = container.read(subtaskRepositoryProvider);

      final s1 = await repo.create(makeSubtask(
        taskId: taskId,
        title: 'Empty kitchen',
        position: 0,
      ));
      final s2 = await repo.create(makeSubtask(
        taskId: taskId,
        title: 'Empty bathroom',
        position: 1,
      ));

      // Stable ordering by position (ascending).
      final list = await repo.getByTask(taskId);
      expect(list.map((s) => s.title),
          ['Empty kitchen', 'Empty bathroom']);

      // Toggle done + rename.
      await repo.update(s1.copyWith(
        done: true,
        title: 'Empty kitchen ✓',
        updatedAt: DateTime.utc(2026, 5, 8, 12),
      ));
      final after = await repo.getByTask(taskId);
      expect(after.first.done, isTrue);
      expect(after.first.title, 'Empty kitchen ✓');

      // Delete records a tombstone for sync push.
      await repo.delete(s2.id);
      final remaining = await repo.getByTask(taskId);
      expect(remaining, hasLength(1));
    });

    test('reorder() shifts positions atomically', () async {
      final taskId = uuid.v4();
      await seedTask(taskId);
      final repo = container.read(subtaskRepositoryProvider);

      final ids = <String>[];
      for (var i = 0; i < 4; i++) {
        final s = await repo.create(makeSubtask(
          taskId: taskId,
          title: 'item-$i',
          position: i,
        ));
        ids.add(s.id);
      }

      // Reverse the order.
      await repo.reorder(taskId, ids.reversed.toList());

      final result = await repo.getByTask(taskId);
      expect(result.map((s) => s.title),
          ['item-3', 'item-2', 'item-1', 'item-0']);
    });

    test('deleteByTask cascades + tombstones every subtask', () async {
      final taskId = uuid.v4();
      await seedTask(taskId);
      final repo = container.read(subtaskRepositoryProvider);

      for (var i = 0; i < 3; i++) {
        await repo.create(makeSubtask(
          taskId: taskId,
          title: 'item-$i',
          position: i,
        ));
      }

      await repo.deleteByTask(taskId);
      expect(await repo.getByTask(taskId), isEmpty);

      // Confirm tombstones exist for each so sync push will tell
      // the cloud about the cascade.
      final tombstones = await container
          .read(tombstoneRepositoryProvider)
          .changesSince(null);
      expect(
        tombstones.where((t) => t.targetTable == 'subtasks').length,
        3,
      );
    });
  });

  group('ChangeTracker — subtasks (#80)', () {
    test('emits new subtasks as push changes after a fresh edit',
        () async {
      final taskId = uuid.v4();
      await seedTask(taskId);
      final repo = container.read(subtaskRepositoryProvider);

      // Cursor: T0. Anything written after this should push.
      final t0 = DateTime.utc(2026, 5, 1);
      await repo.create(makeSubtask(
        taskId: taskId,
        title: 'item-1',
        position: 0,
      ).copyWith(
        createdAt: DateTime.utc(2026, 5, 8),
        updatedAt: DateTime.utc(2026, 5, 8),
      ));

      final tracker = ChangeTracker(db);
      final changes = await tracker.getChangesSince(t0);
      final stPushes = changes
          .where((c) => c.table == 'subtasks' && !c.deleted)
          .toList();
      expect(stPushes, hasLength(1));
      expect(stPushes.single.data['title'], 'item-1');
    });

    test('emits a tombstone for a deleted subtask so the cloud '
        'learns about the delete', () async {
      final taskId = uuid.v4();
      await seedTask(taskId);
      final repo = container.read(subtaskRepositoryProvider);
      final s = await repo.create(makeSubtask(
        taskId: taskId,
        title: 'doomed',
        position: 0,
      ));

      // Cursor in the recent past (relative to the test machine's
      // wall clock). Subtask deletes happen at "now" — using a fixed
      // 2026 date as cursor would put the tombstone in the past
      // depending on test runner clock, masking the bug.
      final t0 = DateTime.now()
          .toUtc()
          .subtract(const Duration(seconds: 5));

      // Delete after T0; tombstone should be emitted.
      await repo.delete(s.id);

      final tracker = ChangeTracker(
        db,
        container.read(tombstoneRepositoryProvider),
      );
      final changes = await tracker.getChangesSince(t0);
      final delPushes = changes
          .where((c) => c.table == 'subtasks' && c.deleted)
          .toList();
      expect(delPushes, hasLength(1));
      expect(delPushes.single.id, s.id);
    });
  });
}
