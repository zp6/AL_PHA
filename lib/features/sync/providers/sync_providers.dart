import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/board/providers/day_summary_provider.dart';
import 'package:planyr/features/board/providers/weekly_board_provider.dart';
import 'package:planyr/features/sync/data/board_deduper.dart';
import 'package:planyr/features/sync/data/remote_change_applier.dart';
import 'package:planyr/features/sync/data/sync_api_client.dart';
import 'package:planyr/features/sync/domain/sync_status.dart';
import 'package:planyr/shared/providers.dart';

part 'sync_providers.g.dart';

/// SyncApiClient as a Riverpod provider so tests can substitute a
/// fake — needed for testing concurrency / race / retry behavior
/// without hitting the real Lambda endpoints.
@Riverpod(keepAlive: true)
SyncApiClient syncApiClient(SyncApiClientRef ref) {
  return SyncApiClient();
}

@Riverpod(keepAlive: true)
class Sync extends _$Sync {
  SyncApiClient get _api => ref.read(syncApiClientProvider);
  Timer? _debounce;

  /// In-flight syncNow Future (#83). Concurrent callers join the
  /// same Future instead of starting parallel sync cycles that race
  /// the cursor write at the end. Cleared in a `finally` so a sync
  /// that throws still releases the guard and the next syncNow can
  /// run.
  Future<void>? _inFlight;

  @override
  ({SyncState status, String? lastError, DateTime? lastSyncTime}) build() {
    ref.onDispose(() => _debounce?.cancel());
    // The signed-out → signed-in trigger lives in main.dart on the
    // ProviderContainer so it fires regardless of whether anything
    // has yet read syncProvider. Registering it here would race the
    // first ref.watch(syncProvider) — sign-in could happen before
    // Sync.build runs and the listener would never fire.
    return (status: SyncState.idle, lastError: null, lastSyncTime: null);
  }

  /// Run a full sync cycle: push local changes, pull remote.
  ///
  /// Concurrent callers share the in-flight Future — the second
  /// caller awaits the first caller's work rather than running its
  /// own cycle.
  Future<void> syncNow() {
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = _doSync();
    _inFlight = future;
    return future.whenComplete(() {
      _inFlight = null;
    });
  }

  Future<void> _doSync() async {
    final auth = ref.read(authProvider);
    if (auth.user == null || auth.tokens == null) return;

    final accessToken =
        await ref.read(authProvider.notifier).getAccessToken();
    if (accessToken == null) {
      state = (
        status: SyncState.error,
        lastError: 'Session expired — sign in again',
        lastSyncTime: state.lastSyncTime,
      );
      return;
    }
    state = (
      status: SyncState.syncing,
      lastError: null,
      lastSyncTime: state.lastSyncTime,
    );

    try {
      final meta = ref.read(syncMetaRepositoryProvider);
      final tracker = ref.read(changeTrackerProvider);

      // Ensure we have a device ID.
      var deviceId = await meta.getDeviceId();
      if (deviceId == null) {
        deviceId = const Uuid().v4();
        await meta.setDeviceId(deviceId);
      }

      final lastSync = await meta.getLastSyncTime();

      // ── Push ──
      final changes = await tracker.getChangesSince(lastSync);
      if (changes.isNotEmpty) {
        await _api.push(
          accessToken: accessToken,
          deviceId: deviceId,
          changes: changes,
        );
      }

      // ── Pull ──
      final pullResult = await _api.pull(
        accessToken: accessToken,
        deviceId: deviceId,
        since: lastSync?.toUtc().toIso8601String(),
      );
      if (pullResult.changes.isNotEmpty) {
        await _applyRemoteChanges(pullResult.changes);
      }

      // ── Dedupe weekly boards ──
      // Before sync, two devices launching offline can each create a
      // board for the same week with different UUIDs. After pull we
      // see them both locally; merge them deterministically and push
      // the deletes so other devices converge too.
      final dedupeDeletes = await BoardDeduper(
        ref.read(planyrDatabaseProvider),
        ref.read(tombstoneRepositoryProvider),
      ).dedupeWeeklyBoards();
      if (dedupeDeletes.isNotEmpty) {
        await _api.push(
          accessToken: accessToken,
          deviceId: deviceId,
          changes: dedupeDeletes,
        );
      }

      // Drift's stream watchers wake the per-board UI providers
      // (taskList, columnList, markersByBoard) automatically. But
      // weeklyBoardProvider and daySummariesProvider are plain
      // Future providers — they cache `weekStart → boardId` and
      // marker aggregates respectively, and don't react to DB
      // changes. After a pull or a dedupe the cached boardId can
      // point at a board we just deleted (the user sees an empty
      // grid until they navigate). Invalidate both so the next
      // build re-resolves them.
      ref.invalidate(weeklyBoardProvider);
      ref.invalidate(daySummariesProvider);

      // Update sync cursor.
      final serverTime = DateTime.tryParse(pullResult.serverTime) ??
          DateTime.now().toUtc();
      await meta.setLastSyncTime(serverTime);

      state = (
        status: SyncState.synced,
        lastError: null,
        lastSyncTime: serverTime,
      );
    } catch (e) {
      state = (
        status: SyncState.error,
        lastError: e.toString(),
        lastSyncTime: state.lastSyncTime,
      );
    }
  }

  /// Schedule a sync after a short debounce (call after local writes).
  void scheduleSyncAfterWrite() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 5), () {
      syncNow();
    });
  }

  /// Cancel the debounce and run sync immediately. Awaitable, so
  /// callers (e.g. app lifecycle paused/detached) can flush pending
  /// writes before the process is suspended.
  Future<void> flushPendingSync() async {
    _debounce?.cancel();
    _debounce = null;
    await syncNow();
  }

  /// Apply remote changes to the local DB. Delegated to
  /// [RemoteChangeApplier] so the LWW upsert logic is unit-testable
  /// without HTTP / Riverpod plumbing.
  Future<void> _applyRemoteChanges(
    List<Map<String, dynamic>> changes,
  ) async {
    await RemoteChangeApplier(
      ref.read(planyrDatabaseProvider),
    ).apply(changes);
  }
}
