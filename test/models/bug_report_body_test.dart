import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/bug_report/bug_report.dart';
import 'package:planyr/shared/support_config.dart';

/// Covers the email-body builder for #77. Pure formatting; the
/// rest of the flow (platform plugins, mail composer) isn't
/// tested at this layer.
void main() {
  group('buildBugReportBody', () {
    test('includes every field the triage workflow depends on', () {
      final body = buildBugReportBody(
        BugReportContext(
          userDescription: 'Tapping a marker froze the app for ~5s.',
          appVersion: '0.1.0+1',
          platformLabel: 'iOS 17.4 on iPhone15,2',
          signedInEmail: 'tester@example.com',
          lastSyncTime: DateTime.utc(2026, 5, 14, 12, 0),
          deviceId: '59334967-aaaa-bbbb-cccc-deadbeef0001',
        ),
      );

      // Recipient at the top — flutter_email_sender pre-fills the
      // composer's To: field automatically, but if the send falls
      // back to share_plus (no email client), this is the line the
      // tester pastes into their app's To: field manually.
      expect(body, contains('To: ${SupportConfig.supportEmail}'));

      // Description block + clear delimiter so the reviewer can
      // see at a glance what's tester-written vs. auto-collected.
      expect(body, contains('— TESTER DESCRIPTION'));
      expect(body, contains('Tapping a marker froze the app for ~5s.'));

      // Metadata block.
      expect(body, contains('— METADATA (auto) —'));
      expect(body, contains('App version: 0.1.0+1'));
      expect(body, contains('Platform: iOS 17.4 on iPhone15,2'));
      expect(body, contains('Signed-in: tester@example.com'));
      expect(body, contains('Last sync: 2026-05-14T12:00:00.000Z'));
      expect(body, contains('Device ID: 59334967-aaaa-bbbb-cccc-deadbeef0001'));
    });

    test('not-signed-in renders "(not signed in)" instead of null', () {
      final body = buildBugReportBody(
        const BugReportContext(
          userDescription: 'foo',
          appVersion: '0.1.0+1',
          platformLabel: 'Android 14 on Pixel 8 Pro',
          signedInEmail: null,
          lastSyncTime: null,
          deviceId: null,
        ),
      );

      expect(body, contains('Signed-in: (not signed in)'));
      expect(body, contains('Last sync: (never)'));
      expect(body, contains('Device ID: (unknown)'));
      // Critical: no literal "null" string leaks into a tester-
      // visible field.
      expect(body, isNot(contains('null')));
    });

    test('user description is preserved verbatim — including line '
        'breaks and special chars', () {
      final body = buildBugReportBody(
        BugReportContext(
          userDescription: 'Step 1: tap >\nStep 2: rotate\n100% repro',
          appVersion: '0.1.0+1',
          platformLabel: 'macOS 14.5 on Mac15,4',
          signedInEmail: 'a@b.com',
          lastSyncTime: DateTime.utc(2026, 5, 14),
          deviceId: 'd1',
        ),
      );

      expect(body, contains('Step 1: tap >\nStep 2: rotate\n100% repro'));
    });
  });
}
