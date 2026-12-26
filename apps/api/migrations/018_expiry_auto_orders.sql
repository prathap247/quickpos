-- Best-before dates on deliveries (each dated delivery is a batch; sales
-- use the oldest first) and supplier order days for orders that QuickPOS
-- drafts by itself.

ALTER TABLE stock_movements ADD COLUMN expires_on date;
-- Set when a batch is dealt with (thrown out, or none left on the shelf):
-- it then stops counting as a batch.
ALTER TABLE stock_movements ADD COLUMN batch_cleared_at timestamptz;
CREATE INDEX stock_movements_batches ON stock_movements (store_id, product_id)
  WHERE expires_on IS NOT NULL AND batch_cleared_at IS NULL;

-- Batches expiring within this many days show under Needs your attention.
ALTER TABLE stores ADD COLUMN expiry_warn_days integer NOT NULL DEFAULT 3 CHECK (expiry_warn_days BETWEEN 0 AND 60);

-- ISO weekdays (1 = Monday ... 7 = Sunday) the supplier takes orders.
ALTER TABLE suppliers ADD COLUMN order_days smallint[] NOT NULL DEFAULT '{}';
-- Drafted by QuickPOS on an order day, waiting for the owner to send.
ALTER TABLE purchase_orders ADD COLUMN auto boolean NOT NULL DEFAULT false;
