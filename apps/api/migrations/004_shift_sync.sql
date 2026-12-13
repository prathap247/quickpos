-- Shifts arrive from registers when they close (POST /v1/sync/shifts).
ALTER TABLE shifts ADD COLUMN staff_name text;
ALTER TABLE shifts ADD COLUMN note text;
ALTER TABLE shifts ADD COLUMN received_at timestamptz NOT NULL DEFAULT now();
