import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/auth/data/auth_repository.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/sync/data/change_tracker.dart';
import 'package:planyr/features/sync/data/sync_api_client.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';

/// Regression for #83.
///
/// `Sync.syncNow` is async with no in-flight guard. Two concurrent
/// callers (e.g. an auth-state-change-triggered sync racing with a
/// scheduleSyncAfterWrite debounce firing during a lifecycle resume)
/// each fetch the same lastSync cursor, each call getChangesSince,
/// each push, each pull, and race the cursor write at the end.
///
/// The fix: a single in-flight Future. The first caller starts the
/// real work; subsequent concurrent callers join the same Future.
///
/// We instrument **pull** (always fires once per sync) rather than
/// push (gated on `changes.isNotEmpty`) so the assertions hold with
/// an empty in-memory test DB.

class _FakeAuthRepository extends AuthRepository {
  AuthTokens? storedTokens;
  AuthUser? storedUser;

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
}

class _FakeSyncApiClient extends SyncApiClient {
  int pushCount = 0;
  int pullCount = 0;

  /// If non-null, pull awaits this completer before returning. Lets
  /// tests keep multiple syncNow calls in flight at once.
  Completer<void>? blockPullUntil;

  /// If non-null and the predicate returns true, pull throws.
  bool Function()? throwOnPullIf;

  @override
  Future<({int accepted, int rejected, String serverTime})> push({
    required String accessToken,
    required String deviceId,
    required List<SyncChange> changes,
  }) async {
    pushCount++;
    return (
      accepted: changes.length,
      rejected: 0,
      serverTime: DateTime.now().toUtc().toIso8601String(),
    );
  }

  @override
  Future<({List<Map<String, dynamic>> changes, String serverTime})> pull({
    required String accessToken,
    required String deviceId,
    String? since,
  }) async {
    pullCount++;
    if (throwOnPullIf?.call() ?? false) {
      throw SyncApiException('simulated pull failure');
    }
    if (blockPullUntil != null) {
      await blockPullUntil!.future;
    }
    return (
      changes: <Map<String, dynamic>>[],
      serverTime: DateTime.now().toUtc().toIso8601String(),
    );
  }
}

void main() {
  Future<
    ({
      ProviderContainer container,
      _FakeAuthRepository auth,
      _FakeSyncApiClient api,
      PlanyrDatabase db,
    })
  >
  setupContainer() async {
    final fakeAuth = _FakeAuthRepository()
      ..storedUser = const AuthUser(userId: 'u1', email: 'a@b.com')
      ..storedTokens = AuthTokens(
        accessToken: 'a',
        idToken: 'i',
        refreshToken: 'r',
        expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
      );
    final fakeApi = _FakeSyncApiClient();
    final db = PlanyrDatabase.forTesting(NativeDatabase.memory());

    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        syncApiClientProvider.overrideWithValue(fakeApi),
        planyrDatabaseProvider.overrideWithValue(db),
      ],
    );

    await container.read(authProvider.notifier).init();
    return (container: container, auth: fakeAuth, api: fakeApi, db: db);
  }

  test('two concurrent syncNow calls trigger only ONE pull '
      '(in-flight Future is shared)', () async {
    final ctx = await setupContainer();
    addTearDown(() async {
      ctx.container.dispose();
      await ctx.db.close();
    });

    // Block pull so both syncNow invocations are in flight at the
    // same wall-clock moment.
    ctx.api.blockPullUntil = Completer<void>();

    // Issue both calls before awaiting. Without the mutex, both
    // proceed independently — pullCount=2 once they both reach
    // the pull step.
    final notifier = ctx.container.read(syncProvider.notifier);
    final f1 = notifier.syncNow();
    final f2 = notifier.syncNow();

    // Drain microtasks so both calls have a chance to enter their
    // async bodies and reach the (blocked) pull.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // Pull should have fired exactly once. Pre-fix this is 2.
    expect(
      ctx.api.pullCount,
      1,
      reason:
          'in-flight guard must prevent the second '
          'concurrent syncNow from issuing its own pull',
    );

    // Unblock and wait for both to settle.
    ctx.api.blockPullUntil!.complete();
    await Future.wait([f1, f2]);

    expect(
      ctx.api.pullCount,
      1,
      reason: 'still exactly one pull after both calls complete',
    );
  });

  test('a syncNow that starts AFTER a previous syncNow has finished '
      'runs as a fresh sync (in-flight guard releases)', () async {
    final ctx = await setupContainer();
    addTearDown(() async {
      ctx.container.dispose();
      await ctx.db.close();
    });

    final notifier = ctx.container.read(syncProvider.notifier);

    // First sync — runs to completion.
    await notifier.syncNow();
    expect(ctx.api.pullCount, 1);

    // Second sync, after the first finished. Should fire a new pull
    // — the guard must have released.
    await notifier.syncNow();
    expect(
      ctx.api.pullCount,
      2,
      reason:
          'sequential syncs each fire a pull '
          '(no long-lived guard)',
    );
  });

  test('a syncNow that throws still releases the in-flight guard so '
      'a retry can run', () async {
    final ctx = await setupContainer();
    addTearDown(() async {
      ctx.container.dispose();
      await ctx.db.close();
    });

    var throwOnNextPull = true;
    ctx.api.throwOnPullIf = () => throwOnNextPull;

    final notifier = ctx.container.read(syncProvider.notifier);

    // First call: pull throws. syncNow catches, sets state to error,
    // returns. The in-flight guard MUST be cleared.
    await notifier.syncNow();
    expect(ctx.api.pullCount, 1);

    // Second call: should re-enter the work, not be blocked by a
    // never-cleared in-flight guard.
    throwOnNextPull = false;
    await notifier.syncNow();

    expect(
      ctx.api.pullCount,
      2,
      reason:
          'after a sync fails, the next syncNow must run, '
          'not be silently swallowed by a stuck in-flight guard',
    );
  });
}
