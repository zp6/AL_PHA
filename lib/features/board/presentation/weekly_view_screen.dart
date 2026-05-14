import 'package:feedback/feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:planyr/features/board/data/data_export.dart';
import 'package:planyr/features/board/presentation/board_grid_body.dart';
import 'package:planyr/features/board/presentation/marker_legend_dialog.dart';
import 'package:planyr/features/board/providers/weekly_board_provider.dart';
import 'package:planyr/features/bug_report/bug_report.dart';
import 'package:planyr/features/marker/providers/marker_providers.dart';
import 'package:planyr/features/preferences/domain/app_preferences.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/preferences/providers/preferences_providers.dart';
import 'package:planyr/features/sync/domain/sync_status.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

/// The primary weekly view: auto-creates boards per week and
/// navigates between weeks via chevron buttons.
class WeeklyViewScreen extends ConsumerStatefulWidget {
  final DateTime? initialWeekStart;

  const WeeklyViewScreen({super.key, this.initialWeekStart});

  @override
  ConsumerState<WeeklyViewScreen> createState() => _WeeklyViewScreenState();
}

class _WeeklyViewScreenState extends ConsumerState<WeeklyViewScreen> {
  late DateTime _currentWeekStart;

  static const _seenLegendKey = 'planyr_seen_legend';

  @override
  void initState() {
    super.initState();
    final firstDay =
        ref.read(preferencesProvider).firstDayOfWeek;
    _currentWeekStart = widget.initialWeekStart ??
        startOfWeek(DateTime.now(), firstDay: firstDay);
    _showLegendOnFirstLaunch();
  }

  /// Recalculates the displayed week when the first-day
  /// preference changes (e.g. from settings screen).
  void _onPrefsChanged(AppPreferences? prev, AppPreferences next) {
    if (prev?.firstDayOfWeek == next.firstDayOfWeek) return;
    final midWeek = _currentWeekStart.add(const Duration(days: 3));
    setState(() {
      _currentWeekStart =
          startOfWeek(midWeek, firstDay: next.firstDayOfWeek);
    });
  }

  Future<void> _showLegendOnFirstLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_seenLegendKey) == true) return;
    await prefs.setBool(_seenLegendKey, true);
    if (!mounted) return;
    showMarkerLegend(context);
  }

  /// Runs auto-fill on the board being left, then navigates.
  Future<void> _changeWeek(DateTime newWeekStart) async {
    final oldWeekStart = _currentWeekStart;

    // Run auto-fill on the board being navigated away from
    // so any new dots on past days get migrated.
    final oldBoardId = ref
        .read(weeklyBoardProvider(oldWeekStart))
        .valueOrNull;
    if (oldBoardId != null) {
      await ref
          .read(markerActionsProvider)
          .autoFillMissedDays(boardId: oldBoardId);
    }

    if (mounted) {
      setState(() => _currentWeekStart = newWeekStart);
    }
  }

  void _goToPreviousWeek() {
    final m = _currentWeekStart;
    // UTC constructor preserves the UTC-midnight invariant initState
    // sets up via startOfWeek. Without it, Prev → Next round-trips
    // back to local DateTime, which compares unequal to UTC even with
    // matching y/m/d — so the "This week" button stays enabled after
    // a round-trip back to the current week (#73).
    _changeWeek(DateTime.utc(m.year, m.month, m.day - 7));
  }

  void _goToNextWeek() {
    final m = _currentWeekStart;
    _changeWeek(DateTime.utc(m.year, m.month, m.day + 7));
  }

  void _goToToday() {
    final firstDay =
        ref.read(preferencesProvider).firstDayOfWeek;
    _changeWeek(startOfWeek(DateTime.now(), firstDay: firstDay));
  }

  Future<void> _exportData() async {
    final db = ref.read(planyrDatabaseProvider);
    final path = await exportDataAsJson(db);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Exported to $path')),
    );
  }

  void _reportBug() {
    // Capture the ref + messenger up-front. The feedback handler
    // runs after the user submits the annotation overlay, by which
    // point a rebuild may have torn down `this.context`.
    final ref = this.ref;
    final messenger = ScaffoldMessenger.of(context);
    BetterFeedback.of(context).show((feedback) async {
      try {
        await sendBugReport(feedback, ref);
      } catch (e) {
        messenger.showSnackBar(
          SnackBar(content: Text('Could not send report: $e')),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(preferencesProvider, _onPrefsChanged);
    final firstDay =
        ref.watch(preferencesProvider).firstDayOfWeek;
    final title = weekBoardName(_currentWeekStart);
    final isCurrentWeek = _currentWeekStart ==
        startOfWeek(DateTime.now(), firstDay: firstDay);

    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(
          onTap: isCurrentWeek ? null : _goToToday,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title),
              if (ref.watch(authProvider).user != null)
                _SyncIndicator(),
            ],
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: 'Previous week',
            onPressed: _goToPreviousWeek,
          ),
          IconButton(
            icon: const Icon(Icons.today),
            tooltip: 'This week',
            onPressed: isCurrentWeek ? null : _goToToday,
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            tooltip: 'Next week',
            onPressed: _goToNextWeek,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'export') _exportData();
              if (value == 'help') showMarkerLegend(context);
              if (value == 'settings') context.pushNamed('preferences');
              if (value == 'report_bug') _reportBug();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'help',
                child: ListTile(
                  leading: Icon(Icons.help_outline),
                  title: Text('How It Works'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'export',
                child: ListTile(
                  leading: Icon(Icons.download),
                  title: Text('Export Data'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              // Separator so 'Report Issue' reads as a different
              // category from the navigation/data items above.
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'report_bug',
                child: ListTile(
                  leading: Icon(Icons.bug_report_outlined),
                  title: Text('Report Issue'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ],
      ),
      body: _WeekPage(key: ValueKey(_currentWeekStart), weekStart: _currentWeekStart),
    );
  }
}

/// A single week page that resolves the board ID and shows
/// the board grid.
class _WeekPage extends ConsumerWidget {
  final DateTime weekStart;

  const _WeekPage({super.key, required this.weekStart});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boardIdAsync = ref.watch(weeklyBoardProvider(weekStart));

    // skipLoadingOnReload keeps the previous BoardGridBody mounted
    // while the provider re-resolves (e.g. after sync invalidates
    // the cache). Without it, post-sync re-eval flashes a spinner.
    return boardIdAsync.when(
      skipLoadingOnReload: true,
      data: (boardId) =>
          BoardGridBody(key: ValueKey(boardId), boardId: boardId),
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, st) => Center(child: Text('Error: $e')),
    );
  }
}

class _SyncIndicator extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(syncProvider);
    final theme = Theme.of(context);

    final icon = switch (sync.status) {
      SyncState.idle => Icons.cloud_off_outlined,
      SyncState.syncing => Icons.cloud_sync_outlined,
      SyncState.synced => Icons.cloud_done_outlined,
      SyncState.error => Icons.cloud_off,
    };

    final green = theme.brightness == Brightness.dark
        ? const Color(0xFF8FC4A0)
        : const Color(0xFF3D7A55);

    final color = switch (sync.status) {
      SyncState.error => theme.colorScheme.error,
      SyncState.syncing => green,
      SyncState.synced => green.withValues(alpha: 0.4),
      SyncState.idle => theme.colorScheme.onSurface.withValues(alpha: 0.2),
    };

    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Icon(icon, size: 14, color: color),
    );
  }
}
