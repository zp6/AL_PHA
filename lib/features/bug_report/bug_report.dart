import 'dart:io' show File, Platform;
import 'dart:typed_data';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:feedback/feedback.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_email_sender/flutter_email_sender.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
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

/// Renders the email body. Pure — no I/O. Kept separate from the
/// send path so tests can assert on exact lines.
///
/// The first line is the recipient address. flutter_email_sender's
/// happy path drops this into the composer's To: field
/// automatically — but if we have to fall back to share_plus
/// (e.g., no email client on macOS, or some other failure), the
/// recipient is at least visible at the top of the message body
/// so the tester can paste it into their app's To: field manually.
String buildBugReportBody(BugReportContext ctx) {
  final buffer = StringBuffer();
  buffer.writeln('To: ${SupportConfig.supportEmail}');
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
  final subject =
      '${SupportConfig.bugReportSubjectPrefix} — ${ctx.appVersion}';
  final body = buildBugReportBody(ctx);

  // Try flutter_email_sender first — when it works (a configured
  // email app present), the tester gets a composer with the
  // recipient, subject, body, AND screenshot pre-filled. No
  // copy-paste needed.
  //
  // When it fails — most often "No email clients found!" on a
  // dev/test device without a configured Mail/Gmail account —
  // fall back to share_plus's generic OS share sheet so the
  // tester can still pick AirDrop / Slack / Save to Drive /
  // whatever they have. The body's first line is the recipient
  // address, so the tester can paste it into the To: field in
  // whichever app they choose.
  final screenshotFile = await _saveScreenshot(feedback.screenshot);
  try {
    await FlutterEmailSender.send(Email(
      subject: subject,
      recipients: [SupportConfig.supportEmail],
      body: body,
      attachmentPaths: [screenshotFile.path],
      isHTML: false,
    ));
    return;
  } on PlatformException {
    // No email client / unreachable composer. Fall through to
    // share_plus.
  }

  await Share.shareXFiles(
    [
      XFile.fromData(
        feedback.screenshot,
        name: p.basename(screenshotFile.path),
        mimeType: 'image/png',
      ),
    ],
    subject: subject,
    text: body,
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

/// Writes the screenshot bytes to a temp file so
/// `flutter_email_sender` can attach it. The macOS sandbox issue
/// we hit earlier with share_plus + temp paths doesn't apply here:
/// flutter_email_sender hands the path to the email composer
/// (Mail/Gmail/Outlook) which runs in the same app process and
/// can read the file directly.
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

