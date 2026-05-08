-- #80 — subtasks (checklist items belonging to a task).
--
-- Same shape as task_notes: child of tasks, soft-delete via
-- deleted_at, server-stamped synced_at for the change-detection
-- cursor (V003).

CREATE TABLE subtasks (
    id          UUID PRIMARY KEY,
    task_id     UUID NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    title       TEXT NOT NULL,
    done        BOOLEAN NOT NULL DEFAULT FALSE,
    position    INTEGER NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL,
    updated_at  TIMESTAMPTZ NOT NULL,
    deleted_at  TIMESTAMPTZ,
    synced_at   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_subtasks_task_id   ON subtasks(task_id);
CREATE INDEX idx_subtasks_synced_at ON subtasks(synced_at);

-- Recurring-series subtask template (#80). JSON list of
-- {title, position} that materialization spawns into each new
-- instance's subtasks table. Default '[]' for existing series.
ALTER TABLE recurring_series
    ADD COLUMN subtasks_template TEXT NOT NULL DEFAULT '[]';
