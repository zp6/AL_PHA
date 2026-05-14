import 'dart:io' show Platform;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:feedback/feedback.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';

import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/support_config.dart';

/// Pure shape used by [buildBugReportBody] so the formatter can be
/// unit-tested without spinning up plugins or providers.
class BugReportContext {
  final String userDescription;
  final String appVersion;
  final String platformLabel;
  final String? signedInEmail;
  final DateTime? lastSyncTime;
  final String? deviceId;

  const BugReportContext({
    required this.userDescription,
    required this.appVersion,
    required this.platformLabel,
    required this.signedInEmail,
    required this.lastSyncTime,
    required this.deviceId,
  });
}

/// Renders the email/share body. Pure — no I/O. Kept separate from
/// the send path so tests can assert on exact lines.
///
/// Includes the recipient at the top because we route through
/// `share_plus` (no `To:` pre-fill), so the tester pastes it into
/// the email app's recipient field. For the closed beta with
/// technical testers, that one-step paste is preferable to the
/// brittleness of `flutter_email_sender` (which fails entirely if
/// no email app with a configured account is installed).
String buildBugReportBody(BugReportContext ctx) {
  final buffer = StringBuffer();
  buffer.writeln('To: ${SupportConfig.supportEmail}');
  buffer.writeln('(Paste the address above into your email app\'s '
      'To: field.)');
  buffer.writeln();
  buffer.writeln('— TESTER DESCRIPTION (annotated screenshot attached) —');
  buffer.writeln();
  buffer.writeln(ctx.userDescription);
  buffer.writeln();
  buffer.writeln('— METADATA (auto) —');
  buffer.writeln('App version: ${ctx.appVersion}');
  buffer.writeln('Platform: ${ctx.platformLabel}');
  buffer.writeln(
    'Signed-in: ${ctx.signedInEmail ?? "(not signed in)"}',
  );
  buffer.writeln(
    'Last sync: '
    '${ctx.lastSyncTime?.toUtc().toIso8601String() ?? "(never)"}',
  );
  buffer.writeln('Device ID: ${ctx.deviceId ?? "(unknown)"}');
  return buffer.toString();
}

/// Captures app + device metadata, lets the feedback package
/// collect a screenshot + description, and opens the OS share
/// sheet with the bug report pre-filled. Tester picks their
/// preferred app (Gmail / Mail / Outlook / Slack / save to Drive)
/// from the sheet.
Future<void> sendBugReport(
  UserFeedback feedback,
  WidgetRef ref,
) async {
  final ctx = await _gatherContext(feedback.text, ref);

  // Pass the screenshot bytes directly to share_plus as an
  // in-memory XFile. Writing to getTemporaryDirectory() and handing
  // share_plus the path looked clean but broke on the sandboxed
  // macOS app — share_plus's NSSharingService sees a different
  // view of the filesystem from the app process and the file
  // wasn't reachable (PathNotFoundException at the share step).
  // XFile.fromData lets share_plus stage the bytes itself in a
  // location its extension can actually read.
  await Share.shareXFiles(
    [
      XFile.fromData(
        feedback.screenshot,
        name: 'planyr-bug-${DateTime.now().millisecondsSinceEpoch}.png',
        mimeType: 'image/png',
      ),
    ],
    subject:
        '${SupportConfig.bugReportSubjectPrefix} — ${ctx.appVersion}',
    text: buildBugReportBody(ctx),
  );
}

Future<BugReportContext> _gatherContext(
  String userDescription,
  WidgetRef ref,
) async {
  final pkg = await PackageInfo.fromPlatform();
  final auth = ref.read(authProvider);
  final sync = ref.read(syncProvider);
  final deviceId =
      await ref.read(syncMetaRepositoryProvider).getDeviceId();

  return BugReportContext(
    userDescription: userDescription,
    appVersion: '${pkg.version}+${pkg.buildNumber}',
    platformLabel: await _platformLabel(),
    signedInEmail: auth.user?.email,
    lastSyncTime: sync.lastSyncTime,
    deviceId: deviceId,
  );
}

/// "iOS 17.4 on iPhone 15" / "Android 14 on Pixel 8 Pro" /
/// "macOS 14.5" / etc. Tester-readable; not parsed by anyone.
Future<String> _platformLabel() async {
  final info = DeviceInfoPlugin();
  if (Platform.isIOS) {
    final i = await info.iosInfo;
    return 'iOS ${i.systemVersion} on ${i.utsname.machine}';
  }
  if (Platform.isAndroid) {
    final a = await info.androidInfo;
    return 'Android ${a.version.release} on ${a.manufacturer} ${a.model}';
  }
  if (Platform.isMacOS) {
    final m = await info.macOsInfo;
    return 'macOS ${m.osRelease} on ${m.model}';
  }
  return Platform.operatingSystem;
}

