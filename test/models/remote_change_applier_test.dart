import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/sync/data/remote_change_applier.dart';
import 'package:planyr/shared/database.dart';

/// Build a Postgres-shaped change row the way `sync_pull` returns it.
/// Timestamps are ISO strings (server-side); deleted_at is server-only.
Map<String, dynamic> change({
  required String table,
  required Map<String, dynamic> data,
  bool deleted = false,
}) {
  return {'table': table, 'data': data, 'deleted': deleted};
}

void main() {
  late PlanyrDatabase db;
  late RemoteChangeApplier applier;

  setUp(() {
    db = PlanyrDatabase.forTesting(NativeDatabase.memory());
    applier = RemoteChangeApplier(db);
  });

  tearDown(() async {
    await db.close();
  });

  // ── Helpers ─────────────────────────────────────────────

  Future<void> seedBoardWithMarker({
    required String boardId,
    required String taskId,
    required String columnId,
    required String markerId,
    required String symbol,
    required DateTime markerUpdatedAt,
  }) async {
    await db
        .into(db.boards)
        .insert(
          BoardsCompanion.insert(
            id: boardId,
            name: 'Test',
            type: 'weekly',
            createdAt: DateTime.utc(2026, 4, 20),
            updatedAt: DateTime.utc(2026, 4, 20),
            weekStart: Value(DateTime.utc(2026, 4, 20)),
          ),
        );
    await db
        .into(db.boardColumns)
        .insert(
          BoardColumnsCompanion.insert(
            id: columnId,
            boardId: boardId,
            label: 'M',
            position: 0,
            type: const Value('date'),
          ),
        );
    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            id: taskId,
            boardId: boardId,
            title: 'Take meds',
            position: 0,
            createdAt: DateTime.utc(2026, 4, 20),
          ),
        );
    await db
        .into(db.markers)
        .insert(
          MarkersCompanion.insert(
            id: markerId,
            taskId: taskId,
            columnId: columnId,
            boardId: boardId,
            symbol: symbol,
            updatedAt: markerUpdatedAt,
          ),
        );
  }

  // ── The core regression ─────────────────────────────────

  test('cloud-newer marker UPDATES the existing local row '
      '(macOS dot→slash regression)', () async {
    // Mirrors the production scenario: macOS local has the original
    // dot marker; cloud has a newer slash from another device. Old
    // INSERT OR IGNORE silently dropped the cloud row, leaving local
    // forever stuck on dot.
    const boardId = 'board-1';
    const taskId = 'task-1';
    const columnId = 'col-1';
    const markerId = 'marker-1';
    final localTs = DateTime.utc(2026, 4, 26, 20, 20, 45);
    final cloudTs = DateTime.utc(2026, 4, 27, 13, 57, 12);

    await seedBoardWithMarker(
      boardId: boardId,
      taskId: taskId,
      columnId: columnId,
      markerId: markerId,
      symbol: 'dot',
      markerUpdatedAt: localTs,
    );

    await applier.apply([
      change(
        table: 'markers',
        data: {
          'id': markerId,
          'task_id': taskId,
          'column_id': columnId,
          'board_id': boardId,
          'symbol': 'slash',
          'updated_at': cloudTs.toIso8601String(),
        },
      ),
    ]);

    final m = await (db.select(
      db.markers,
    )..where((m) => m.id.equals(markerId))).getSingle();
    expect(
      m.symbol,
      'slash',
      reason: 'cloud has newer updated_at, must overwrite local',
    );
    expect(m.updatedAt.toUtc(), cloudTs);
  });

  test('cloud-older marker is IGNORED (local has unsynced edit)', () async {
    // Reverse case: local has a fresher write than cloud. LWW keeps
    // local; the eventual push will propagate it to the server.
    const boardId = 'board-1';
    const taskId = 'task-1';
    const columnId = 'col-1';
    const markerId = 'marker-1';
    final localTs = DateTime.utc(2026, 4, 27, 14, 0);
    final cloudTs = DateTime.utc(2026, 4, 27, 13, 0);

    await seedBoardWithMarker(
      boardId: boardId,
      taskId: taskId,
      columnId: columnId,
      markerId: markerId,
      symbol: 'x',
      markerUpdatedAt: localTs,
    );

    await applier.apply([
      change(
        table: 'markers',
        data: {
          'id': markerId,
          'task_id': taskId,
          'column_id': columnId,
          'board_id': boardId,
          'symbol': 'dot',
          'updated_at': cloudTs.toIso8601String(),
        },
      ),
    ]);

    final m = await (db.select(
      db.markers,
    )..where((m) => m.id.equals(markerId))).getSingle();
    expect(m.symbol, 'x', reason: 'local is newer, cloud must be skipped');
    expect(m.updatedAt.toUtc(), localTs);
  });

  test('absent local row gets INSERTed', () async {
    const boardId = 'board-1';
    const taskId = 'task-1';
    const columnId = 'col-1';
    const markerId = 'marker-new';

    // Same setup as above but without the marker.
    await db
        .into(db.boards)
        .insert(
          BoardsCompanion.insert(
            id: boardId,
            name: 'Test',
            type: 'weekly',
            createdAt: DateTime.utc(2026, 4, 20),
            updatedAt: DateTime.utc(2026, 4, 20),
          ),
        );
    await db
        .into(db.boardColumns)
        .insert(
          BoardColumnsCompanion.insert(
            id: columnId,
            boardId: boardId,
            label: 'M',
            position: 0,
          ),
        );
    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            id: taskId,
            boardId: boardId,
            title: 't',
            position: 0,
            createdAt: DateTime.utc(2026, 4, 20),
          ),
        );

    await applier.apply([
      change(
        table: 'markers',
        data: {
          'id': markerId,
          'task_id': taskId,
          'column_id': columnId,
          'board_id': boardId,
          'symbol': 'slash',
          'updated_at': DateTime.utc(2026, 4, 27).toIso8601String(),
        },
      ),
    ]);

    final all = await db.select(db.markers).get();
    expect(all, hasLength(1));
    expect(all.single.id, markerId);
    expect(all.single.symbol, 'slash');
  });

  test('deleted=true removes the local row', () async {
    const boardId = 'board-1';
    const taskId = 'task-1';
    const columnId = 'col-1';
    const markerId = 'marker-1';
    await seedBoardWithMarker(
      boardId: boardId,
      taskId: taskId,
      columnId: columnId,
      markerId: markerId,
      symbol: 'x',
      markerUpdatedAt: DateTime.utc(2026, 4, 26),
    );

    await applier.apply([
      change(table: 'markers', deleted: true, data: {'id': markerId}),
    ]);

    final remaining = await db.select(db.markers).get();
    expect(remaining, isEmpty);
  });

  test('apply wakes Drift watch streams (UI refresh)', () async {
    // Regression: customStatement bypasses Drift's change tracker.
    // RemoteChangeApplier must call notifyUpdates so watch() emits.
    const boardId = 'board-1';
    const taskId = 'task-1';
    const columnId = 'col-1';
    const markerId = 'marker-1';
    await seedBoardWithMarker(
      boardId: boardId,
      taskId: taskId,
      columnId: columnId,
      markerId: markerId,
      symbol: 'dot',
      markerUpdatedAt: DateTime.utc(2026, 4, 26),
    );

    final symbols = <String>[];
    final sub = (db.select(db.markers)..where((m) => m.id.equals(markerId)))
        .watchSingle()
        .listen((row) => symbols.add(row.symbol));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(symbols.last, 'dot');

    await applier.apply([
      change(
        table: 'markers',
        data: {
          'id': markerId,
          'task_id': taskId,
          'column_id': columnId,
          'board_id': boardId,
          'symbol': 'slash',
          'updated_at': DateTime.utc(2026, 4, 27).toIso8601String(),
        },
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 5));

    expect(
      symbols.last,
      'slash',
      reason: 'apply must call notifyUpdates so the UI rebuilds',
    );
    await sub.cancel();
  });

  group('#85 — series-instance dedup on pull', () {
    Future<void> seedSeriesTaskWithChildren({
      required String boardId,
      required String taskId,
      required String seriesId,
      required String markerId,
      required String subtaskId,
      required String columnId,
      required String tagId,
    }) async {
      await db
          .into(db.boards)
          .insert(
            BoardsCompanion.insert(
              id: boardId,
              name: 'wk',
              type: 'weekly',
              createdAt: DateTime.utc(2026, 5, 18),
              updatedAt: DateTime.utc(2026, 5, 18),
              weekStart: Value(DateTime.utc(2026, 5, 18)),
            ),
          );
      await db
          .into(db.boardColumns)
          .insert(
            BoardColumnsCompanion.insert(
              id: columnId,
              boardId: boardId,
              label: 'M',
              position: 0,
              type: const Value('date'),
            ),
          );
      await db
          .into(db.tasks)
          .insert(
            TasksCompanion.insert(
              id: taskId,
              boardId: boardId,
              title: 'Take out trash',
              position: 0,
              createdAt: DateTime.utc(2026, 5, 18, 7),
              seriesId: Value(seriesId),
            ),
          );
      await db
          .into(db.markers)
          .insert(
            MarkersCompanion.insert(
              id: markerId,
              taskId: taskId,
              columnId: columnId,
              boardId: boardId,
              symbol: 'dot',
              updatedAt: DateTime.utc(2026, 5, 18, 7),
            ),
          );
      await db
          .into(db.subtasks)
          .insert(
            SubtasksCompanion.insert(
              id: subtaskId,
              taskId: taskId,
              title: 'bins to curb',
              done: const Value(false),
              position: 0,
              createdAt: DateTime.utc(2026, 5, 18, 7),
              updatedAt: DateTime.utc(2026, 5, 18, 7),
            ),
          );
      await db
          .into(db.tags)
          .insert(
            TagsCompanion.insert(
              id: tagId,
              name: 'Home',
              color: 0,
              position: 0,
              createdAt: DateTime.utc(2026, 5, 18, 7),
            ),
          );
      await db
          .into(db.taskTags)
          .insert(
            TaskTagsCompanion.insert(taskId: taskId, tagId: tagId, slot: 0),
          );
    }

    test('pulled canonical task replaces local stale task with the '
        'same (series_id, board_id), re-FK-ing its children', () async {
      // The race this closes: device B locally materialized series S
      // for week-of-2026-05-18 as task T_B before pulling. The server
      // accepted device A's earlier push of task T_A first; B's push
      // got redirected to T_A via the natural-key fallback (#85). On
      // B's pull it now receives T_A. Without local reconciliation, B
      // ends up with both T_A AND T_B locally — the user sees two
      // identical rows.
      //
      // Reconcile: when applying a task whose `(series_id, board_id)`
      // matches a different local uuid, treat the local row as stale.
      // Re-FK its markers/subtasks/notes/tags to the cloud's uuid,
      // tombstone the local row, then proceed with the insert.
      const boardId = 'board-week-may-18';
      const seriesId = 'series-trash';
      const localTaskId = 'local-T_B';
      const cloudTaskId = 'cloud-T_A';

      await seedSeriesTaskWithChildren(
        boardId: boardId,
        taskId: localTaskId,
        seriesId: seriesId,
        markerId: 'marker-local',
        subtaskId: 'subtask-local',
        columnId: 'col-mon',
        tagId: 'tag-home',
      );

      await applier.apply([
        change(
          table: 'tasks',
          data: {
            'id': cloudTaskId,
            'board_id': boardId,
            'title': 'Take out trash',
            'description': '',
            'state': 'open',
            'priority': 0,
            'position': 0,
            'created_at': '2026-05-18T06:00:00+00:00',
            'updated_at': '2026-05-18T08:00:00+00:00',
            'is_event': false,
            'series_id': seriesId,
          },
        ),
      ]);

      // Exactly one task survives — the canonical from cloud.
      final tasks = await db.select(db.tasks).get();
      expect(
        tasks.map((t) => t.id).toList(),
        [cloudTaskId],
        reason:
            'local stale duplicate must be replaced by the '
            'cloud canonical',
      );

      // Marker was re-FK'd to the cloud uuid (children migrate, not
      // get destroyed).
      final markers = await db.select(db.markers).get();
      expect(markers, hasLength(1));
      expect(
        markers.first.taskId,
        cloudTaskId,
        reason: 'children must follow the task to its new uuid',
      );

      // Subtask too.
      final subs = await db.select(db.subtasks).get();
      expect(subs, hasLength(1));
      expect(subs.first.taskId, cloudTaskId);

      // task_tags junction too.
      final tts = await db.select(db.taskTags).get();
      expect(tts, hasLength(1));
      expect(tts.first.taskId, cloudTaskId);
    });

    test('pulled task with NO local natural-key collision inserts '
        'normally — non-series tasks never trigger the dedup', () async {
      // Regression: the dedup MUST NOT fire on plain (non-series)
      // tasks just because they share a board_id with the incoming
      // row. Otherwise every regular task on a board would collapse
      // into one.
      const boardId = 'board-1';
      await db
          .into(db.boards)
          .insert(
            BoardsCompanion.insert(
              id: boardId,
              name: 't',
              type: 'weekly',
              createdAt: DateTime.utc(2026, 5, 18),
              updatedAt: DateTime.utc(2026, 5, 18),
            ),
          );
      await db
          .into(db.tasks)
          .insert(
            TasksCompanion.insert(
              id: 'plain-A',
              boardId: boardId,
              title: 'A',
              position: 0,
              createdAt: DateTime.utc(2026, 5, 18),
            ),
          );

      await applier.apply([
        change(
          table: 'tasks',
          data: {
            'id': 'plain-B',
            'board_id': boardId,
            'title': 'B',
            'description': '',
            'state': 'open',
            'priority': 0,
            'position': 1,
            'created_at': '2026-05-18T08:00:00+00:00',
            'updated_at': '2026-05-18T08:00:00+00:00',
            'is_event': false,
            // No series_id — must NOT trigger dedup.
          },
        ),
      ]);

      final tasks = await db.select(db.tasks).get();
      expect(
        tasks.map((t) => t.id).toSet(),
        {'plain-A', 'plain-B'},
        reason:
            'two non-series tasks on the same board must both '
            'survive — dedup only applies when series_id is set',
      );
    });

    test('pulled task matching the same local uuid is a normal '
        'update — no dedup kicks in', () async {
      // Sanity: when the cloud pushes back a task we already have
      // (same uuid), the existing LWW path handles it. No spurious
      // dedup, no children get re-FK'd.
      const boardId = 'board-1';
      const taskId = 'task-same';
      const seriesId = 'series-S';
      await seedSeriesTaskWithChildren(
        boardId: boardId,
        taskId: taskId,
        seriesId: seriesId,
        markerId: 'm1',
        subtaskId: 's1',
        columnId: 'c1',
        tagId: 'g1',
      );

      await applier.apply([
        change(
          table: 'tasks',
          data: {
            'id': taskId, // same uuid
            'board_id': boardId,
            'title': 'Renamed by cloud',
            'description': '',
            'state': 'open',
            'priority': 0,
            'position': 0,
            'created_at': '2026-05-18T07:00:00+00:00',
            'updated_at': '2026-05-18T09:00:00+00:00',
            'is_event': false,
            'series_id': seriesId,
          },
        ),
      ]);

      final tasks = await db.select(db.tasks).get();
      expect(tasks, hasLength(1));
      expect(tasks.first.id, taskId);
      expect(tasks.first.title, 'Renamed by cloud');
    });
  });

  test('junction tables (task_tags) overwrite slot from cloud', () async {
    // Junction tables have no per-row timestamp; the cloud wins
    // unconditionally. Without the fix, INSERT OR IGNORE would have
    // dropped cloud's slot change.
    const taskId = 'task-1';
    const tagId = 'tag-1';
    const boardId = 'board-1';

    await db
        .into(db.boards)
        .insert(
          BoardsCompanion.insert(
            id: boardId,
            name: 't',
            type: 'weekly',
            createdAt: DateTime.utc(2026, 4, 20),
            updatedAt: DateTime.utc(2026, 4, 20),
          ),
        );
    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            id: taskId,
            boardId: boardId,
            title: 't',
            position: 0,
            createdAt: DateTime.utc(2026, 4, 20),
          ),
        );
    await db
        .into(db.tags)
        .insert(
          TagsCompanion.insert(
            id: tagId,
            name: 'Home',
            color: 0,
            position: 0,
            createdAt: DateTime.utc(2026, 4, 20),
          ),
        );
    await db
        .into(db.taskTags)
        .insert(
          TaskTagsCompanion.insert(taskId: taskId, tagId: tagId, slot: 0),
        );

    await applier.apply([
      change(
        table: 'task_tags',
        data: {'task_id': taskId, 'tag_id': tagId, 'slot': 2},
      ),
    ]);

    final row =
        await (db.select(
              db.taskTags,
            )..where((tt) => tt.taskId.equals(taskId) & tt.tagId.equals(tagId)))
            .getSingle();
    expect(
      row.slot,
      2,
      reason: 'junction tables should always take cloud slot',
    );
  });
}
