import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:feedback/feedback.dart';
import 'package:flutter_email_sender/flutter_email_sender.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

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

/// Renders the email body. Pure — no I/O. Kept separate from the
/// send path so tests can assert on exact lines.
String buildBugReportBody(BugReportContext ctx) {
  final buffer = StringBuffer();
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
/// collect a screenshot + description, and opens the native email
/// composer with the bug report pre-filled. Called from the
/// "Report Issue" menu item.
Future<void> sendBugReport(
  UserFeedback feedback,
  WidgetRef ref,
) async {
  final ctx = await _gatherContext(feedback.text, ref);

  // Persist the screenshot so flutter_email_sender can attach it.
  // Use the OS temp directory; the file is unique per call and the
  // OS reaps the tmp dir eventually.
  final attachment = await _saveScreenshot(feedback.screenshot);

  final email = Email(
    subject: '${SupportConfig.bugReportSubjectPrefix} — ${ctx.appVersion}',
    recipients: [SupportConfig.supportEmail],
    body: buildBugReportBody(ctx),
    attachmentPaths: [attachment.path],
    isHTML: false,
  );

  await FlutterEmailSender.send(email);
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

Future<File> _saveScreenshot(Uint8List bytes) async {
  final dir = await getTemporaryDirectory();
  final path = p.join(
    dir.path,
    'planyr-bug-${DateTime.now().millisecondsSinceEpoch}.png',
  );
  final f = File(path);
  await f.writeAsBytes(bytes, flush: true);
  return f;
}

/// Defensive: some test contexts can't resolve a tmp dir. Only used
/// in production but exposed so tests verifying the cleanup of the
/// tmp directory don't pull in path_provider's plugin channel.
Directory? debugLastTmpDir;
