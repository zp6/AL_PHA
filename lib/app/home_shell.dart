import 'package:flutter/material.dart';
import 'package:planyr/features/board/presentation/weekly_view_screen.dart';
import 'package:planyr/features/board/presentation/monthly_view_screen.dart';
import 'package:planyr/features/board/presentation/yearly_view_screen.dart';

/// Root shell with bottom navigation for weekly, monthly,
/// and yearly views.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _currentIndex = 0;
  DateTime? _targetWeekStart;
  int _weekNavKey = 0;

  /// Called by monthly/yearly views to jump to a specific week.
  void _navigateToWeek(DateTime weekStart) {
    setState(() {
      _targetWeekStart = weekStart;
      _weekNavKey++;
      _currentIndex = 0;
    });
  }

  Widget _buildBody() {
    switch (_currentIndex) {
      case 0:
        return WeeklyViewScreen(
          key: ValueKey('week_$_weekNavKey'),
          initialWeekStart: _targetWeekStart,
        );
      case 1:
        return MonthlyViewScreen(onDayTap: _navigateToWeek);
      case 2:
        return YearlyViewScreen(onDayTap: _navigateToWeek);
      default:
        return const WeeklyViewScreen();
    }
  }

  void _selectTab(int i) {
    setState(() {
      if (i == 0 && _currentIndex != 0) {
        // Reset to current week when returning via tab bar.
        _targetWeekStart = null;
        _weekNavKey++;
      }
      _currentIndex = i;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(child: _buildBody()),
        // Custom compact bottom bar. M3 NavigationBar enforces a
        // minimum height around 80 logical pixels which felt heavy
        // on phones; this gives the task list back ~30px of room.
        _CompactNavBar(
          currentIndex: _currentIndex,
          onSelect: _selectTab,
          items: const [
            (
              icon: Icons.edit_calendar_outlined,
              selectedIcon: Icons.edit_calendar,
              label: 'Planner',
            ),
            (
              icon: Icons.calendar_month_outlined,
              selectedIcon: Icons.calendar_month,
              label: 'Month Overview',
            ),
            (
              icon: Icons.calendar_today_outlined,
              selectedIcon: Icons.calendar_today,
              label: 'Year Overview',
            ),
          ],
        ),
      ],
    );
  }
}

typedef _NavItemSpec = ({IconData icon, IconData selectedIcon, String label});

class _CompactNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onSelect;
  final List<_NavItemSpec> items;

  const _CompactNavBar({
    required this.currentIndex,
    required this.onSelect,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: _CompactNavTab(
                    spec: items[i],
                    selected: i == currentIndex,
                    onTap: () => onSelect(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactNavTab extends StatelessWidget {
  final _NavItemSpec spec;
  final bool selected;
  final VoidCallback onTap;

  const _CompactNavTab({
    required this.spec,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return InkWell(
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            selected ? spec.selectedIcon : spec.icon,
            size: 20,
            color: color,
          ),
          const SizedBox(height: 2),
          Text(
            spec.label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
