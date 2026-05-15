import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/features/task/domain/task_state.dart';
import 'package:planyr/shared/providers.dart';

part 'task_providers.g.dart';

@riverpod
Stream<List<Task>> taskList(TaskListRef ref, String boardId) {
  final repo = ref.watch(taskRepositoryProvider);
  return repo.watchByBoard(boardId);
}

/// Helper class for task mutations. Access via ref.read.
@riverpod
TaskActions taskActions(TaskActionsRef ref) {
  return TaskActions(ref);
}

class TaskActions {
  final TaskActionsRef _ref;

  TaskActions(this._ref);

  Future<Task> create(Task task) async {
    final repo = _ref.read(taskRepositoryProvider);
    return repo.create(task);
  }

  Future<Task> update(Task task) async {
    final repo = _ref.read(taskRepositoryProvider);
    return repo.update(task);
  }

  Future<void> reorder(String boardId, List<String> taskIds) async {
    final repo = _ref.read(taskRepositoryProvider);
    await repo.reorder(boardId, taskIds);
  }

  Future<Task> reopen(String id) async {
    final repo = _ref.read(taskRepositoryProvider);
    final task = await repo.getById(id);
    if (task == null) throw StateError('Task $id not found');
    final updated = task.copyWith(state: TaskState.open, completedAt: null);
    return repo.update(updated);
  }

  Future<Task> wontDo(String id) async {
    final repo = _ref.read(taskRepositoryProvider);
    final task = await repo.getById(id);
    if (task == null) throw StateError('Task $id not found');
    final updated = task.copyWith(state: TaskState.wontDo);
    return repo.update(updated);
  }

  Future<void> delete(String id) async {
    final noteRepo = _ref.read(taskNoteRepositoryProvider);
    await noteRepo.deleteByTask(id);
    final tagRepo = _ref.read(taskTagRepositoryProvider);
    await tagRepo.deleteByTask(id);
    final repo = _ref.read(taskRepositoryProvider);
    await repo.delete(id);
  }
}
