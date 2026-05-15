import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:planyr/app/theme.dart';
import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/marker/providers/marker_providers.dart';
import 'package:planyr/features/series/providers/series_providers.dart';
import 'package:planyr/features/task/domain/recurrence.dart';
import 'package:planyr/shared/providers.dart';

/// A single cell in the board grid matrix.
///
/// Tap an empty cell → sets a dot immediately.
/// Tap a cell with a symbol → shows a radial menu to pick
/// any symbol or clear.
class MarkerCell extends ConsumerWidget {
  final String boardId;
  final String taskId;
  final String columnId;
  final ColumnType columnType;
  final bool isEvent;
  final bool isPastDay;
  final bool isLocked;

  /// Whether the event has a recurring schedule (FREQ= in RRULE).
  final bool isRecurring;

  /// The series ID for recurring tasks (used for ending series).
  final String? seriesId;

  /// Called when an event cell is tapped on a day column, so the
  /// parent can open the task detail sheet instead of toggling markers.
  final VoidCallback? onEventTap;

  /// Cell dimensions in logical pixels.
  static const double cellSize = 48;

  const MarkerCell({
    super.key,
    required this.boardId,
    required this.taskId,
    required this.columnId,
    this.columnType = ColumnType.date,
    this.isEvent = false,
    this.isPastDay = false,
    this.isLocked = false,
    this.isRecurring = false,
    this.seriesId,
    this.onEventTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final marker = ref.watch(
      markerFromBoardProvider(boardId, taskId, columnId),
    );

    final symbol = marker?.symbol;
    final brightness = Theme.of(context).brightness;
    final isMigration = columnType != ColumnType.date;
    final color = symbol != null
        ? (isMigration
              ? (brightness == Brightness.dark
                    ? const Color(0xFFA09A94)
                    : const Color(0xFF6B6560))
              : PlanyrTheme.markerColor(symbol, brightness))
        : null;

    // Derived completion glyph (#58). When the migration column
    // has no explicit marker AND every day-cell marker for this
    // task is resolved (`x` or `<`), render a checkmark — the
    // user reads this column as a "done this week" quick-reference
    // summary, and an empty cell next to a row of x's reads as
    // "still pending." Explicit user-placed markers (e.g. a `>`
    // they set themselves) win over this derivation. Recurring's
    // autorenew icon and one-time events' calendar icon are
    // overridden by the checkmark when the row is fully resolved.
    final showDerivedCheckmark =
        isMigration && symbol == null && _allScheduledDaysResolved(ref);

    Widget child;
    if (showDerivedCheckmark) {
      // Migration column reads as a quieter "summary" zone — match
      // the muted gray that the other migration-column glyphs use
      // (`>`, autorenew, calendar) instead of the day-cell ink
      // green. Visual hierarchy stays consistent: bright color =
      // action area (day cells), muted = summary area (> column).
      child = CustomPaint(
        size: const Size(16, 16),
        painter: _InkCheckPainter(
          color: brightness == Brightness.dark
              ? const Color(0xFFA09A94)
              : const Color(0xFF6B6560),
        ),
      );
    } else if (isMigration && isEvent) {
      final iconColor =
          color ??
          (brightness == Brightness.dark
              ? const Color(0xFFA09A94)
              : const Color(0xFF6B6560));
      child = Icon(
        isRecurring ? Icons.event_repeat : Icons.event,
        size: 18,
        color: iconColor,
      );
    } else if (isMigration && !isEvent && isRecurring) {
      final iconColor =
          color ??
          (brightness == Brightness.dark
              ? const Color(0xFFA09A94)
              : const Color(0xFF6B6560));
      child = Icon(Icons.autorenew, size: 18, color: iconColor);
    } else {
      child = buildMarkerWidget(symbol, color);
    }

    return SizedBox(
      width: cellSize,
      height: cellSize,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () => _onTap(context, ref, marker),
          child: Center(child: child),
        ),
      ),
    );
  }

  /// True iff the task has at least one day-cell marker AND every
  /// day-cell marker for this task on this board is in a "resolved"
  /// state (`x` = done, `<` = done early). Empty rows return false
  /// (an unstarted task isn't "complete"); a single pending dot or
  /// a `>` (missed-day) marker anywhere in the row blocks the
  /// derived completion glyph.
  ///
  /// Computed off the same `markersByBoardProvider` snapshot the
  /// row is already watching — the watch dependency is implicit
  /// through `ref.watch`.
  bool _allScheduledDaysResolved(WidgetRef ref) {
    final markersAsync = ref.watch(markersByBoardProvider(boardId));
    final markers = markersAsync.valueOrNull;
    if (markers == null) return false;

    var hasResolved = false;
    for (final entry in markers.entries) {
      // Map keys are `${taskId}_${columnId}`. Filter to this task.
      if (!entry.key.startsWith('${taskId}_')) continue;
      final m = entry.value;
      // Skip the migration-column entry itself — derivation is for
      // when that cell is empty, but a stale entry could exist in
      // the map from a previous render.
      if (m.columnId == columnId) continue;
      switch (m.symbol) {
        case MarkerSymbol.x:
        case MarkerSymbol.doneEarly:
          hasResolved = true;
        case MarkerSymbol.dot:
        case MarkerSymbol.slash:
        case MarkerSymbol.event:
        case MarkerSymbol.migratedForward:
          // Any unresolved marker → no derivation. Bail.
          return false;
      }
    }
    return hasResolved;
  }

  /// Renders the marker symbol. Dot, checkmark, and event are
  /// painted for a hand-drawn feel; text symbols use Patrick Hand.
  static Widget buildMarkerWidget(MarkerSymbol? symbol, Color? color) {
    if (symbol == null) return const SizedBox.shrink();

    // Dot → small filled circle.
    if (symbol == MarkerSymbol.dot) {
      return CustomPaint(
        size: const Size(10, 10),
        painter: _InkDotPainter(color: color ?? Colors.grey),
      );
    }

    // Done → hand-drawn checkmark.
    if (symbol == MarkerSymbol.x) {
      return CustomPaint(
        size: const Size(16, 16),
        painter: _InkCheckPainter(color: color ?? Colors.grey),
      );
    }

    // Event → small open circle.
    if (symbol == MarkerSymbol.event) {
      return CustomPaint(
        size: const Size(14, 14),
        painter: _InkCirclePainter(color: color ?? Colors.grey),
      );
    }

    // Text symbols (/, >, <) — rendered in Patrick Hand.
    return Text(
      symbol.displayChar,
      style: TextStyle(
        fontFamily: 'PatrickHand',
        fontSize: 20,
        fontWeight: FontWeight.bold,
        color: color,
        decoration: TextDecoration.none,
      ),
    );
  }

  void _onTap(BuildContext context, WidgetRef ref, Marker? marker) {
    if (isLocked) return;
    final isMigration = columnType != ColumnType.date;

    if (isMigration && isRecurring) {
      // Recurring items auto-migrate; no manual toggle.
      return;
    } else if (isMigration) {
      // Migration column: simple toggle > ↔ empty.
      ref
          .read(markerActionsProvider)
          .cycleMarker(boardId: boardId, taskId: taskId, columnId: columnId);
    } else if (isEvent && onEventTap != null) {
      // Event on a day column — always open the edit sheet.
      // (Events represent appointments, not check-offs.)
      onEventTap!();
    } else if (marker == null) {
      // Empty day cell — place an appropriate marker directly. This
      // applies to non-recurring AND recurring tasks (#76 Fix B):
      // tapping an empty cell on a recurring task drops a per-
      // instance dot for THIS week only, no series prompt. The
      // editor (reachable by tapping the task title) is where
      // series-level edits happen. Past days get > on non-recurring
      // tasks; recurring tasks always get a dot regardless of past/
      // future since the rrule is the source of truth for when the
      // task is "scheduled" — a per-instance dot on a past day means
      // "I'm marking this week's instance as scheduled retroactively."
      final MarkerSymbol sym;
      if (isPastDay && !isRecurring) {
        sym = MarkerSymbol.migratedForward;
      } else {
        sym = MarkerSymbol.dot;
      }
      ref
          .read(markerActionsProvider)
          .setMarker(
            boardId: boardId,
            taskId: taskId,
            columnId: columnId,
            symbol: sym,
          );
    } else {
      // Has a symbol — show radial menu.
      _showRadialMenu(context, ref, marker);
    }
  }

  /// Prompts the user before marking a recurring task as done,
  /// since this ends the series.
  void _promptRecurringDone(BuildContext context, WidgetRef ref) {
    showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Complete Recurring Task'),
        content: const Text(
          'Marking this done will end the recurring series. '
          'Did you mean to mark it as in progress instead?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('slash'),
            child: const Text('In Progress'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('done'),
            child: const Text('End Series'),
          ),
        ],
      ),
    ).then((choice) {
      if (choice == 'slash') {
        ref
            .read(markerActionsProvider)
            .setMarker(
              boardId: boardId,
              taskId: taskId,
              columnId: columnId,
              symbol: MarkerSymbol.slash,
            );
      } else if (choice == 'done') {
        // Set done marker and remove FREQ from recurrence rule.
        ref
            .read(markerActionsProvider)
            .setMarker(
              boardId: boardId,
              taskId: taskId,
              columnId: columnId,
              symbol: MarkerSymbol.x,
            );
        // Remove recurrence so it stops propagating.
        _endRecurringSeries(ref);
      }
    });
  }

  /// Prompts the user before clearing a recurring task's marker —
  /// per-instance "skip this week" vs. series-level edit (#76).
  void _promptRecurringClear(BuildContext context, WidgetRef ref) {
    showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Recurring Task'),
        content: const Text(
          'Skip this task for this week only, or open the editor '
          'to change the series schedule for every week?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('series'),
            child: const Text('Edit series'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('skip'),
            child: const Text('Skip this week'),
          ),
        ],
      ),
    ).then((choice) {
      if (choice == 'skip') {
        // Per-instance clear: just remove the marker. The rrule is
        // unchanged, so other weeks are unaffected. Naturally
        // durable until something re-runs _syncRecurrenceMarkers
        // (only the editor's save flow does).
        ref
            .read(markerActionsProvider)
            .setMarker(
              boardId: boardId,
              taskId: taskId,
              columnId: columnId,
              symbol: null,
            );
      } else if (choice == 'series') {
        // Hand off to the editor — same path as tapping the task
        // title. The rrule is the source of truth for series-level
        // changes, and the editor's save flow will reconcile the
        // current week's markers from it.
        onEventTap?.call();
      }
      // 'cancel' / dismiss: marker unchanged.
    });
  }

  /// Ends the recurring series via SeriesActions so no new
  /// virtual instances are generated.
  void _endRecurringSeries(WidgetRef ref) async {
    if (seriesId != null) {
      await ref.read(seriesActionsProvider).endSeries(seriesId!);
    }
    // Also strip FREQ from the current task so it no longer
    // displays as recurring.
    final taskRepo = ref.read(taskRepositoryProvider);
    final task = await taskRepo.getById(taskId);
    if (task != null) {
      final (_, days) = parseRRule(task.recurrenceRule);
      await taskRepo.update(
        task.copyWith(recurrenceRule: buildByDayOnly(days)),
      );
    }
  }

  void _showRadialMenu(
    BuildContext context,
    WidgetRef ref,
    Marker currentMarker,
  ) {
    final isMigration = columnType != ColumnType.date;
    final renderBox = context.findRenderObject() as RenderBox;
    final cellCenter = renderBox.localToGlobal(
      const Offset(cellSize / 2, cellSize / 2),
    );

    Navigator.of(context).push(
      _RadialMenuRoute(
        center: cellCenter,
        currentSymbol: currentMarker.symbol,
        isMigrationColumn: isMigration,
        isPastDay: isPastDay,
        onSelected: (symbol) {
          // Intercept ✓ on recurring tasks.
          if (symbol == MarkerSymbol.x && isRecurring && !isEvent) {
            _promptRecurringDone(context, ref);
            return;
          }
          // Intercept clear (∅) on recurring tasks (#76 Fix A) —
          // the user might want to skip just this week's instance,
          // or open the editor to change the series. Without this
          // prompt, clearing a recurring dot was indistinguishable
          // from a series-level edit, and the user lost the
          // decision opportunity.
          if (symbol == null && isRecurring && !isEvent) {
            _promptRecurringClear(context, ref);
            return;
          }
          ref
              .read(markerActionsProvider)
              .setMarker(
                boardId: boardId,
                taskId: taskId,
                columnId: columnId,
                symbol: symbol,
              );
        },
      ),
    );
  }
}

// ================================================================
// Radial menu overlay
// ================================================================

class _RadialMenuRoute extends PopupRoute<void> {
  final Offset center;
  final MarkerSymbol currentSymbol;
  final bool isMigrationColumn;
  final bool isPastDay;
  final ValueChanged<MarkerSymbol?> onSelected;

  _RadialMenuRoute({
    required this.center,
    required this.currentSymbol,
    required this.isMigrationColumn,
    this.isPastDay = false,
    required this.onSelected,
  });

  @override
  Color? get barrierColor => Colors.black26;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 200);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _RadialMenuOverlay(
      center: center,
      animation: animation,
      currentSymbol: currentSymbol,
      isMigrationColumn: isMigrationColumn,
      isPastDay: isPastDay,
      onSelected: (symbol) {
        Navigator.of(context).pop();
        // Call after pop so dialogs can show on top.
        onSelected(symbol);
      },
      onDismiss: () => Navigator.of(context).pop(),
    );
  }
}

class _RadialMenuOverlay extends StatelessWidget {
  final Offset center;
  final Animation<double> animation;
  final MarkerSymbol currentSymbol;
  final bool isMigrationColumn;
  final bool isPastDay;
  final ValueChanged<MarkerSymbol?> onSelected;
  final VoidCallback onDismiss;

  static const double _radius = 64.0;
  static const double _itemSize = 44.0;

  const _RadialMenuOverlay({
    required this.center,
    required this.animation,
    required this.currentSymbol,
    required this.isMigrationColumn,
    this.isPastDay = false,
    required this.onSelected,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final screenSize = MediaQuery.of(context).size;
    final padding = MediaQuery.of(context).padding;

    // Build the list of menu items.
    final items = <_RadialItem>[];

    if (isMigrationColumn) {
      items.add(
        _RadialItem(
          symbol: MarkerSymbol.migratedForward,
          label: '>',
          color: PlanyrTheme.markerColor(
            MarkerSymbol.migratedForward,
            brightness,
          ),
        ),
      );
    } else {
      // Only show the manual cycle symbols (dot, slash, x).
      // Event (○), doneEarly (<), and migratedForward (>) are
      // set automatically and not offered as manual choices.
      // Dot is excluded on past days — scheduling in the past
      // doesn't make sense.
      final manualSymbols = [
        if (!isPastDay) MarkerSymbol.dot,
        MarkerSymbol.slash,
        MarkerSymbol.x,
      ];
      for (final sym in manualSymbols) {
        items.add(
          _RadialItem(
            symbol: sym,
            label: sym.displayChar,
            color: PlanyrTheme.markerColor(sym, brightness),
          ),
        );
      }
    }

    // Add clear option.
    items.add(
      _RadialItem(symbol: null, label: '∅', color: theme.colorScheme.error),
    );

    final itemCount = items.length;

    // Determine how much space is available around the tap point.
    const edge = _radius + _itemSize / 2 + 4;
    final safeLeft = padding.left + edge;
    final safeRight = screenSize.width - padding.right - edge;
    final safeTop = padding.top + edge;
    final safeBottom = screenSize.height - padding.bottom - edge;

    final nearLeft = center.dx < safeLeft;
    final nearRight = center.dx > safeRight;
    final nearTop = center.dy < safeTop;
    final nearBottom = center.dy > safeBottom;
    final nearEdge = nearLeft || nearRight || nearTop || nearBottom;

    // If near an edge, use a semi-circle arc facing inward;
    // otherwise use a full circle.
    double sweep;
    double bisector;
    if (nearEdge) {
      sweep = math.pi; // 180° arc
      // Point the arc away from the nearest edge.
      if (nearTop && !nearLeft && !nearRight) {
        bisector = math.pi / 2; // face down
      } else if (nearBottom && !nearLeft && !nearRight) {
        bisector = -math.pi / 2; // face up
      } else if (nearLeft && !nearTop && !nearBottom) {
        bisector = 0; // face right
      } else if (nearRight && !nearTop && !nearBottom) {
        bisector = math.pi; // face left
      } else if (nearTop && nearLeft) {
        bisector = math.pi / 4; // face down-right
      } else if (nearTop && nearRight) {
        bisector = 3 * math.pi / 4; // face down-left
      } else if (nearBottom && nearLeft) {
        bisector = -math.pi / 4; // face up-right
      } else {
        bisector = -3 * math.pi / 4; // face up-left
      }
    } else {
      sweep = 2 * math.pi; // full circle
      bisector = -math.pi / 2; // start from top
    }

    // Distribute items evenly across the arc.
    // For a full circle, space them equally; for a partial arc,
    // spread them so the first and last items sit at the edges.
    final angles = <double>[];
    if (itemCount == 1) {
      angles.add(bisector);
    } else if (sweep < 2 * math.pi) {
      final step = sweep / (itemCount - 1);
      final arcStart = bisector - sweep / 2;
      for (var i = 0; i < itemCount; i++) {
        angles.add(arcStart + step * i);
      }
    } else {
      final step = sweep / itemCount;
      for (var i = 0; i < itemCount; i++) {
        angles.add(bisector + step * i);
      }
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onDismiss,
      child: Stack(
        children: [
          for (var i = 0; i < itemCount; i++)
            _buildItem(context, items[i], angles[i], brightness, center),
        ],
      ),
    );
  }

  Widget _buildItem(
    BuildContext context,
    _RadialItem item,
    double angle,
    Brightness brightness,
    Offset menuCenter,
  ) {
    final theme = Theme.of(context);
    final isSelected = item.symbol == currentSymbol;

    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final progress = Curves.easeOutBack.transform(animation.value);
        final dx = math.cos(angle) * _radius * progress;
        final dy = math.sin(angle) * _radius * progress;

        return Positioned(
          left: menuCenter.dx + dx - _itemSize / 2,
          top: menuCenter.dy + dy - _itemSize / 2,
          child: Opacity(opacity: animation.value, child: child),
        );
      },
      child: GestureDetector(
        onTap: () => onSelected(item.symbol),
        child: Container(
          width: _itemSize,
          height: _itemSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isSelected
                ? theme.colorScheme.primaryContainer
                : (brightness == Brightness.dark
                      ? PlanyrTheme.paperDarkVariant
                      : PlanyrTheme.paperLightVariant),
            border: Border.all(
              color: isSelected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface.withValues(alpha: 0.2),
              width: isSelected ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.15),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Center(
            child: item.symbol != null
                ? MarkerCell.buildMarkerWidget(item.symbol, item.color)
                : Text(
                    item.label,
                    style: TextStyle(
                      fontFamily: 'PatrickHand',
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: item.color,
                      decoration: TextDecoration.none,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _RadialItem {
  final MarkerSymbol? symbol;
  final String label;
  final Color color;

  const _RadialItem({
    required this.symbol,
    required this.label,
    required this.color,
  });
}

// ================================================================
// Custom painters for hand-drawn marker shapes
// ================================================================

/// Paints a filled dot with slight irregularity for a
/// hand-drawn look.
class _InkDotPainter extends CustomPainter {
  final Color color;

  _InkDotPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final center = Offset(size.width / 2, size.height / 2);
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: size.width * 0.9,
        height: size.height,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(_InkDotPainter old) => old.color != color;
}

/// Paints a hand-drawn checkmark stroke.
class _InkCheckPainter extends CustomPainter {
  final Color color;

  _InkCheckPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      // Start at upper-left, dip to bottom-center, rise to upper-right.
      ..moveTo(size.width * 0.12, size.height * 0.52)
      ..lineTo(size.width * 0.40, size.height * 0.82)
      ..lineTo(size.width * 0.88, size.height * 0.18);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_InkCheckPainter old) => old.color != color;
}

/// Paints an open circle with a hand-drawn stroke.
class _InkCirclePainter extends CustomPainter {
  final Color color;

  _InkCirclePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    final center = Offset(size.width / 2, size.height / 2);
    canvas.drawOval(
      Rect.fromCenter(
        center: center,
        width: size.width * 0.85,
        height: size.height * 0.95,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(_InkCirclePainter old) => old.color != color;
}
