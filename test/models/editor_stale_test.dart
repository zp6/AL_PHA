import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/board/domain/board_type.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';

/// Coverage for #86 — TaskRepository.getUpdatedAt powers the
/// editor-stale conflict detection. If this returns stale values,
/// the warning never fires.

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

  Future<void> seedBoardAndTask(String boardId, String taskId) async {
    await container
        .read(boardRepositoryProvider)
        .create(
          Board(
            id: boardId,
            name: 'b',
            type: BoardType.weekly,
            createdAt: DateTime.utc(2026, 5, 12),
            updatedAt: DateTime.utc(2026, 5, 12),
            weekStart: DateTime.utc(2026, 5, 11),
          ),
        );
    await container
        .read(taskRepositoryProvider)
        .create(
          Task(
            id: taskId,
            boardId: boardId,
            title: 't',
            position: 0,
            createdAt: DateTime.utc(2026, 5, 12),
          ),
        );
  }

  test('getUpdatedAt returns the row\'s current updated_at', () async {
    await seedBoardAndTask('b1', 't1');
    final repo = container.read(taskRepositoryProvider);
    final ts = await repo.getUpdatedAt('t1');
    expect(
      ts,
      isNotNull,
      reason: 'TaskRepository.create stamps updated_at = NOW()',
    );
  });

  test('getUpdatedAt returns null for a non-existent task '
      "(don't false-positive conflict detection on a deleted row)", () async {
    final repo = container.read(taskRepositoryProvider);
    final ts = await repo.getUpdatedAt('does-not-exist');
    expect(ts, isNull);
  });

  test('updated_at moves forward on update — the value the editor '
      'snapshot compares against', () async {
    await seedBoardAndTask('b1', 't1');
    final repo = container.read(taskRepositoryProvider);

    final initial = await repo.getUpdatedAt('t1');
    expect(initial, isNotNull);

    // Sleep a hair so the seconds-precision Drift timestamp moves
    // forward (Drift stores seconds, not millis — same-second
    // updates round to the same value).
    await Future<void>.delayed(const Duration(seconds: 1));

    final fresh = await repo.getById('t1');
    await repo.update(fresh!.copyWith(title: 'edited'));

    final after = await repo.getUpdatedAt('t1');
    expect(after, isNotNull);
    expect(
      after!.isAfter(initial!),
      isTrue,
      reason:
          'update() must bump updated_at so the editor\'s '
          'snapshot can detect concurrent writes (#86)',
    );
  });
}
