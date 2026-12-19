-- Owner "Today" page and cashier speed: who served each bill, when the first
-- item was scanned (so time per customer = created_at - started_at), and
-- which connected till sent it (for the till's name).
ALTER TABLE sales ADD COLUMN staff_id text;
ALTER TABLE sales ADD COLUMN staff_name text;
ALTER TABLE sales ADD COLUMN started_at timestamptz;
ALTER TABLE sales ADD COLUMN device_id text;
CREATE INDEX sales_store_staff_created ON sales (store_id, staff_id, created_at);
