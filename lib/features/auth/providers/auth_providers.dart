import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:planyr/features/auth/data/auth_repository.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';

part 'auth_providers.g.dart';

/// AuthRepository as a Riverpod provider so tests can substitute a
/// fake — needed for testing init/refresh paths without hitting real
/// Cognito.
@Riverpod(keepAlive: true)
AuthRepository authRepository(AuthRepositoryRef ref) {
  return AuthRepository();
}

@Riverpod(keepAlive: true)
class Auth extends _$Auth {
  AuthRepository get _repo => ref.read(authRepositoryProvider);

  @override
  ({AuthUser? user, AuthTokens? tokens}) build() {
    return (user: null, tokens: null);
  }

  bool get isSignedIn => state.user != null && state.tokens != null;

  /// Load persisted auth state on app start.
  Future<void> init() async {
    final tokens = await _repo.loadTokens();
    final user = await _repo.loadUser();
    if (tokens == null || user == null) return;

    // Set state from the persisted pair BEFORE any refresh, so
    // _tryRefresh sees the correct user when it rebuilds state.
    // Pre-fix, init() called _tryRefresh on expired tokens with
    // state.user still null, so a successful refresh produced
    // state = (user: null, tokens: refreshed) and the app fell to
    // the sign-in screen even though Cognito had just refreshed
    // the session (#74).
    state = (user: user, tokens: tokens);

    if (tokens.isExpired) {
      await _tryRefresh(tokens);
    }
  }

  /// Sign in with email + password.
  Future<void> signIn(String email, String password) async {
    final result = await _repo.signIn(email, password);
    await _repo.saveTokens(result.tokens);
    await _repo.saveUser(result.user);
    state = (user: result.user, tokens: result.tokens);
  }

  /// Sign up with email + password. Returns the email for
  /// the confirmation step.
  Future<String> signUp(String email, String password) async {
    return await _repo.signUp(email, password);
  }

  /// Confirm sign-up with verification code, then auto sign-in.
  Future<void> confirmAndSignIn(
    String email,
    String password,
    String code,
  ) async {
    await _repo.confirmSignUp(email, code);
    await signIn(email, password);
  }

  /// Resend confirmation code.
  Future<void> resendCode(String email) async {
    await _repo.resendCode(email);
  }

  /// Sign out: clear local state.
  Future<void> signOut() async {
    await _repo.clear();
    state = (user: null, tokens: null);
  }

  /// Permanently delete the signed-in user's account (#98 slice).
  ///
  /// Server-side: soft-deletes user-owned rows, removes the Cognito
  /// user. Local-side after success: wipes the Drift DB (so a
  /// future re-signup with the same email starts clean) and clears
  /// the stored tokens.
  ///
  /// Throws if the server call fails — caller should leave the
  /// account intact and surface an error. Throwing instead of
  /// half-completing avoids the "Cognito user gone but local data
  /// still here" half-state.
  Future<void> deleteAccount() async {
    final accessToken = await getAccessToken();
    if (accessToken == null) {
      throw StateError(
        'Account deletion requires a valid session — sign in again',
      );
    }
    final api = ref.read(syncApiClientProvider);
    await api.deleteAccount(accessToken: accessToken);

    // Server delete succeeded. Now wipe local state.
    final db = ref.read(planyrDatabaseProvider);
    await _wipeLocalDatabase(db);
    await _repo.clear();
    state = (user: null, tokens: null);
  }

  /// Drops every row in every user-data table. Schema stays
  /// intact so the next sign-in pulls fresh from cloud.
  Future<void> _wipeLocalDatabase(PlanyrDatabase db) async {
    await db.transaction(() async {
      // Order matters: child tables first so FK constraints are
      // satisfied. The list mirrors the schema; if a new table is
      // added in a future migration, add it here too.
      await db.customStatement('DELETE FROM task_tags');
      await db.customStatement('DELETE FROM series_tags');
      await db.customStatement('DELETE FROM subtasks');
      await db.customStatement('DELETE FROM task_notes');
      await db.customStatement('DELETE FROM markers');
      await db.customStatement('DELETE FROM tasks');
      await db.customStatement('DELETE FROM board_columns');
      await db.customStatement('DELETE FROM boards');
      await db.customStatement('DELETE FROM recurring_series');
      await db.customStatement('DELETE FROM tags');
      await db.customStatement('DELETE FROM deleted_records');
      await db.customStatement('DELETE FROM sync_meta');
    });
  }

  /// Get a valid access token, refreshing if needed.
  Future<String?> getAccessToken() async {
    final tokens = state.tokens;
    if (tokens == null) return null;

    if (tokens.isExpired) {
      return await _tryRefresh(tokens);
    }
    return tokens.accessToken;
  }

  Future<String?> _tryRefresh(AuthTokens tokens) async {
    final refreshed = await _repo.refreshSession(tokens);
    if (refreshed == null) {
      await _repo.clear();
      state = (user: null, tokens: null);
      return null;
    }

    final user = state.user;
    await _repo.saveTokens(refreshed);
    state = (user: user, tokens: refreshed);
    return refreshed.accessToken;
  }
}
