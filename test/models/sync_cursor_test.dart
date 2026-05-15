import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/auth/data/auth_repository.dart';
import 'package:planyr/features/auth/domain/auth_state.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/board/domain/board.dart';
import 'package:planyr/features/board/domain/board_type.dart';
import 'package:planyr/features/column/domain/board_column.dart';
import 'package:planyr/features/column/domain/weekly_columns.dart';
import 'package:planyr/features/sync/data/change_tracker.dart';
import 'package:planyr/features/sync/data/sync_api_client.dart';
import 'package:planyr/features/sync/data/sync_meta_repository.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';
import 'package:planyr/features/task/domain/task.dart';
import 'package:planyr/shared/database.dart';
import 'package:planyr/shared/providers.dart';
import 'package:planyr/shared/week_utils.dart';

/// Regression for #81 — clock-skew / cursor-advance silently loses
/// local edits.
///
/// **The bug.** Sync stores a single cursor (`last_sync_time`) set to
/// the server's `serverTime` at the end of each cycle. Two layers of
/// trouble compound:
///
/// 1. **Boundary second.** Drift stores DateTime as integer epoch
///    seconds. `ChangeTracker.getChangesSince(cursor)` filters
///    `updated_at > cursor_seconds` (exclusive). A row written in the
///    exact second the cursor advances to never appears in any future
///    scan — it is permanently stranded.
///
/// 2. **In-flight writes.** Between `getChangesSince` and
///    `setLastSyncTime(serverTime)`, the user can write a marker.
///    `serverTime` is later than the marker's local `updated_at`, so
///    next sync's filter `> serverTime` skips it forever.
///
/// **Real-world impact.** Dogfooding 2026-05-13: marker
/// `f163ea2c` for task `DoD:PDX CfP PR` was written on macOS at
/// 00:24:15 UTC, never appeared in any push payload in CloudWatch,
/// and never synced to the Android device. Manually bumping its
/// `updated_at` to NOW released it on the next sync cycle.
///
/// **The fix.** Split the cursor into two:
///   - `last_local_pushed_at` — device time, used for the local push
///     filter. Set to a value captured BEFORE `getChangesSince` runs,
///     minus a small safety margin (5s) to tolerate second-rounding
///     and in-flight writes.
///   - `last_remote_pulled_at` — server time, used for the pull
///     request's `since` parameter.
///
/// LWW on the server absorbs any duplicate pushes the safety overlap
/// produces — there is no correctness cost, only a tiny bandwidth
/// cost.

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
  /// Server time to return from each push / pull call. Tests set
  /// this explicitly so the cursor advance is deterministic.
  DateTime serverTime = DateTime.utc(2026, 5, 13, 0, 24, 15);

  /// Captured push payloads — tests assert against these to verify
  /// what local changes actually made it onto the wire.
  final List<List<SyncChange>> pushedBatches = [];

  /// `since` value passed to each pull call.
  final List<String?> pullSinces = [];

  @override
  Future<({int accepted, int rejected, String serverTime})> push({
    required String accessToken,
    required String deviceId,
    required List<SyncChange> changes,
  }) async {
    pushedBatches.add(List<SyncChange>.from(changes));
    return (
      accepted: changes.length,
      rejected: 0,
      serverTime: serverTime.toIso8601String(),
    );
  }

  @override
  Future<({List<Map<String, dynamic>> changes, String serverTime})> pull({
    required String accessToken,
    required String deviceId,
    String? since,
  }) async {
    pullSinces.add(since);
    return (
      changes: <Map<String, dynamic>>[],
      serverTime: serverTime.toIso8601String(),
    );
  }
}

void main() {
  const uuid = Uuid();

  Future<
    ({ProviderContainer container, _FakeSyncApiClient api, PlanyrDatabase db})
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
    return (container: container, api: fakeApi, db: db);
  }

  Future<String> seedBoardWithColumns(
    ProviderContainer container,
    DateTime weekStart,
  ) async {
    final boardRepo = container.read(boardRepositoryProvider);
    final colRepo = container.read(columnRepositoryProvider);
    final boardId = uuid.v4();
    final now = DateTime.utc(2026, 5, 10);

    await boardRepo.create(
      Board(
        id: boardId,
        name: weekBoardName(weekStart),
        type: BoardType.weekly,
        weekStart: weekStart,
        createdAt: now,
        updatedAt: now,
      ),
    );

    for (final col in weeklyColumnDefs()) {
      await colRepo.create(
        BoardColumn(
          id: uuid.v4(),
          boardId: boardId,
          label: col.label,
          position: col.position,
          type: col.type,
        ),
      );
    }
    return boardId;
  }

  /// Forces a marker row's `updated_at` to a precise epoch-second
  /// value, bypassing the repository helper that stamps `NOW()`.
  Future<void> insertMarkerAt({
    required PlanyrDatabase db,
    required String taskId,
    required String columnId,
    required String boardId,
    required String symbol,
    required DateTime updatedAt,
  }) async {
    await db.customStatement(
      'INSERT INTO markers (id, task_id, column_id, board_id, '
      'symbol, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
      [
        uuid.v4(),
        taskId,
        columnId,
        boardId,
        symbol,
        updatedAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      ],
    );
  }

  group('#81 — cursor advance must not strand local writes', () {
    test('marker with updated_at == cursor (same second) is still pushed '
        'on the next sync', () async {
      final ctx = await setupContainer();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.close();
      });

      // Seed a board + task. Stamp the boundary timestamp far enough
      // in the past that the create-stamp on the task itself doesn't
      // race the assertion.
      final boundary = DateTime.utc(2026, 5, 13, 0, 24, 15);
      final boardId = await seedBoardWithColumns(
        ctx.container,
        DateTime.utc(2026, 5, 11),
      );
      final taskRepo = ctx.container.read(taskRepositoryProvider);
      final taskId = uuid.v4();
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'DoD:PDX CfP PR',
          position: 0,
          createdAt: DateTime.utc(2026, 5, 10),
        ),
      );

      final colRepo = ctx.container.read(columnRepositoryProvider);
      final cols = await colRepo.getByBoard(boardId);
      final wedColumn = cols.firstWhere((c) => c.label.startsWith('W'));

      // Pre-seed the cursor at exactly the boundary second. This
      // models a previous sync cycle that ended with serverTime = T.
      final meta = ctx.container.read(syncMetaRepositoryProvider);
      await meta.setLastSyncTime(boundary);

      // Now insert a marker whose updated_at is the same second as
      // the cursor. In real life this is the marker the user just
      // tapped while sync was finishing.
      await insertMarkerAt(
        db: ctx.db,
        taskId: taskId,
        columnId: wedColumn.id,
        boardId: boardId,
        symbol: 'dot',
        updatedAt: boundary,
      );

      // Trigger another sync. The fix should pick this marker up;
      // pre-fix it is permanently stranded.
      ctx.api.serverTime = boundary.add(const Duration(seconds: 30));
      await ctx.container.read(syncProvider.notifier).syncNow();

      final markerPushes = ctx.api.pushedBatches
          .expand((batch) => batch)
          .where((c) => c.table == 'markers' && c.id != taskId)
          .toList();

      expect(
        markerPushes,
        isNotEmpty,
        reason:
            'A marker created in the same second the cursor '
            'advanced to must NOT be stranded. The push payload of '
            'the very next sync cycle must include it (#81).',
      );
    });

    test('marker written between getChangesSince and cursor-advance '
        'is not stranded', () async {
      // Reproduces the in-flight-write race: the user taps a marker
      // AFTER ChangeTracker scans local rows but BEFORE the cursor
      // is bumped to the server's reply time. The fix captures
      // tPreGet BEFORE the scan and uses that (minus a margin) as
      // the new local cursor, so the in-flight marker is on the
      // unsynced side of the cursor next time.
      final ctx = await setupContainer();
      addTearDown(() async {
        ctx.container.dispose();
        await ctx.db.close();
      });

      final boardId = await seedBoardWithColumns(
        ctx.container,
        DateTime.utc(2026, 5, 11),
      );
      final taskRepo = ctx.container.read(taskRepositoryProvider);
      final taskId = uuid.v4();
      await taskRepo.create(
        Task(
          id: taskId,
          boardId: boardId,
          title: 'Race task',
          position: 0,
          createdAt: DateTime.utc(2026, 5, 10),
        ),
      );

      // First sync: drains the seed task push, advances cursor to
      // serverTime = T_server.
      final tServer = DateTime.now().toUtc();
      ctx.api.serverTime = tServer;
      await ctx.container.read(syncProvider.notifier).syncNow();
      ctx.api.pushedBatches.clear();

      // Now write a marker whose updated_at is BEFORE the cursor
      // the previous sync just stored. With unsynced clocks this is
      // a routine occurrence: device clock is a couple seconds
      // behind the server.
      final colRepo = ctx.container.read(columnRepositoryProvider);
      final cols = await colRepo.getByBoard(boardId);
      final mondayCol = cols.firstWhere((c) => c.label.startsWith('M'));

      await insertMarkerAt(
        db: ctx.db,
        taskId: taskId,
        columnId: mondayCol.id,
        boardId: boardId,
        symbol: 'dot',
        updatedAt: tServer.subtract(const Duration(seconds: 1)),
      );

      // Next sync should still push this marker.
      ctx.api.serverTime = tServer.add(const Duration(seconds: 30));
      await ctx.container.read(syncProvider.notifier).syncNow();

      final markerPushes = ctx.api.pushedBatches
          .expand((batch) => batch)
          .where((c) => c.table == 'markers')
          .toList();

      expect(
        markerPushes,
        isNotEmpty,
        reason:
            'A marker whose local updated_at is slightly behind '
            'the previously-stored server cursor (typical clock '
            'skew) must still push. Otherwise every device with a '
            'lagging clock silently loses every edit it makes (#81).',
      );
    });
  });

  group('#81 — SyncMetaRepository split cursors', () {
    test('local push cursor and remote pull cursor are stored '
        'and retrieved independently', () async {
      final db = PlanyrDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final meta = SyncMetaRepository(db);

      // Initially both are null.
      expect(await meta.getLastLocalPushedAt(), isNull);
      expect(await meta.getLastRemotePulledAt(), isNull);

      final tLocal = DateTime.utc(2026, 5, 13, 12, 0, 0);
      final tRemote = DateTime.utc(2026, 5, 13, 12, 0, 5);

      await meta.setLastLocalPushedAt(tLocal);
      await meta.setLastRemotePulledAt(tRemote);

      expect(await meta.getLastLocalPushedAt(), tLocal);
      expect(await meta.getLastRemotePulledAt(), tRemote);
    });

    test('first-run after upgrade falls back to legacy '
        'last_sync_time for both cursors', () async {
      // Existing devices have only `last_sync_time` set. The split
      // cursors must seed from that value on first read so the
      // upgrade is invisible — no full re-push, no full re-pull.
      final db = PlanyrDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final meta = SyncMetaRepository(db);

      final legacy = DateTime.utc(2026, 5, 10, 8, 0, 0);
      await meta.setLastSyncTime(legacy);

      expect(
        await meta.getLastLocalPushedAt(),
        legacy,
        reason:
            'falls back to legacy cursor when split cursor is '
            'unset, so an upgrade does not re-push the world',
      );
      expect(
        await meta.getLastRemotePulledAt(),
        legacy,
        reason:
            'falls back to legacy cursor when split cursor is '
            'unset, so an upgrade does not re-pull the world',
      );
    });
  });
}
