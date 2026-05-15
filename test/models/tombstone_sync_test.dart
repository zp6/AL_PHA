import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'package:planyr/features/sync/data/change_tracker.dart';
import 'package:planyr/features/sync/data/tombstone_repository.dart';
import 'package:planyr/features/tag/data/tag_repository.dart';
import 'package:planyr/features/tag/domain/tag.dart';
import 'package:planyr/shared/database.dart';

void main() {
  late PlanyrDatabase db;
  late TombstoneRepository tombstones;
  late TagRepository tags;
  late ChangeTracker tracker;
  const uuid = Uuid();

  setUp(() {
    db = PlanyrDatabase.forTesting(NativeDatabase.memory());
    tombstones = TombstoneRepository(db);
    tags = TagRepository(db, tombstones);
    tracker = ChangeTracker(db, tombstones);
  });

  tearDown(() async {
    await db.close();
  });

  test('deleting a tag emits a deleted=true SyncChange on next push', () async {
    // Regression: hard-delete leaves nothing for the timestamp scan
    // to find, so without tombstones the cloud kept the row and it
    // came back on the next pull (e.g. after reinstall + sign-in).
    final tag = Tag(
      id: uuid.v4(),
      name: 'test',
      color: 0xFF000000,
      position: 0,
      createdAt: DateTime.utc(2026, 4, 26),
    );
    await tags.create(tag);

    // Sync horizon: AFTER creation, BEFORE delete.
    final since = DateTime.utc(2026, 4, 26, 12);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await tags.delete(tag.id);

    final changes = await tracker.getChangesSince(since);
    final tagDeletes = changes
        .where((c) => c.table == 'tags' && c.deleted)
        .toList();
    expect(tagDeletes, hasLength(1));
    expect(tagDeletes.single.id, tag.id);
    expect(tagDeletes.single.data['id'], tag.id);
  });

  test('deleting a tag tombstones every task_tag assignment', () async {
    // The cloud cascade isn't automatic — task_tag rows linger after
    // a tag delete unless we explicitly tombstone them.
    final tag = Tag(
      id: 'tag-1',
      name: 'home',
      color: 0xFF000000,
      position: 0,
      createdAt: DateTime.utc(2026, 4, 26),
    );
    await tags.create(tag);
    // Two tasks both tagged with `home`.
    await db.customStatement(
      'INSERT INTO tasks (id, board_id, title, position, created_at, '
      'state, priority, is_event) VALUES '
      "('t1','b1','Task 1', 0, ?, 'open', 0, 0),"
      "('t2','b1','Task 2', 1, ?, 'open', 0, 0)",
      [
        DateTime.utc(2026, 4, 26).millisecondsSinceEpoch ~/ 1000,
        DateTime.utc(2026, 4, 26).millisecondsSinceEpoch ~/ 1000,
      ],
    );
    await db.customStatement(
      'INSERT INTO task_tags (task_id, tag_id, slot) VALUES '
      "('t1','tag-1',0), ('t2','tag-1',0)",
    );

    await tags.delete('tag-1');

    final changes = await tracker.getChangesSince(null);
    final taskTagDeletes = changes
        .where((c) => c.table == 'task_tags' && c.deleted)
        .toList();
    expect(taskTagDeletes, hasLength(2));
    final keys = taskTagDeletes.map((c) => c.id).toSet();
    expect(keys, {'t1:tag-1', 't2:tag-1'});

    // The data payload includes the composite parts the server expects.
    final first = taskTagDeletes.first;
    expect(first.data['task_id'], anyOf('t1', 't2'));
    expect(first.data['tag_id'], 'tag-1');
  });

  test('tombstones older than `since` are not re-emitted', () async {
    // After a successful sync the cursor advances past the tombstone;
    // the next getChangesSince(newCursor) shouldn't drag it back.
    final tag = Tag(
      id: 'gone',
      name: 'old',
      color: 0,
      position: 0,
      createdAt: DateTime.utc(2026, 4, 26),
    );
    await tags.create(tag);
    await tags.delete('gone');

    final firstPush = await tracker.getChangesSince(null);
    expect(firstPush.where((c) => c.deleted), hasLength(1));

    // Simulate "we just synced" — bump cursor past the tombstone.
    final cursor = DateTime.now().toUtc().add(const Duration(seconds: 1));
    final secondPush = await tracker.getChangesSince(cursor);
    expect(secondPush.where((c) => c.deleted), isEmpty);
  });
}
