import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

part 'database.g.dart';

// --- Table definitions ---

@DataClassName('BoardRow')
class Boards extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get type => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  DateTimeColumn get weekStart => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('BoardColumnRow')
class BoardColumns extends Table {
  TextColumn get id => text()();
  TextColumn get boardId => text().references(Boards, #id)();
  TextColumn get label => text()();
  IntColumn get position => integer()();
  TextColumn get type => text().withDefault(const Constant('custom'))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('TaskRow')
class Tasks extends Table {
  TextColumn get id => text()();
  TextColumn get boardId => text().references(Boards, #id)();
  TextColumn get title => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get state => text().withDefault(const Constant('open'))();
  IntColumn get priority => integer().withDefault(const Constant(0))();
  IntColumn get position => integer()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get completedAt => dateTime().nullable()();
  DateTimeColumn get deadline => dateTime().nullable()();
  TextColumn get migratedFromBoardId => text().nullable()();
  TextColumn get migratedFromTaskId => text().nullable()();
  BoolColumn get isEvent => boolean().withDefault(const Constant(false))();
  TextColumn get scheduledTime => text().nullable()();
  TextColumn get recurrenceRule => text().nullable()();
  TextColumn get seriesId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MarkerRow')
class Markers extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get columnId => text().references(BoardColumns, #id)();
  TextColumn get boardId => text().references(Boards, #id)();
  TextColumn get symbol => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {taskId, columnId},
  ];
}

@DataClassName('TaskNoteRow')
class TaskNotes extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get content => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Checklist items belonging to a task (#80). Subtasks are dumb on
/// purpose: title + done + position. No own day-markers, tags, notes,
/// or recurrence — they live entirely inside their parent task.
@DataClassName('SubtaskRow')
class Subtasks extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get title => text()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  IntColumn get position => integer()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('RecurringSeriesRow')
class RecurringSeriesTable extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  IntColumn get priority => integer().withDefault(const Constant(0))();
  TextColumn get recurrenceRule => text()();
  BoolColumn get isEvent =>
      boolean().withDefault(const Constant(false))();
  TextColumn get scheduledTime => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  // Bumped on every mutation (rename, recolor of tags, recurrence
  // rule change, etc.). The sync change-tracker scans series_tags
  // through recurring_series — relying on createdAt for that scan
  // means tag edits to existing series never push (#52).
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get endedAt => dateTime().nullable()();
  // Subtask template for recurring series (#80). JSON-encoded list
  // of {title, position}. Each materialized instance gets a fresh
  // copy with all items unchecked. Series-level edits (this/all
  // prompt) write back here so future instances pick up the change.
  TextColumn get subtasksTemplate =>
      text().withDefault(const Constant('[]'))();

  @override
  String get tableName => 'recurring_series';

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SeriesTagRow')
class SeriesTags extends Table {
  TextColumn get seriesId =>
      text().references(RecurringSeriesTable, #id)();
  TextColumn get tagId => text().references(Tags, #id)();
  IntColumn get slot => integer()();

  @override
  Set<Column> get primaryKey => {seriesId, tagId};
}

@DataClassName('TagRow')
class Tags extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 30)();
  IntColumn get color => integer()();
  IntColumn get position => integer()();
  DateTimeColumn get createdAt => dateTime()();
  // Bumped on every mutation (rename, color, position). The sync
  // change-tracker filters by updatedAt; relying on createdAt
  // means edits to existing tags never push.
  DateTimeColumn get updatedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('TaskTagRow')
class TaskTags extends Table {
  TextColumn get taskId => text().references(Tasks, #id)();
  TextColumn get tagId => text().references(Tags, #id)();
  IntColumn get slot => integer()();

  @override
  Set<Column> get primaryKey => {taskId, tagId};
}

@DataClassName('SyncMetaRow')
class SyncMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// Records local deletes so the change tracker can emit them on the
/// next sync push. Without this, hard-deletes leave nothing for the
/// timestamp-scan tracker to find and the cloud keeps the row, which
/// pulls back into other devices on next sync.
///
/// [rowKey] is the row's primary key serialized as a string. For
/// junction tables with composite keys it's `key1:key2` (e.g.
/// `taskId:tagId`).
@DataClassName('DeletedRecordRow')
class DeletedRecords extends Table {
  IntColumn get id => integer().autoIncrement()();
  // Named `targetTable` (not `tableName`) to avoid colliding with
  // Drift's Table.tableName getter, which returns the SQL name.
  TextColumn get targetTable => text()();
  TextColumn get rowKey => text()();
  DateTimeColumn get deletedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [
  Boards,
  BoardColumns,
  Tasks,
  Markers,
  TaskNotes,
  Subtasks,
  Tags,
  TaskTags,
  RecurringSeriesTable,
  SeriesTags,
  SyncMeta,
  DeletedRecords,
])
class PlanyrDatabase extends _$PlanyrDatabase {
  PlanyrDatabase() : super(_openConnection());

  PlanyrDatabase.forTesting(super.e);

  @override
  int get schemaVersion => 15;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        await customStatement(
          "UPDATE markers SET symbol = 'event' WHERE symbol = 'circle'",
        );
        await customStatement(
          "UPDATE markers SET symbol = 'slash' WHERE symbol = 'tilde'",
        );
        await customStatement(
          "UPDATE markers SET symbol = 'migratedForward' WHERE symbol = 'migrated'",
        );
        await customStatement(
          "UPDATE markers SET symbol = 'dot' WHERE symbol = 'star'",
        );
      }
      if (from < 3) {
        await customStatement(
          'ALTER TABLE boards ADD COLUMN week_start INTEGER',
        );
        // Backfill weekly boards: compute Monday from createdAt.
        // SQLite: strftime('%w') gives 0=Sun..6=Sat.
        // Monday offset: (weekday + 6) % 7 days before createdAt.
        await customStatement(
          'UPDATE boards SET week_start = '
          "created_at - ((CAST(strftime('%w', created_at / 1000, 'unixepoch') AS INTEGER) + 6) % 7) * 86400000 "
          "WHERE type = 'weekly'",
        );
      }
      if (from < 4) {
        await customStatement(
          'ALTER TABLE tasks ADD COLUMN is_event INTEGER NOT NULL DEFAULT 0',
        );
        await customStatement(
          'ALTER TABLE tasks ADD COLUMN scheduled_time TEXT',
        );
      }
      if (from < 5) {
        await customStatement(
          'ALTER TABLE tasks ADD COLUMN recurrence_rule TEXT',
        );
      }
      if (from < 6) {
        await migrator.createTable(taskNotes);
      }
      if (from < 7) {
        await migrator.createTable(tags);
        await migrator.createTable(taskTags);
      }
      if (from < 8) {
        await migrator.createTable(recurringSeriesTable);
        await migrator.createTable(seriesTags);
        await customStatement(
          'ALTER TABLE tasks ADD COLUMN series_id TEXT',
        );
        // Migrate existing recurring tasks to series.
        await _migrateRecurringToSeries();
      }
      if (from < 9) {
        // Add updatedAt to tasks for sync change tracking.
        await customStatement(
          'ALTER TABLE tasks ADD COLUMN updated_at INTEGER',
        );
        // Backfill: set updatedAt = createdAt for existing tasks.
        await customStatement(
          'UPDATE tasks SET updated_at = created_at '
          'WHERE updated_at IS NULL',
        );
        // SyncMeta table for sync state (device_id, last_sync).
        await migrator.createTable(syncMeta);
      }
      if (from < 10) {
        // Tombstones so local deletes propagate via sync push.
        await migrator.createTable(deletedRecords);
      }
      if (from < 11) {
        // Tags need updated_at so edits (rename, recolor) push.
        // Backfill = created_at so the next sync emits each tag
        // exactly once.
        await customStatement(
          'ALTER TABLE tags ADD COLUMN updated_at INTEGER',
        );
        await customStatement(
          'UPDATE tags SET updated_at = created_at '
          'WHERE updated_at IS NULL',
        );
      }
      if (from < 12) {
        // Re-stamp boards.week_start to UTC midnight of the same
        // calendar date. Previously, startOfWeek returned a local
        // DateTime, which Drift stored as the local-midnight
        // instant. After traveling to a new TZ, the next lookup
        // computed a different epoch for the same calendar Monday
        // and missed the existing board entirely — tasks looked
        // like they had disappeared. Storing UTC midnight makes
        // the value TZ-stable.
        //
        // Drift stores DateTime as **integer SECONDS** since epoch
        // — NOT milliseconds. The earlier shipped version of this
        // migration divided & re-multiplied by 1000, which mangled
        // every weekStart into a 1970-era value and triggered
        // catastrophic dedup-cascade deletes. Fixed below; the
        // damage from the buggy version is repaired in the v13
        // migration immediately following.
        await customStatement(
          'UPDATE boards SET week_start = '
          "strftime('%s', "
          "  strftime('%Y-%m-%d', "
          "    datetime(week_start, 'unixepoch', 'localtime')"
          '  )'
          ') '
          'WHERE week_start IS NOT NULL',
        );
      }
      if (from < 13) {
        // Repair damage from the buggy v12 shipped briefly on
        // 2026-05-03. That version divided/multiplied weekStart by
        // 1000 (treating Drift's seconds as milliseconds), pushing
        // every value into a wrong calendar position and triggering
        // the dedup-cascade in BoardRepository.getByWeekStart,
        // which hard-deleted boards locally and pushed soft-deletes
        // to the cloud.
        //
        // The corrupted value is plausible-looking (still a valid
        // year, often), so detection by inspection isn't reliable.
        // Instead: force the next pull to re-fetch every board from
        // the cloud (which holds the correct values, restored out
        // of band) by zeroing every local board's updated_at and
        // resetting the sync cursor. LWW then unambiguously hands
        // the win to cloud. Local-only boards (not yet pushed) are
        // untouched — pull only updates ids the cloud knows about.
        await customStatement('UPDATE boards SET updated_at = 0');
        await customStatement(
          "UPDATE sync_meta SET value = '1970-01-01T00:00:00.000Z' "
          "WHERE key = 'last_sync_time'",
        );
      }
      if (from < 14) {
        // recurring_series gets updated_at so series mutations
        // (rename, recurrence change, tag-set edit) actually push
        // — the change tracker's series_tags scan was joining
        // through recurring_series.created_at, which never moves
        // after row creation. Same shape as the v11 fix that gave
        // tags an updated_at column (#55, #52).
        //
        // Backfill = created_at so the next sync emits each series
        // exactly once. After this migration, ChangeTracker scans
        // series_tags by recurring_series.updated_at; existing tag
        // assignments propagate one more time, then quiesce.
        await customStatement(
          'ALTER TABLE recurring_series ADD COLUMN updated_at INTEGER',
        );
        await customStatement(
          'UPDATE recurring_series SET updated_at = created_at '
          'WHERE updated_at IS NULL',
        );
      }
      if (from < 15) {
        // Subtasks table for #80. New table; nothing to backfill.
        await migrator.createTable(subtasks);
        // recurring_series.subtasks_template — JSON list of
        // {title, position} that materialization spawns into the
        // new instance's subtasks table. Default '[]' for existing
        // series since none of them had subtasks before this column
        // existed.
        await customStatement(
          'ALTER TABLE recurring_series ADD COLUMN '
          "subtasks_template TEXT NOT NULL DEFAULT '[]'",
        );
      }
    },
  );

  /// One-time migration: converts existing recurring tasks into
  /// RecurringSeries rows and links them via series_id.
  Future<void> _migrateRecurringToSeries() async {
    final rows = await customSelect(
      'SELECT * FROM tasks WHERE recurrence_rule IS NOT NULL '
      "AND recurrence_rule LIKE '%FREQ=%'",
    ).get();

    // Group by (title, recurrence_rule) to form series.
    final groups = <String, List<QueryRow>>{};
    for (final row in rows) {
      final key =
          '${row.read<String>('title')}||${row.read<String>('recurrence_rule')}';
      groups.putIfAbsent(key, () => []).add(row);
    }

    for (final entry in groups.entries) {
      final source = entry.value.first;
      final seriesId =
          'series_${source.read<String>('id').substring(0, 8)}';
      final now = DateTime.now().millisecondsSinceEpoch;

      await customStatement(
        'INSERT OR IGNORE INTO recurring_series '
        '(id, title, description, priority, recurrence_rule, '
        'is_event, scheduled_time, created_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [
          seriesId,
          source.read<String>('title'),
          source.read<String>('description'),
          source.read<int>('priority'),
          source.read<String>('recurrence_rule'),
          source.read<bool>('is_event') ? 1 : 0,
          source.readNullable<String>('scheduled_time'),
          now,
        ],
      );

      // Link all tasks in the group to the series.
      for (final task in entry.value) {
        await customStatement(
          'UPDATE tasks SET series_id = ? WHERE id = ?',
          [seriesId, task.read<String>('id')],
        );
      }

      // Copy tags from source task to series.
      final taskTags = await customSelect(
        'SELECT tag_id, slot FROM task_tags WHERE task_id = ?',
        variables: [Variable(source.read<String>('id'))],
      ).get();
      for (final tt in taskTags) {
        await customStatement(
          'INSERT OR IGNORE INTO series_tags '
          '(series_id, tag_id, slot) VALUES (?, ?, ?)',
          [
            seriesId,
            tt.read<String>('tag_id'),
            tt.read<int>('slot'),
          ],
        );
      }
    }
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'planyr.db'));
    return NativeDatabase.createInBackground(file);
  });
}
