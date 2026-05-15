import 'package:drift/drift.dart';
import 'package:planyr/features/sync/data/tombstone_repository.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/shared/database.dart';

/// CRUD for subtasks (#80). Same shape as TaskNoteRepository — a
/// child table parented to a task, with tombstones recorded on
/// delete so the change tracker can push the deletion to cloud.
class SubtaskRepository {
  final PlanyrDatabase _db;
  final TombstoneRepository? _tombstones;

  SubtaskRepository(this._db, [this._tombstones]);

  Subtask _rowToSubtask(SubtaskRow row) {
    return Subtask(
      id: row.id,
      taskId: row.taskId,
      title: row.title,
      done: row.done,
      position: row.position,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  Future<Subtask> create(Subtask subtask) async {
    await _db
        .into(_db.subtasks)
        .insert(
          SubtasksCompanion.insert(
            id: subtask.id,
            taskId: subtask.taskId,
            title: subtask.title,
            done: Value(subtask.done),
            position: subtask.position,
            createdAt: subtask.createdAt,
            updatedAt: subtask.updatedAt,
          ),
        );
    return subtask;
  }

  Future<Subtask> update(Subtask subtask) async {
    await (_db.update(
      _db.subtasks,
    )..where((s) => s.id.equals(subtask.id))).write(
      SubtasksCompanion(
        title: Value(subtask.title),
        done: Value(subtask.done),
        position: Value(subtask.position),
        updatedAt: Value(subtask.updatedAt),
      ),
    );
    return subtask;
  }

  Future<void> delete(String id) async {
    await (_db.delete(_db.subtasks)..where((s) => s.id.equals(id))).go();
    await _tombstones?.record('subtasks', id);
  }

  /// Hard-delete every subtask for a parent task and tombstone each
  /// one so other devices learn about the cascade. Called from
  /// TaskRepository.delete via the same pattern TaskNoteRepository
  /// uses.
  Future<void> deleteByTask(String taskId) async {
    final tombs = _tombstones;
    if (tombs != null) {
      for (final s in await getByTask(taskId)) {
        await tombs.record('subtasks', s.id);
      }
    }
    await (_db.delete(
      _db.subtasks,
    )..where((s) => s.taskId.equals(taskId))).go();
  }

  Future<List<Subtask>> getByTask(String taskId) async {
    final query = _db.select(_db.subtasks)
      ..where((s) => s.taskId.equals(taskId))
      ..orderBy([(s) => OrderingTerm.asc(s.position)]);
    return (await query.get()).map(_rowToSubtask).toList();
  }

  Stream<List<Subtask>> watchByTask(String taskId) {
    final query = _db.select(_db.subtasks)
      ..where((s) => s.taskId.equals(taskId))
      ..orderBy([(s) => OrderingTerm.asc(s.position)]);
    return query.watch().map((rows) => rows.map(_rowToSubtask).toList());
  }

  /// Reorder all subtasks of a task to match [orderedIds]. Bumps
  /// updated_at on each row so the change tracker picks up the
  /// position changes.
  Future<void> reorder(String taskId, List<String> orderedIds) async {
    final now = DateTime.now().toUtc();
    await _db.transaction(() async {
      for (var i = 0; i < orderedIds.length; i++) {
        await (_db.update(_db.subtasks)..where(
              (s) => s.id.equals(orderedIds[i]) & s.taskId.equals(taskId),
            ))
            .write(
              SubtasksCompanion(position: Value(i), updatedAt: Value(now)),
            );
      }
    });
  }
}
