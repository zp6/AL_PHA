/// Cognito configuration.
///
/// Each constant is overridable at build time via --dart-define so a
/// single source tree can produce builds pointing at different
/// Cognito user pools (e.g., dev vs. prod once #68 lands). Defaults
/// are the current dev resources — unflagged builds behave exactly
/// as before.
///
/// Build flags (defaults shown):
/// ```
/// --dart-define=PLANYR_COGNITO_USER_POOL_ID=us-west-2_0XUQCSZTQ
/// --dart-define=PLANYR_COGNITO_CLIENT_ID=6dlbd25ui97rt3b4bcosmc5tmp
/// --dart-define=PLANYR_COGNITO_REGION=us-west-2
/// --dart-define=PLANYR_COGNITO_DOMAIN=alpha-dev-773469078444
/// ```
class AuthConfig {
  static const userPoolId = String.fromEnvironment(
    'PLANYR_COGNITO_USER_POOL_ID',
    defaultValue: 'us-west-2_0XUQCSZTQ',
  );
  static const clientId = String.fromEnvironment(
    'PLANYR_COGNITO_CLIENT_ID',
    defaultValue: '6dlbd25ui97rt3b4bcosmc5tmp',
  );
  static const region = String.fromEnvironment(
    'PLANYR_COGNITO_REGION',
    defaultValue: 'us-west-2',
  );

  /// Cognito hosted UI sign-out URL.
  static const domain = String.fromEnvironment(
    'PLANYR_COGNITO_DOMAIN',
    defaultValue: 'alpha-dev-773469078444',
  );
  static String get hostedUiBase =>
      'https://$domain.auth.$region.amazoncognito.com';
}
