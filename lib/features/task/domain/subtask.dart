import 'package:freezed_annotation/freezed_annotation.dart';

part 'subtask.freezed.dart';
part 'subtask.g.dart';

/// A checklist item belonging to a task (#80). Dumb on purpose:
/// title + done + position. No own day-markers, tags, notes, or
/// recurrence — those live on the parent task.
@freezed
abstract class Subtask with _$Subtask {
  const factory Subtask({
    required String id,
    required String taskId,
    required String title,
    @Default(false) bool done,
    required int position,
    required DateTime createdAt,
    required DateTime updatedAt,
  }) = _Subtask;

  factory Subtask.fromJson(Map<String, dynamic> json) =>
      _$SubtaskFromJson(json);
}
