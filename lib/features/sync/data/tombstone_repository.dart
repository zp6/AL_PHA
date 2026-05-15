import 'package:drift/drift.dart' hide isNull, isNotNull;

import 'package:planyr/shared/database.dart';

/// Records every local hard-delete in the [DeletedRecords] table so
/// [ChangeTracker] can emit them as `deleted: true` push changes on
/// the next sync. Without this, the cloud keeps the row (its scan
/// only sees rows that still exist) and the next pull restores it.
class TombstoneRepository {
  final PlanyrDatabase _db;

  TombstoneRepository(this._db);

  /// Record a delete of `targetTable[id]`. Safe to call inside the
  /// same transaction as the actual delete.
  Future<void> record(String targetTable, String rowKey) async {
    await _db
        .into(_db.deletedRecords)
        .insert(
          DeletedRecordsCompanion.insert(
            targetTable: targetTable,
            rowKey: rowKey,
            deletedAt: DateTime.now().toUtc(),
          ),
        );
  }

  /// Convenience for junction tables (task_tags, series_tags) which
  /// have composite keys.
  Future<void> recordComposite(String targetTable, String key1, String key2) =>
      record(targetTable, '$key1:$key2');

  /// All tombstones recorded after [since] (used by ChangeTracker).
  Future<List<DeletedRecordRow>> changesSince(DateTime? since) {
    final query = _db.select(_db.deletedRecords);
    if (since != null) {
      query.where((t) => t.deletedAt.isBiggerThanValue(since));
    }
    return query.get();
  }
}
