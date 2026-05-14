/// Support / bug-report endpoints. Overridable at build time so the
/// recipient address can change without a code review (e.g., a
/// triage rotation, a SaaS replacement for the manual triage).
///
/// Override at build time:
/// ```
/// --dart-define=PLANYR_SUPPORT_EMAIL=bugs@example.com
/// ```
class SupportConfig {
  /// Recipient for in-app bug reports (#77). Default routes to the
  /// Cloudflare Email Routing mailbox on planyr.day, which forwards
  /// to the maintainer's personal inbox. Real transactional email
  /// (sending) is tracked separately in #105.
  static const supportEmail = String.fromEnvironment(
    'PLANYR_SUPPORT_EMAIL',
    defaultValue: 'bugs@planyr.day',
  );

  /// Subject prefix on bug-report emails. Lets triage tools filter
  /// on a stable token even if the rest of the subject is free-form.
  static const bugReportSubjectPrefix = 'Planyr Bug Report';
}
