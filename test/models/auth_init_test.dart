import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/auth/data/auth_repository.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';

/// Regression for #74.
///
/// Quit-and-relaunch on Android always landed on the sign-in screen
/// even though the persisted refresh token was valid (30 days) and
/// the network refresh against Cognito succeeded. macOS overnight
/// stayed signed in — the bug only fired on a fresh process.
///
/// Root cause: init()'s expired-token branch called _tryRefresh
/// without first setting state from the persisted (user, tokens).
/// _tryRefresh read state.user (still null at init time) to rebuild
/// state, so a successful refresh produced state = (user: null,
/// tokens: refreshed). isSignedIn returned false.
///
/// Fix: set state from the persisted pair before calling
/// _tryRefresh so the refresh path sees the correct user.
class _FakeAuthRepository extends AuthRepository {
  AuthTokens? storedTokens;
  AuthUser? storedUser;

  /// Tokens returned from refreshSession. null = refresh failed.
  AuthTokens? refreshResult;

  /// How many times refreshSession was called.
  int refreshCallCount = 0;

  @override
  Future<AuthTokens?> loadTokens() async => storedTokens;

  @override
  Future<AuthUser?> loadUser() async => storedUser;

  @override
  Future<void> saveTokens(AuthTokens tokens) async {
    storedTokens = tokens;
  }

  @override
  Future<void> saveUser(AuthUser user) async {
    storedUser = user;
  }

  @override
  Future<AuthTokens?> refreshSession(AuthTokens tokens) async {
    refreshCallCount++;
    return refreshResult;
  }

  @override
  Future<void> clear() async {
    storedTokens = null;
    storedUser = null;
  }
}

void main() {
  late _FakeAuthRepository fakeRepo;
  late ProviderContainer container;

  AuthTokens makeExpiredTokens() => AuthTokens(
        accessToken: 'old-access',
        idToken: 'old-id',
        refreshToken: 'r',
        expiresAt:
            DateTime.now().toUtc().subtract(const Duration(hours: 2)),
      );

  AuthTokens makeFreshTokens() => AuthTokens(
        accessToken: 'new-access',
        idToken: 'new-id',
        refreshToken: 'r',
        expiresAt:
            DateTime.now().toUtc().add(const Duration(hours: 1)),
      );

  const persistedUser = AuthUser(userId: 'u1', email: 'a@b.com');

  setUp(() {
    fakeRepo = _FakeAuthRepository();
    container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
  });

  tearDown(() => container.dispose());

  test('init() with expired tokens + successful refresh '
      'preserves the persisted user in state', () async {
    // Disk: user + expired tokens (the post-launch shape).
    fakeRepo.storedUser = persistedUser;
    fakeRepo.storedTokens = makeExpiredTokens();
    // Network: refresh returns fresh tokens (Cognito side is fine).
    fakeRepo.refreshResult = makeFreshTokens();

    await container.read(authProvider.notifier).init();

    // The actual bug: state.user used to come back null because
    // _tryRefresh read state.user before init had populated it.
    final s = container.read(authProvider);
    expect(s.user, persistedUser,
        reason: 'a successful refresh during init must keep '
            'the persisted user in state — otherwise '
            'isSignedIn returns false and the user is bounced '
            'to the sign-in screen');
    expect(s.tokens?.accessToken, 'new-access',
        reason: 'tokens should be the refreshed set');
    expect(fakeRepo.refreshCallCount, 1);
  });

  test('init() with expired tokens + failed refresh signs out '
      '(existing behavior preserved)', () async {
    fakeRepo.storedUser = persistedUser;
    fakeRepo.storedTokens = makeExpiredTokens();
    fakeRepo.refreshResult = null; // refresh failed

    await container.read(authProvider.notifier).init();

    final s = container.read(authProvider);
    expect(s.user, isNull,
        reason: 'failed refresh must still sign out — '
            'no half-signed-in state');
    expect(s.tokens, isNull);
  });

  test('init() with fresh tokens skips refresh entirely', () async {
    fakeRepo.storedUser = persistedUser;
    fakeRepo.storedTokens = makeFreshTokens();

    await container.read(authProvider.notifier).init();

    final s = container.read(authProvider);
    expect(s.user, persistedUser);
    expect(s.tokens?.accessToken, 'new-access');
    expect(fakeRepo.refreshCallCount, 0,
        reason: 'no refresh needed when token is still valid');
  });

  test('init() with no persisted state leaves auth empty', () async {
    // Fresh install — nothing on disk.

    await container.read(authProvider.notifier).init();

    final s = container.read(authProvider);
    expect(s.user, isNull);
    expect(s.tokens, isNull);
    expect(fakeRepo.refreshCallCount, 0);
  });
}
