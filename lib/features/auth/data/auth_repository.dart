import 'dart:convert';
import 'dart:io' show Platform;

import 'package:amazon_cognito_identity_dart_2/cognito.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:planyr/features/auth/domain/auth_config.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';

/// Minimal storage seam (#97). Lets unit tests swap in an in-memory
/// store without going through the FlutterSecureStorage platform
/// channel. Production code uses [_SecureTokenStore] on iOS /
/// Android and [_PrefsTokenStore] on macOS (see [_defaultStore]
/// for the rationale).
abstract class TokenStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production [TokenStore] for iOS + Android — wraps
/// FlutterSecureStorage's platform-backed crypto (Android
/// Keystore / iOS Keychain).
///
/// Accessibility: `first_unlock_this_device` — the token is
/// readable after the first device unlock following boot (background
/// sync needs to refresh the access token in `onResume`, so
/// `passcode` would lock that flow). `this_device` excludes the
/// item from iCloud Keychain sync. Combined: the token lives only
/// on this device, only after the user has unlocked at least once
/// since boot.
class _SecureTokenStore implements TokenStore {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// SharedPreferences-backed [TokenStore]. Used on macOS only, where
/// the sandboxed + ad-hoc-signed build can't reach Keychain even
/// with the `keychain-access-groups` entitlement set (SecItem* APIs
/// return errSecMissingEntitlement -34018 unless the app is signed
/// with a paid Apple Developer cert). The dev container is local
/// machine only — the security gap of plaintext-on-disk tokens
/// there is accepted while macOS dogfood-only. Once we ship a
/// signed macOS build (Mac App Store or notarized direct
/// distribution), swap this back to [_SecureTokenStore].
class _PrefsTokenStore implements TokenStore {
  @override
  Future<String?> read(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> write(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  @override
  Future<void> delete(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

TokenStore _defaultStore() {
  // macOS sandbox + ad-hoc signing path. iOS + Android get the
  // real platform secure store; macOS dev container stays on
  // prefs until we have a signed Mac distribution.
  if (Platform.isMacOS) return _PrefsTokenStore();
  return _SecureTokenStore();
}

/// Handles Cognito auth via the native Dart SDK.
/// No browser, deep links, or PKCE needed.
class AuthRepository {
  static const _tokensKey = 'auth_tokens';
  static const _userKey = 'auth_user';

  /// Sentinel in `SharedPreferences` after the one-shot migration
  /// from prefs → secure storage has run. Prevents repeatedly
  /// re-reading prefs that we already cleared (also serves as the
  /// breadcrumb that 'this install has been through the migration'
  /// — useful for forensics if someone reports tokens going
  /// missing).
  static const _migrationFlagKey = 'auth_storage_migrated_to_secure_v1';

  final _userPool = CognitoUserPool(
    AuthConfig.userPoolId,
    AuthConfig.clientId,
  );

  final TokenStore _store;

  /// Default constructor uses the platform-appropriate store
  /// ([_SecureTokenStore] on iOS / Android, [_PrefsTokenStore] on
  /// macOS). Tests inject a fake via [store].
  AuthRepository({TokenStore? store})
      : _store = store ?? _defaultStore();

  // ── Persistence ──────────────────────────────────────

  Future<AuthTokens?> loadTokens() async {
    await _migrateFromSharedPreferencesIfNeeded();
    final json = await _store.read(_tokensKey);
    if (json == null) return null;
    return AuthTokens.fromJson(
      jsonDecode(json) as Map<String, dynamic>,
    );
  }

  Future<AuthUser?> loadUser() async {
    await _migrateFromSharedPreferencesIfNeeded();
    final json = await _store.read(_userKey);
    if (json == null) return null;
    return AuthUser.fromJson(
      jsonDecode(json) as Map<String, dynamic>,
    );
  }

  Future<void> saveTokens(AuthTokens tokens) async {
    await _store.write(_tokensKey, jsonEncode(tokens.toJson()));
  }

  Future<void> saveUser(AuthUser user) async {
    await _store.write(_userKey, jsonEncode(user.toJson()));
  }

  Future<void> clear() async {
    await _store.delete(_tokensKey);
    await _store.delete(_userKey);
    // Belt-and-suspenders: also clear any legacy values still in
    // prefs. A user who hits sign-out before their first cold-
    // start-after-upgrade would otherwise leave the prefs entry
    // around indefinitely (since loadTokens is what triggers the
    // migration). Cheap, and a clean sign-out should produce no
    // tokens anywhere.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_tokensKey);
      await prefs.remove(_userKey);
    } catch (_) {
      // SharedPreferences unavailable in some test contexts; not
      // load-bearing.
    }
  }

  /// One-shot copy from the pre-#97 `SharedPreferences`-backed
  /// store into secure storage, then clears prefs. Idempotent —
  /// the second call sees the migration flag and exits early.
  ///
  /// Runs on the first call to `loadTokens` / `loadUser` after an
  /// upgrade. A user with no existing tokens (clean install) sees
  /// only the flag-write — no migration to do.
  ///
  /// Skipped entirely when the store is itself prefs-backed (i.e.,
  /// the macOS fallback path) — copying from prefs to prefs and
  /// then deleting prefs would silently destroy the user's tokens.
  Future<void> _migrateFromSharedPreferencesIfNeeded() async {
    if (_store is _PrefsTokenStore) return;

    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return;
    }
    if (prefs.getBool(_migrationFlagKey) == true) return;

    final tokens = prefs.getString(_tokensKey);
    if (tokens != null) {
      await _store.write(_tokensKey, tokens);
      await prefs.remove(_tokensKey);
    }
    final user = prefs.getString(_userKey);
    if (user != null) {
      await _store.write(_userKey, user);
      await prefs.remove(_userKey);
    }
    await prefs.setBool(_migrationFlagKey, true);
  }

  // ── Auth operations ──────────────────────────────────

  /// Sign in with email + password.
  Future<({AuthTokens tokens, AuthUser user})> signIn(
    String email,
    String password,
  ) async {
    final cognitoUser = CognitoUser(email, _userPool);
    final authDetails = AuthenticationDetails(
      username: email,
      password: password,
    );

    final session = await cognitoUser.authenticateUser(authDetails);
    if (session == null) {
      throw Exception('Authentication failed');
    }

    return _sessionToResult(session, email);
  }

  /// Sign up with email + password.
  Future<String> signUp(String email, String password) async {
    await _userPool.signUp(
      email,
      password,
      userAttributes: [
        AttributeArg(name: 'email', value: email),
      ],
    );
    return email;
  }

  /// Confirm sign-up with verification code.
  Future<void> confirmSignUp(String email, String code) async {
    final cognitoUser = CognitoUser(email, _userPool);
    await cognitoUser.confirmRegistration(code);
  }

  /// Resend confirmation code.
  Future<void> resendCode(String email) async {
    final cognitoUser = CognitoUser(email, _userPool);
    await cognitoUser.resendConfirmationCode();
  }

  /// Refresh tokens using persisted session.
  Future<AuthTokens?> refreshSession(AuthTokens tokens) async {
    // We need the username to refresh — extract from ID token.
    final user = _parseIdToken(tokens.idToken);
    if (user == null) return null;

    final cognitoUser = CognitoUser(user.email, _userPool);
    final refreshToken = CognitoRefreshToken(tokens.refreshToken);

    try {
      final session = await cognitoUser.refreshSession(refreshToken);
      if (session == null) return null;

      final result = _sessionToResult(session, user.email);
      // Cognito's REFRESH_TOKEN_AUTH response only contains the new
      // access + ID tokens — it never returns a new refresh token.
      // [_sessionToResult] therefore reads back as empty string and
      // would overwrite the user's working refresh token, signing
      // them out as soon as the new access token expires (~1 hour).
      // Preserve the original refresh token across refreshes.
      return result.tokens.copyWith(refreshToken: tokens.refreshToken);
    } catch (_) {
      return null;
    }
  }

  // ── Helpers ──────────────────────────────────────────

  ({AuthTokens tokens, AuthUser user}) _sessionToResult(
    CognitoUserSession session,
    String email,
  ) {
    final idToken = session.getIdToken().getJwtToken() ?? '';
    final accessToken = session.getAccessToken().getJwtToken() ?? '';
    final refreshToken = session.getRefreshToken()?.getToken() ?? '';
    final expiry = session.getAccessToken().getExpiration();

    final tokens = AuthTokens(
      accessToken: accessToken,
      idToken: idToken,
      refreshToken: refreshToken,
      // UTC at the source so isExpired and JSON round-trip are
      // independent of the host's current TZ. See auth_state.dart
      // for why the persisted format is also UTC milliseconds.
      expiresAt:
          DateTime.fromMillisecondsSinceEpoch(expiry * 1000, isUtc: true),
    );

    final user = _parseIdToken(idToken) ??
        AuthUser(userId: '', email: email);

    return (tokens: tokens, user: user);
  }

  AuthUser? _parseIdToken(String idToken) {
    try {
      final parts = idToken.split('.');
      if (parts.length != 3) return null;

      final normalized = base64Url.normalize(parts[1]);
      final decoded = utf8.decode(base64Url.decode(normalized));
      final claims = jsonDecode(decoded) as Map<String, dynamic>;

      return AuthUser(
        userId: claims['sub'] as String,
        email: claims['email'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}
