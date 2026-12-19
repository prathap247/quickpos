-- Inventory: deliveries, adjustments and stocktake counts made on a till.
-- client_id is the till's id for the move, so a resend changes nothing.
ALTER TABLE stock_movements ADD COLUMN client_id text;
ALTER TABLE stock_movements ADD COLUMN note text;
ALTER TABLE stock_movements ADD COLUMN staff_name text;
ALTER TABLE stock_movements ADD COLUMN unit_cost_cents bigint;
CREATE UNIQUE INDEX stock_movements_client ON stock_movements (store_id, client_id) WHERE client_id IS NOT NULL;
CREATE INDEX stock_movements_store_product ON stock_movements (store_id, product_id);
