import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:planyr/features/auth/data/auth_repository.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';

/// Regression for #97 — auth tokens used to live in
/// `SharedPreferences`, which is plaintext on disk on every
/// platform (Android XML in /data/data, iOS/macOS NSUserDefaults
/// plist). After the fix, tokens live in the platform secure
/// store and existing users get a one-shot migration on first
/// launch.

/// In-memory [TokenStore] for unit tests. Production code uses
/// the FlutterSecureStorage-backed private impl in
/// `auth_repository.dart`; tests inject this one so they don't
/// have to mock the platform channel.
class _InMemoryTokenStore implements TokenStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sampleTokens = AuthTokens(
    accessToken: 'a',
    idToken: 'i',
    refreshToken: 'r',
    expiresAt: DateTime.utc(2026, 5, 14, 12),
  );
  const sampleUser = AuthUser(userId: 'u1', email: 'a@b.com');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AuthRepository — secure storage round-trip', () {
    test('saveTokens / loadTokens round-trip via the injected store', () async {
      final store = _InMemoryTokenStore();
      final repo = AuthRepository(store: store);

      expect(await repo.loadTokens(), isNull);
      await repo.saveTokens(sampleTokens);
      final loaded = await repo.loadTokens();
      expect(loaded, isNotNull);
      expect(loaded!.accessToken, 'a');
      expect(loaded.refreshToken, 'r');
      expect(loaded.expiresAt, sampleTokens.expiresAt);

      // Stored value should be the JSON blob — proves we're not
      // serializing through some other format that would hide a
      // shape mismatch with the future SecureTokenStore.
      expect(store.values['auth_tokens'], jsonEncode(sampleTokens.toJson()));
    });

    test(
      'clear() removes both tokens and user from the secure store',
      () async {
        final store = _InMemoryTokenStore();
        final repo = AuthRepository(store: store);

        await repo.saveTokens(sampleTokens);
        await repo.saveUser(sampleUser);
        expect(store.values, isNotEmpty);

        await repo.clear();
        expect(await repo.loadTokens(), isNull);
        expect(await repo.loadUser(), isNull);
        expect(store.values.containsKey('auth_tokens'), isFalse);
        expect(store.values.containsKey('auth_user'), isFalse);
      },
    );
  });

  group('AuthRepository — one-shot migration from SharedPreferences', () {
    test('first loadTokens after upgrade copies prefs → secure store '
        'and clears prefs', () async {
      // Seed pre-#97 state: tokens and user JSON in
      // SharedPreferences, no entry in secure storage, no
      // migration flag.
      SharedPreferences.setMockInitialValues({
        'auth_tokens': jsonEncode(sampleTokens.toJson()),
        'auth_user': jsonEncode(sampleUser.toJson()),
      });

      final store = _InMemoryTokenStore();
      final repo = AuthRepository(store: store);

      final loaded = await repo.loadTokens();
      expect(
        loaded,
        isNotNull,
        reason:
            'existing user must NOT be forced through a '
            're-login on the upgrade — tokens migrate silently',
      );
      expect(loaded!.refreshToken, 'r');

      // Secure store now has the tokens.
      expect(store.values['auth_tokens'], jsonEncode(sampleTokens.toJson()));
      // SharedPreferences no longer does.
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('auth_tokens'),
        isNull,
        reason:
            'legacy plaintext copy must be cleared — '
            'leaving it around defeats the security improvement',
      );
      // Migration flag set so subsequent calls skip the migration.
      expect(prefs.getBool('auth_storage_migrated_to_secure_v1'), isTrue);
    });

    test('subsequent loadTokens does NOT re-trigger migration', () async {
      // Set up: post-migration state. Migration flag set, secure
      // store has the real tokens, prefs has stale (different)
      // tokens that should NOT be picked up.
      final staleTokens = sampleTokens.copyWith(refreshToken: 'STALE');
      SharedPreferences.setMockInitialValues({
        'auth_tokens': jsonEncode(staleTokens.toJson()),
        'auth_storage_migrated_to_secure_v1': true,
      });

      final store = _InMemoryTokenStore();
      store.values['auth_tokens'] = jsonEncode(sampleTokens.toJson());
      final repo = AuthRepository(store: store);

      final loaded = await repo.loadTokens();
      expect(loaded, isNotNull);
      // Critical: we returned the secure-store value, NOT the
      // stale prefs value. A re-migration would have overwritten
      // secure-store tokens with the stale ones.
      expect(
        loaded!.refreshToken,
        'r',
        reason:
            'flag must short-circuit the migration; stale '
            'prefs values must not be re-promoted',
      );
    });

    test('clean install (no prefs, no secure tokens) is a no-op', () async {
      // No prefs entries, no secure entries — just a fresh user
      // who never had the legacy storage. loadTokens returns null
      // and the migration flag flips to true (so we don't re-scan
      // prefs every cold start).
      final store = _InMemoryTokenStore();
      final repo = AuthRepository(store: store);

      final loaded = await repo.loadTokens();
      expect(loaded, isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool('auth_storage_migrated_to_secure_v1'),
        isTrue,
        reason:
            'flag should be set even on clean install — '
            'otherwise every cold start re-runs the (empty) '
            'migration scan',
      );
    });

    test('migration runs from loadUser too, not just loadTokens', () async {
      // Edge case: a user who somehow opens the app to a screen
      // that calls loadUser first (not loadTokens). The migration
      // must fire regardless of which load path runs first.
      SharedPreferences.setMockInitialValues({
        'auth_user': jsonEncode(sampleUser.toJson()),
      });

      final store = _InMemoryTokenStore();
      final repo = AuthRepository(store: store);

      final loaded = await repo.loadUser();
      expect(loaded, isNotNull);
      expect(loaded!.email, 'a@b.com');

      // Migration flag set.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('auth_storage_migrated_to_secure_v1'), isTrue);
    });
  });
}
