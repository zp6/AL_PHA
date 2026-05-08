import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/shared/providers.dart';

part 'subtask_providers.g.dart';

/// Live subtasks for a given task, ordered by position. Drift's
/// `watch()` rewakes every consumer when the row changes (#80).
@riverpod
Stream<List<Subtask>> subtasksByTask(
  SubtasksByTaskRef ref,
  String taskId,
) {
  final repo = ref.watch(subtaskRepositoryProvider);
  return repo.watchByTask(taskId);
}
