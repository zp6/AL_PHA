import 'package:planyr/shared/database.dart';

/// Stores sync metadata (device_id, sync cursors) in a local
/// key-value table that survives app restarts.
///
/// Two cursors, not one (#81). A single cursor conflates device time
/// (used to filter local rows for push) with server time (used as the
/// `since` parameter of pull). Any clock skew or in-flight-write race
/// silently strands edits. The split:
///   - `last_local_pushed_at` — device time captured BEFORE
///     ChangeTracker scans local rows, minus a small safety margin.
///   - `last_remote_pulled_at` — server time returned by the most
///     recent pull.
class SyncMetaRepository {
  final PlanyrDatabase _db;

  SyncMetaRepository(this._db);

  static const keyDeviceId = 'device_id';
  static const keyLastSyncTime = 'last_sync_time';
  static const keyLastLocalPushedAt = 'last_local_pushed_at';
  static const keyLastRemotePulledAt = 'last_remote_pulled_at';

  Future<String?> get(String key) async {
    final query = _db.select(_db.syncMeta)..where((t) => t.key.equals(key));
    final row = await query.getSingleOrNull();
    return row?.value;
  }

  Future<void> set(String key, String value) async {
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(
          SyncMetaCompanion.insert(key: key, value: value),
        );
  }

  Future<String?> getDeviceId() => get(keyDeviceId);

  Future<void> setDeviceId(String id) => set(keyDeviceId, id);

  Future<DateTime?> getLastSyncTime() async {
    final value = await get(keyLastSyncTime);
    if (value == null) return null;
    return DateTime.tryParse(value);
  }

  Future<void> setLastSyncTime(DateTime time) =>
      set(keyLastSyncTime, time.toUtc().toIso8601String());

  /// Local-clock cursor used to filter unsynced rows for push. Falls
  /// back to the legacy `last_sync_time` when the split cursor is
  /// unset so a fresh upgrade does not re-push the entire dataset.
  Future<DateTime?> getLastLocalPushedAt() async {
    final value = await get(keyLastLocalPushedAt);
    if (value != null) return DateTime.tryParse(value);
    return getLastSyncTime();
  }

  Future<void> setLastLocalPushedAt(DateTime time) =>
      set(keyLastLocalPushedAt, time.toUtc().toIso8601String());

  /// Server-clock cursor used as the `since` parameter on the next
  /// pull. Falls back to the legacy `last_sync_time` on first read
  /// after upgrade so a fresh upgrade does not re-pull everything.
  Future<DateTime?> getLastRemotePulledAt() async {
    final value = await get(keyLastRemotePulledAt);
    if (value != null) return DateTime.tryParse(value);
    return getLastSyncTime();
  }

  Future<void> setLastRemotePulledAt(DateTime time) =>
      set(keyLastRemotePulledAt, time.toUtc().toIso8601String());
}
