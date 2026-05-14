"""Unit tests for sync_push.py — focused on the SAVEPOINT fix and
the natural-key fallback for markers (issue #59).

Run from the lambda/ directory:

    PYTHONPATH=. python3 -m pytest tests/test_sync_push.py -v

Or via unittest discovery:

    PYTHONPATH=. python3 -m unittest discover tests -v
"""

import sys
import unittest
from contextlib import contextmanager
from unittest.mock import MagicMock, patch

# psycopg2.sql is real here — we want SQL composition to actually
# render so the assertions on calls aren't just mock-vs-mock.
from psycopg2 import sql

# Make the lambda package importable when running from this dir.
sys.path.insert(0, "..")

import sync_push  # noqa: E402
from shared import db  # noqa: E402


class SavepointTests(unittest.TestCase):
    """db.savepoint() must isolate row failures from the surrounding
    transaction — RELEASE on success, ROLLBACK TO on exception, and
    NEVER discard the outer transaction."""

    def setUp(self):
        self.executed = []  # captures (rendered_sql, params)
        self._exec_patch = patch.object(db, "execute", self._fake_execute)
        self._exec_patch.start()
        self.addCleanup(self._exec_patch.stop)
        # Reset the module-level flag in case a previous test left
        # it set after an unhandled exception.
        db._in_savepoint = False

    def _fake_execute(self, query, params=None):
        # Capture the Composed SQL itself; tests assert on its
        # `seq` attribute which holds the SQL string fragments.
        # This avoids needing a real psycopg2 connection just to
        # render Identifiers.
        self.executed.append((query, params))
        return []

    def _command_for(self, idx):
        """Pull the leading SQL keyword(s) out of a captured query."""
        query, _ = self.executed[idx]
        if isinstance(query, sql.Composed):
            first = query.seq[0]
            return first.string if isinstance(first, sql.SQL) else str(first)
        return str(query)

    def test_release_on_success(self):
        with db.savepoint("sp_0"):
            pass
        self.assertEqual(len(self.executed), 2)
        self.assertEqual(self._command_for(0), "SAVEPOINT ")
        self.assertEqual(self._command_for(1), "RELEASE SAVEPOINT ")
        self.assertFalse(db._in_savepoint,
                         "_in_savepoint must be cleared after a normal exit")

    def test_rollback_on_exception(self):
        with self.assertRaises(RuntimeError):
            with db.savepoint("sp_1"):
                raise RuntimeError("simulated row failure")
        self.assertEqual(len(self.executed), 2)
        self.assertEqual(self._command_for(0), "SAVEPOINT ")
        self.assertEqual(self._command_for(1), "ROLLBACK TO SAVEPOINT ")
        self.assertFalse(db._in_savepoint,
                         "_in_savepoint must be cleared even when the "
                         "block raises — otherwise the next get_connection "
                         "skips its safety rollback forever")

    def test_in_savepoint_flag_set_during_block(self):
        observed = []

        def capture(query, params=None):
            observed.append(db._in_savepoint)
            return []

        with patch.object(db, "execute", capture):
            with db.savepoint("sp_2"):
                # Simulate a query inside the block. The auto-rollback
                # in get_connection() must be suppressed here, otherwise
                # an INERROR-state row failure would discard the whole
                # transaction.
                db.execute("SELECT 1")
            # After block: flag is reset.
        # The first call is SAVEPOINT itself (flag still False
        # because we set it AFTER execute returns), then the inner
        # SELECT (True), then RELEASE (still True).
        self.assertEqual(observed, [False, True, True])


class UpsertNaturalKeyTests(unittest.TestCase):
    """`_upsert_row` must look up by natural key when the incoming
    uuid doesn't match a server row, so two devices' independent
    uuids for the same logical cell don't trip the (task_id,
    column_id) UNIQUE constraint."""

    def test_marker_with_existing_natural_key_routes_to_update(self):
        # Server has marker id=cloud_id for (taskA, colB).
        # Client pushes id=client_id for the same (taskA, colB).
        # Expected: lookup by client_id misses; natural-key lookup
        # hits cloud_id; UPDATE the cloud row in place (do NOT
        # INSERT, which would have tripped the UNIQUE constraint).
        captured = {}

        def fake_execute_one(query, params=None):
            calls = captured.setdefault("selects", [])
            calls.append(params)
            # First call: parent-deleted-at check on `boards` (#45
            # guard); the marker's parent board is alive.
            if len(calls) == 1:
                return {"deleted_at": None}
            # Second call: lookup by id (`id = client_id`) — miss.
            if len(calls) == 2:
                return None
            # Third call: lookup by natural key (`task_id = ?
            # AND column_id = ?`) — hit, server has cloud_id with
            # an older timestamp than the incoming.
            return {
                "row_id": "cloud_id",
                "ts": _datetime("2026-05-01T00:00:00+00:00"),
                "deleted_at": None,
            }

        update_calls = []

        def fake_update(table, id_col, row_id, data, user_id, client_table):
            update_calls.append((table, id_col, row_id))
            return True

        insert_calls = []

        def fake_insert(*a, **kw):
            insert_calls.append(a)
            return True

        with patch.object(sync_push, "execute_one",
                          side_effect=fake_execute_one), \
             patch.object(sync_push, "_update_row", fake_update), \
             patch.object(sync_push, "_insert_row", fake_insert):
            ok = sync_push._upsert_row(
                table="markers",
                id_col="id",
                row_id="client_id",
                data={
                    "id": "client_id",
                    "task_id": "taskA",
                    "column_id": "colB",
                    "board_id": "boardZ",
                    "symbol": "dot",
                    "updated_at": 1777800000,
                },
                updated_at=_datetime("2026-05-02T00:00:00+00:00"),
                deleted=False,
                user_id=None,
                client_table="markers",
            )

        self.assertTrue(ok)
        self.assertEqual(insert_calls, [],
                         "Must NOT insert when natural key matches — "
                         "that's exactly what trips the UNIQUE constraint")
        self.assertEqual(len(update_calls), 1)
        # Critical: the update must target the CLOUD's id, not the
        # client's. Otherwise the WHERE clause matches nothing and
        # we silently no-op.
        self.assertEqual(update_calls[0][2], "cloud_id")

    def test_marker_with_no_existing_row_inserts(self):
        # Pure insert path — neither id nor natural key matches.
        with patch.object(sync_push, "execute_one", return_value=None), \
             patch.object(sync_push, "_insert_row",
                          return_value=True) as mock_insert, \
             patch.object(sync_push, "_update_row") as mock_update:
            ok = sync_push._upsert_row(
                table="markers",
                id_col="id",
                row_id="client_id",
                data={
                    "id": "client_id",
                    "task_id": "taskA",
                    "column_id": "colB",
                    "board_id": "boardZ",
                    "symbol": "dot",
                    "updated_at": 1777800000,
                },
                updated_at=_datetime("2026-05-02T00:00:00+00:00"),
                deleted=False,
                user_id=None,
                client_table="markers",
            )

        self.assertTrue(ok)
        mock_insert.assert_called_once()
        mock_update.assert_not_called()


class SeriesTaskNaturalKeyTests(unittest.TestCase):
    """Two devices materializing the same recurring series for the
    same week each mint a different task uuid. Without a server-side
    natural-key guard on `(series_id, board_id)`, both inserts land
    and the user sees two identical rows on the same board (#85).

    The fix: extend `_NATURAL_KEY` for tasks. The existing
    `all(v is not None ...)` guard in `_upsert_row` means non-series
    tasks (where `series_id` is None) bypass the lookup unchanged.
    """

    def test_series_task_with_existing_natural_key_routes_to_update(self):
        # Server has task id=cloud_task_id for (series_S, board_B).
        # Client pushes id=client_task_id with the same series_id and
        # board_id. Expected: id-lookup misses; (series_id, board_id)
        # natural-key lookup hits cloud_task_id; UPDATE in place.
        captured_selects = []

        def fake_execute_one(query, params=None):
            captured_selects.append(params)
            # 1: parent-deleted-at check on `boards` — alive.
            if len(captured_selects) == 1:
                return {"deleted_at": None}
            # 2: lookup by id — miss.
            if len(captured_selects) == 2:
                return None
            # 3: natural-key lookup — hit.
            return {
                "row_id": "cloud_task_id",
                "ts": _datetime("2026-05-15T08:00:00+00:00"),
                "deleted_at": None,
            }

        update_calls = []
        insert_calls = []

        with patch.object(sync_push, "execute_one",
                          side_effect=fake_execute_one), \
             patch.object(
                 sync_push, "_update_row",
                 side_effect=lambda *a, **kw:
                     update_calls.append(a) or True), \
             patch.object(
                 sync_push, "_insert_row",
                 side_effect=lambda *a, **kw:
                     insert_calls.append(a) or True):
            ok = sync_push._upsert_row(
                table="tasks",
                id_col="id",
                row_id="client_task_id",
                data={
                    "id": "client_task_id",
                    "board_id": "board_B",
                    "title": "Take out trash",
                    "position": 0,
                    "series_id": "series_S",
                    "created_at": 1779168000,
                    "updated_at": 1779168000,
                },
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=False,
                user_id="u1",
                client_table="tasks",
            )

        self.assertTrue(ok)
        self.assertEqual(
            insert_calls, [],
            "must NOT insert a second task for the same "
            "(series_id, board_id) — that is exactly the cloud "
            "duplicate #85 closes",
        )
        self.assertEqual(len(update_calls), 1)
        # The update targets the cloud's uuid, not the client's.
        # Otherwise the WHERE clause matches nothing and we silently
        # no-op while the duplicate keeps existing.
        self.assertEqual(update_calls[0][2], "cloud_task_id")

    def test_non_series_task_does_not_use_natural_key_lookup(self):
        # A task without a series_id must NOT be matched by the
        # natural-key lookup — otherwise every regular task on a
        # board would collapse together because they all share
        # `board_id` and have `series_id` NULL.
        captured_selects = []

        def fake_execute_one(query, params=None):
            captured_selects.append(params)
            # 1: parent-deleted-at — alive.
            if len(captured_selects) == 1:
                return {"deleted_at": None}
            # 2: lookup by id — miss. There must be NO further calls.
            return None

        with patch.object(sync_push, "execute_one",
                          side_effect=fake_execute_one), \
             patch.object(sync_push, "_insert_row",
                          return_value=True) as mock_insert, \
             patch.object(sync_push, "_update_row") as mock_update:
            ok = sync_push._upsert_row(
                table="tasks",
                id_col="id",
                row_id="new_task_id",
                data={
                    "id": "new_task_id",
                    "board_id": "board_B",
                    "title": "Some regular task",
                    "position": 0,
                    # series_id intentionally absent (None).
                    "created_at": 1779168000,
                    "updated_at": 1779168000,
                },
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=False,
                user_id="u1",
                client_table="tasks",
            )

        self.assertTrue(ok)
        mock_insert.assert_called_once()
        mock_update.assert_not_called()
        # Only the parent-alive check and the id-lookup happened —
        # no natural-key SELECT.
        self.assertEqual(
            len(captured_selects), 2,
            "non-series task must skip the natural-key SELECT "
            "(else it would conflate all regular tasks on a board)",
        )

    def test_series_task_with_no_existing_row_inserts(self):
        # First device pushing a freshly-materialized series task:
        # neither uuid nor (series_id, board_id) hits server-side.
        # Goes through INSERT as normal.
        with patch.object(
            sync_push, "execute_one",
            side_effect=[
                {"deleted_at": None},  # parent alive
                None,                   # id-lookup miss
                None,                   # natural-key miss
            ],
        ), patch.object(
            sync_push, "_insert_row", return_value=True
        ) as mock_insert, patch.object(
            sync_push, "_update_row"
        ) as mock_update:
            ok = sync_push._upsert_row(
                table="tasks",
                id_col="id",
                row_id="first_task_id",
                data={
                    "id": "first_task_id",
                    "board_id": "board_B",
                    "title": "Take out trash",
                    "position": 0,
                    "series_id": "series_S",
                    "created_at": 1779168000,
                    "updated_at": 1779168000,
                },
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=False,
                user_id="u1",
                client_table="tasks",
            )

        self.assertTrue(ok)
        mock_insert.assert_called_once()
        mock_update.assert_not_called()


class JunctionTombstoneTests(unittest.TestCase):
    """`_upsert_junction` must persist tombstones even when no row
    exists server-side, and respect a newer tombstone against a
    racing add (#84). Otherwise a user's tag-remove intent can be
    silently dropped depending on push ordering.
    """

    def test_tombstone_for_nonexistent_row_is_persisted(self):
        # Repro: device B removes (X, T) before device A's add has
        # landed server-side. The tombstone arrives first; no row to
        # mark as deleted. Pre-fix, the function returned True with
        # no write — so when A's add lands later, nothing remembers
        # that the user removed the tag, and the row is alive again.
        executes = []

        def fake_execute(query, params=None):
            executes.append((query, params))
            return []

        # Parent (`tasks`) row exists and is alive — the parent-
        # deleted check bypasses for tombstones anyway, but be
        # explicit for realism.
        with patch.object(
            sync_push, "execute_one", return_value=None,
        ), patch.object(
            sync_push, "execute", fake_execute,
        ):
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={
                    "task_id": "X",
                    "tag_id": "T",
                    "slot": 0,
                },
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=True,
                user_id="u1",
            )

        self.assertTrue(ok)
        self.assertEqual(
            len(executes), 1,
            "must persist the tombstone — pre-fix this was zero",
        )
        # The persisted write must be an INSERT with deleted_at set,
        # not a no-op.
        query_text = str(executes[0][0])
        self.assertIn(
            "INSERT", query_text.upper(),
            "tombstone for a non-existent junction row must be "
            "INSERTed so a later concurrent add can compare against "
            "it (#84)",
        )

    def test_add_loses_to_newer_existing_tombstone(self):
        # Reverse of the bug: A's add arrives at the server AFTER
        # B's remove was already persisted. The existing row has
        # deleted_at = T_b. A's add has updated_at = T_a < T_b.
        # The add must be REJECTED — B's later remove wins.
        executes = []

        def fake_execute(query, params=None):
            executes.append((query, params))
            return []

        t_b = _datetime("2026-05-15T10:00:00+00:00")
        t_a = _datetime("2026-05-15T09:00:00+00:00")
        select_calls = []

        def fake_execute_one(query, params=None):
            select_calls.append(params)
            # 1: parent-deleted-at check on `tasks` (alive).
            if len(select_calls) == 1:
                return {"deleted_at": None}
            # 2: existing junction row (tombstoned at T_b).
            return {"deleted_at": t_b}

        with patch.object(
            sync_push, "execute_one", side_effect=fake_execute_one,
        ), patch.object(
            sync_push, "execute", fake_execute,
        ):
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={
                    "task_id": "X",
                    "tag_id": "T",
                    "slot": 0,
                },
                updated_at=t_a,
                deleted=False,
                user_id="u1",
            )

        self.assertFalse(
            ok,
            "add must lose to a newer existing tombstone — "
            "otherwise B's later remove is silently undone by A's "
            "earlier add (#84)",
        )
        self.assertEqual(
            executes, [],
            "no write should happen when the tombstone is newer",
        )

    def test_add_wins_against_older_existing_tombstone(self):
        # Re-add scenario: a row was tombstoned a week ago. The user
        # re-adds the tag now. The add wins — clears `deleted_at`
        # and writes the new slot. Same behavior as pre-fix when
        # the row existed; this test pins it down so the new
        # timestamp-compare branch above doesn't accidentally
        # reject this case too.
        executes = []

        def fake_execute(query, params=None):
            executes.append((query, params))
            return []

        old_tombstone = _datetime("2026-05-08T10:00:00+00:00")
        now_add = _datetime("2026-05-15T10:00:00+00:00")
        select_calls = []

        def fake_execute_one(query, params=None):
            select_calls.append(params)
            # 1: parent-deleted-at check on `tasks` (alive).
            if len(select_calls) == 1:
                return {"deleted_at": None}
            # 2: existing junction row (tombstoned a week ago).
            return {"deleted_at": old_tombstone}

        with patch.object(
            sync_push, "execute_one", side_effect=fake_execute_one,
        ), patch.object(
            sync_push, "execute", fake_execute,
        ):
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={
                    "task_id": "X",
                    "tag_id": "T",
                    "slot": 2,
                },
                updated_at=now_add,
                deleted=False,
                user_id="u1",
            )

        self.assertTrue(ok)
        self.assertEqual(len(executes), 1)
        query_text = str(executes[0][0])
        self.assertIn(
            "UPDATE", query_text.upper(),
            "re-add must UPDATE — un-tombstoning the row and "
            "applying the new slot",
        )

    def test_existing_alive_row_re_added_works_unchanged(self):
        # Regression: the most common path (existing alive row,
        # incoming add with new slot) must still UPDATE. This is
        # the existing behavior; pin it so the timestamp-compare
        # branch in the post-fix code doesn't break it.
        executes = []
        select_calls = []

        def fake_execute(query, params=None):
            executes.append((query, params))
            return []

        def fake_execute_one(query, params=None):
            select_calls.append(params)
            # 1: parent-deleted-at check on `tasks` (alive).
            if len(select_calls) == 1:
                return {"deleted_at": None}
            # 2: existing junction row (alive).
            return {"deleted_at": None}

        with patch.object(
            sync_push, "execute_one", side_effect=fake_execute_one,
        ), patch.object(
            sync_push, "execute", fake_execute,
        ):
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={"task_id": "X", "tag_id": "T", "slot": 3},
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=False,
                user_id="u1",
            )

        self.assertTrue(ok)
        self.assertEqual(len(executes), 1)
        self.assertIn("UPDATE", str(executes[0][0]).upper())

    def test_tombstone_on_alive_row_marks_deleted_unchanged(self):
        # Regression for the existing happy-path tombstone behavior:
        # a tombstone arriving against an alive row UPDATEs the row
        # to set deleted_at. Pin this so the new INSERT branch above
        # doesn't fire for the wrong case.
        executes = []

        def fake_execute(query, params=None):
            executes.append((query, params))
            return []

        with patch.object(
            sync_push, "execute_one",
            return_value={"deleted_at": None},  # alive
        ), patch.object(
            sync_push, "execute", fake_execute,
        ):
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={"task_id": "X", "tag_id": "T", "slot": 0},
                updated_at=_datetime("2026-05-15T10:00:00+00:00"),
                deleted=True,
                user_id="u1",
            )

        self.assertTrue(ok)
        self.assertEqual(len(executes), 1)
        self.assertIn("UPDATE", str(executes[0][0]).upper())


class ParentDeletedGuardTests(unittest.TestCase):
    """`sync_push` must refuse to upsert child rows whose server-
    side parent is soft-deleted (#45). Otherwise an out-of-date
    client keeps pushing children under a tombstoned parent and
    the cloud accumulates orphans.
    """

    def test_marker_under_soft_deleted_board_is_rejected(self):
        # Parent SELECT returns a row with deleted_at set.
        with patch.object(
            sync_push,
            "execute_one",
            return_value={"deleted_at": _datetime(
                "2026-05-04T12:00:00+00:00"
            )},
        ), patch.object(
            sync_push, "_insert_row"
        ) as mock_insert, patch.object(
            sync_push, "_update_row"
        ) as mock_update:
            ok = sync_push._upsert_row(
                table="markers",
                id_col="id",
                row_id="m1",
                data={
                    "id": "m1",
                    "task_id": "taskA",
                    "column_id": "colB",
                    "board_id": "soft-deleted-board",
                    "symbol": "dot",
                    "updated_at": 1777800000,
                },
                updated_at=_datetime("2026-05-04T13:00:00+00:00"),
                deleted=False,
                user_id=None,
                client_table="markers",
            )

        self.assertFalse(ok, "must reject when parent board is soft-deleted")
        mock_insert.assert_not_called()
        mock_update.assert_not_called()

    def test_soft_delete_of_child_under_soft_deleted_parent_is_allowed(self):
        # Even if the parent is soft-deleted, child tombstones must
        # still be accepted — they're how the client cleans up.
        # The lookup-by-id branch returns no existing row; the
        # delete path is a no-op upsert that returns True.
        with patch.object(
            sync_push, "execute_one", return_value=None
        ):
            ok = sync_push._upsert_row(
                table="markers",
                id_col="id",
                row_id="m1",
                data={
                    "id": "m1",
                    "board_id": "soft-deleted-board",
                },
                updated_at=_datetime("2026-05-04T13:00:00+00:00"),
                deleted=True,
                user_id=None,
                client_table="markers",
            )
        # A delete on a non-existent server row returns True (no-op,
        # nothing to soft-delete), but critically: did NOT consult
        # _parent_is_soft_deleted, so no rejection.
        self.assertTrue(ok)

    def test_task_under_live_board_is_accepted(self):
        # Sanity: a normal upsert against a live parent goes
        # through the existing logic. The first execute_one is the
        # parent-deleted-at lookup (returns deleted_at=None for
        # alive). Subsequent calls (existence-by-id, etc.) drive
        # the rest of the upsert; we mock _insert_row so the test
        # doesn't need a real DB.
        parent_alive = {"deleted_at": None}
        existing_lookup_misses = None  # row by id doesn't exist
        with patch.object(
            sync_push,
            "execute_one",
            side_effect=[parent_alive, existing_lookup_misses],
        ), patch.object(
            sync_push, "_insert_row", return_value=True
        ) as mock_insert:
            ok = sync_push._upsert_row(
                table="tasks",
                id_col="id",
                row_id="t1",
                data={
                    "id": "t1",
                    "board_id": "live-board",
                    "title": "test",
                    "position": 0,
                    "created_at": 1777800000,
                    "updated_at": 1777800000,
                },
                updated_at=_datetime("2026-05-04T13:00:00+00:00"),
                deleted=False,
                user_id="u1",
                client_table="tasks",
            )
        self.assertTrue(ok)
        mock_insert.assert_called_once()

    def test_task_tags_junction_under_soft_deleted_task_is_rejected(self):
        # Junction-table path (composite key, separate code).
        # _PARENT_REFS["task_tags"] = ("task_id", "tasks").
        with patch.object(
            sync_push,
            "execute_one",
            return_value={"deleted_at": _datetime(
                "2026-05-04T12:00:00+00:00"
            )},
        ), patch.object(
            sync_push, "execute"
        ) as mock_execute:
            ok = sync_push._upsert_junction(
                "task_tags", "task_id", "tag_id",
                data={
                    "task_id": "soft-deleted-task",
                    "tag_id": "tag-x",
                    "slot": 0,
                },
                updated_at=_datetime("2026-05-04T13:00:00+00:00"),
                deleted=False,
                user_id="u1",
            )
        self.assertFalse(ok)
        mock_execute.assert_not_called()


def _datetime(iso):
    from datetime import datetime
    return datetime.fromisoformat(iso)


if __name__ == "__main__":
    unittest.main()
