import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/marker/providers/marker_providers.dart';
import 'package:planyr/features/task/domain/subtask.dart';
import 'package:planyr/features/task/providers/subtask_providers.dart';
import 'package:planyr/shared/providers.dart';

/// Subtasks section in the task detail sheet (#80).
///
/// Self-contained — reads/writes via the SubtaskRepository directly.
/// The hosting sheet (TaskDetailSheet, EventScreen) just embeds this
/// widget with the parent task's id and locked state.
///
/// When [isLocked] is true (parent task is wontDo or cancelled), the
/// list renders read-only: checkboxes are disabled, the rename
/// fields are non-editable, drag-to-reorder is disabled, delete is
/// hidden, and "Add subtask" is hidden.
class SubtaskSection extends ConsumerStatefulWidget {
  final String taskId;

  /// Board id of the parent task. Needed for the #91 "Mark task as
  /// done" shortcut: MarkerActions.markTaskDone resolves today's
  /// column from the board's weekStart.
  final String boardId;

  final bool isLocked;

  /// True when the parent task is an event. Affects only the
  /// "Mark task as done" button's label ("Mark event as done").
  final bool isEvent;

  /// Series id when the parent task is part of a recurring series.
  /// When non-null, mutations (add/rename/delete) prompt
  /// "Just this week / Add to series / Cancel" so the user can
  /// choose whether the change applies only to this week's instance
  /// or to the series template (#80 Phase C).
  final String? seriesId;

  /// Called whenever a subtask's `done` flips. Hosting sheet uses
  /// this to drive the auto-progress hook (#80 Phase C — flip the
  /// parent's marker on today's column to `/`).
  final ValueChanged<Subtask>? onToggled;

  const SubtaskSection({
    super.key,
    required this.taskId,
    required this.boardId,
    this.isLocked = false,
    this.isEvent = false,
    this.seriesId,
    this.onToggled,
  });

  @override
  ConsumerState<SubtaskSection> createState() => _SubtaskSectionState();
}

class _SubtaskSectionState extends ConsumerState<SubtaskSection> {
  static const _uuid = Uuid();
  final _addCtrl = TextEditingController();
  final _addFocus = FocusNode();

  @override
  void dispose() {
    _addCtrl.dispose();
    _addFocus.dispose();
    super.dispose();
  }

  /// If the parent is part of a series, prompt the user. Returns
  /// true when the action should also apply to the series template
  /// (i.e. user chose "Add to series"); false for current-only.
  /// Returns null when the user cancelled.
  Future<bool?> _seriesScope(String verb) async {
    if (widget.seriesId == null) return false;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$verb subtask'),
        content: const Text(
          'This task is part of a recurring series. Apply this '
          'change to just this week, or to every future instance '
          'of the series?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Just this week'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Add to series'),
          ),
        ],
      ),
    );
  }

  /// Loads the series template, applies [transform], persists.
  Future<void> _updateTemplate(
    List<Map<String, dynamic>> Function(List<Map<String, dynamic>>)
        transform,
  ) async {
    final seriesId = widget.seriesId;
    if (seriesId == null) return;
    final seriesRepo = ref.read(seriesRepositoryProvider);
    final series = await seriesRepo.getById(seriesId);
    if (series == null) return;
    final List<dynamic> raw = series.subtasksTemplate.isEmpty
        ? const []
        : (jsonDecode(series.subtasksTemplate) as List<dynamic>);
    final list = raw
        .whereType<Map<String, dynamic>>()
        .toList(growable: true);
    final next = transform(list);
    await seriesRepo.update(series.copyWith(
      subtasksTemplate: jsonEncode(next),
    ));
  }

  Future<void> _add(int currentLength) async {
    final title = _addCtrl.text.trim();
    if (title.isEmpty) return;
    final scope = await _seriesScope('Add');
    if (scope == null) return; // cancelled
    final now = DateTime.now().toUtc();
    await ref.read(subtaskRepositoryProvider).create(Subtask(
          id: _uuid.v4(),
          taskId: widget.taskId,
          title: title,
          position: currentLength,
          createdAt: now,
          updatedAt: now,
        ));
    if (scope) {
      await _updateTemplate((list) {
        return [
          ...list,
          {'title': title, 'position': currentLength},
        ];
      });
    }
    _addCtrl.clear();
    _addFocus.requestFocus();
  }

  Future<void> _toggle(Subtask s) async {
    // Toggle is a per-instance operation by design — checked-state
    // is informational about THIS week's progress, never propagated
    // to the series template. No prompt.
    final updated = s.copyWith(
      done: !s.done,
      updatedAt: DateTime.now().toUtc(),
    );
    await ref.read(subtaskRepositoryProvider).update(updated);
    widget.onToggled?.call(updated);
  }

  Future<void> _rename(Subtask s, String newTitle) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty || trimmed == s.title) return;
    final scope = await _seriesScope('Rename');
    if (scope == null) return;
    await ref.read(subtaskRepositoryProvider).update(
          s.copyWith(
            title: trimmed,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
    if (scope) {
      await _updateTemplate((list) {
        return [
          for (final entry in list)
            if (entry['title'] == s.title)
              {...entry, 'title': trimmed}
            else
              entry,
        ];
      });
    }
  }

  Future<void> _delete(Subtask s) async {
    final scope = await _seriesScope('Delete');
    if (scope == null) return;
    await ref.read(subtaskRepositoryProvider).delete(s.id);
    if (scope) {
      await _updateTemplate((list) {
        return [
          for (final entry in list)
            if (entry['title'] != s.title) entry,
        ];
      });
    }
  }

  Future<void> _reorder(
    List<Subtask> current,
    int oldIndex,
    int newIndex,
  ) async {
    if (newIndex > oldIndex) newIndex--;
    final reordered = List<Subtask>.from(current);
    final item = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, item);
    final ids = reordered.map((s) => s.id).toList();
    await ref
        .read(subtaskRepositoryProvider)
        .reorder(widget.taskId, ids);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtasksAsync =
        ref.watch(subtasksByTaskProvider(widget.taskId));

    return subtasksAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (e, _) => Text('Subtasks: $e'),
      data: (items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4, left: 4),
            child: Text(
              'Subtasks',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ),
          if (items.isNotEmpty)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: items.length,
              onReorder: widget.isLocked
                  ? (_, _) {}
                  : (o, n) => _reorder(items, o, n),
              itemBuilder: (context, i) {
                final s = items[i];
                return _SubtaskRow(
                  key: ValueKey(s.id),
                  subtask: s,
                  index: i,
                  isLocked: widget.isLocked,
                  onToggle: () => _toggle(s),
                  onRename: (t) => _rename(s, t),
                  onDelete: () => _delete(s),
                );
              },
            ),
          if (!widget.isLocked)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 4, right: 4),
              child: Row(
                children: [
                  const Icon(Icons.add, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _addCtrl,
                      focusNode: _addFocus,
                      decoration: const InputDecoration(
                        hintText: 'Add subtask',
                        isDense: true,
                        border: InputBorder.none,
                      ),
                      onSubmitted: (_) => _add(items.length),
                    ),
                  ),
                ],
              ),
            ),
          // #91: when every subtask is done, surface a one-tap
          // shortcut to mark the parent task as complete. Hidden
          // when there are zero subtasks, when any subtask is
          // unchecked, or when the parent is locked (wontDo /
          // cancelled).
          if (!widget.isLocked &&
              items.isNotEmpty &&
              items.every((s) => s.done))
            Padding(
              padding: const EdgeInsets.only(top: 8, left: 4, right: 4),
              child: OutlinedButton.icon(
                onPressed: () async {
                  await ref
                      .read(markerActionsProvider)
                      .markTaskDone(
                        boardId: widget.boardId,
                        taskId: widget.taskId,
                      );
                },
                icon: const Icon(Icons.check, size: 18),
                label: Text(
                  widget.isEvent
                      ? 'Mark event as done'
                      : 'Mark task as done',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SubtaskRow extends StatefulWidget {
  final Subtask subtask;
  final int index;
  final bool isLocked;
  final VoidCallback onToggle;
  final ValueChanged<String> onRename;
  final VoidCallback onDelete;

  const _SubtaskRow({
    super.key,
    required this.subtask,
    required this.index,
    required this.isLocked,
    required this.onToggle,
    required this.onRename,
    required this.onDelete,
  });

  @override
  State<_SubtaskRow> createState() => _SubtaskRowState();
}

class _SubtaskRowState extends State<_SubtaskRow> {
  late final TextEditingController _ctrl;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.subtask.title);
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _SubtaskRow old) {
    super.didUpdateWidget(old);
    // Keep the editable text in sync when the underlying row changes
    // from outside (sync pull, etc.) and the user isn't currently
    // editing this row.
    if (!_focus.hasFocus && widget.subtask.title != _ctrl.text) {
      _ctrl.text = widget.subtask.title;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (_focus.hasFocus) return;
    // Lost focus → commit the rename if the title actually changed.
    if (_ctrl.text.trim() != widget.subtask.title) {
      widget.onRename(_ctrl.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Checkbox(
            value: widget.subtask.done,
            onChanged: widget.isLocked
                ? null
                : (_) => widget.onToggle(),
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: TextField(
              controller: _ctrl,
              focusNode: _focus,
              enabled: !widget.isLocked,
              style: theme.textTheme.bodyMedium?.copyWith(
                decoration: widget.subtask.done
                    ? TextDecoration.lineThrough
                    : null,
                color: widget.subtask.done
                    ? theme.colorScheme.onSurface.withValues(alpha: 0.5)
                    : null,
              ),
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
              ),
              onSubmitted: widget.onRename,
            ),
          ),
          if (!widget.isLocked) ...[
            IconButton(
              icon: const Icon(Icons.close, size: 16),
              tooltip: 'Delete subtask',
              padding: EdgeInsets.zero,
              constraints:
                  const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: widget.onDelete,
            ),
            ReorderableDragStartListener(
              index: widget.index,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Icon(Icons.drag_indicator, size: 16),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
