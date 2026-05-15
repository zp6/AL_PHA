import 'package:flutter_test/flutter_test.dart';
import 'package:planyr/shared/week_utils.dart';

void main() {
  group('startOfWeek (Monday start)', () {
    test('returns Monday for a Monday', () {
      final monday = DateTime.utc(2026, 3, 16);
      expect(startOfWeek(monday), DateTime.utc(2026, 3, 16));
    });

    test('returns Monday for a Wednesday', () {
      final wed = DateTime(2026, 3, 18);
      expect(startOfWeek(wed), DateTime.utc(2026, 3, 16));
    });

    test('returns Monday for a Sunday', () {
      final sun = DateTime.utc(2026, 3, 22);
      expect(startOfWeek(sun), DateTime.utc(2026, 3, 16));
    });

    test('strips time component', () {
      final wedWithTime = DateTime(2026, 3, 18, 14, 30, 45);
      final result = startOfWeek(wedWithTime);
      expect(result, DateTime.utc(2026, 3, 16));
      expect(result.hour, 0);
      expect(result.minute, 0);
    });
  });

  group('startOfWeek (Sunday start)', () {
    test('returns Sunday for a Sunday', () {
      final sun = DateTime.utc(2026, 3, 22);
      expect(
        startOfWeek(sun, firstDay: DateTime.sunday),
        DateTime.utc(2026, 3, 22),
      );
    });

    test('returns Sunday for a Wednesday', () {
      final wed = DateTime(2026, 3, 18);
      expect(
        startOfWeek(wed, firstDay: DateTime.sunday),
        DateTime.utc(2026, 3, 15),
      );
    });

    test('returns Sunday for a Saturday', () {
      final sat = DateTime(2026, 3, 21);
      expect(
        startOfWeek(sat, firstDay: DateTime.sunday),
        DateTime.utc(2026, 3, 15),
      );
    });
  });

  group('weekBoardName', () {
    test('formats correctly', () {
      final monday = DateTime.utc(2026, 3, 16);
      expect(weekBoardName(monday), 'Week of Mar 16');
    });
  });

  group('chevron round-trip preserves UTC invariant (#73)', () {
    // The "This week" button hides itself when
    // _currentWeekStart == startOfWeek(DateTime.now()).
    // startOfWeek always returns DateTime.utc(...). The Prev → Next
    // round-trip in WeeklyViewScreen used to rebuild that value with
    // the local-default DateTime(...) constructor, which compares
    // unequal even when y/m/d match — so the button stayed enabled
    // after the round-trip back to the current week.
    test('local-default DateTime arithmetic loses isUtc=true', () {
      final start = startOfWeek(DateTime.now());
      // Pre-fix shape: local-default constructor.
      final prev = DateTime(start.year, start.month, start.day - 7);
      final back = DateTime(prev.year, prev.month, prev.day + 7);
      expect(
        back == start,
        isFalse,
        reason:
            'pre-fix: round-trip returns to local DateTime, '
            'which compares unequal to UTC startOfWeek even '
            'when calendar fields match',
      );
    });

    test('DateTime.utc arithmetic round-trips back to startOfWeek '
        'exactly', () {
      final start = startOfWeek(DateTime.now());
      // Fix shape: UTC constructor.
      final prev = DateTime.utc(start.year, start.month, start.day - 7);
      final back = DateTime.utc(prev.year, prev.month, prev.day + 7);
      expect(
        back,
        start,
        reason:
            'with UTC arithmetic the chevron round-trip lands '
            'on the same UTC midnight, so the isCurrentWeek '
            'equality check disables the button as expected',
      );
    });
  });
}
