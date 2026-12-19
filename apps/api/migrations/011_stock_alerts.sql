-- Low stock email: who gets the daily summary and when (store's local hour).
-- No addresses = off. alert_last_sent_on stops a second send on the same day,
-- even with more than one server running.
ALTER TABLE stores ADD COLUMN alert_emails text[] NOT NULL DEFAULT '{}';
ALTER TABLE stores ADD COLUMN alert_hour integer NOT NULL DEFAULT 7 CHECK (alert_hour BETWEEN 0 AND 23);
ALTER TABLE stores ADD COLUMN alert_last_sent_on date;

CREATE TABLE alert_log (
  id          bigserial PRIMARY KEY,
  store_id    text NOT NULL REFERENCES stores(id),
  sent_at     timestamptz NOT NULL DEFAULT now(),
  recipients  text[] NOT NULL,
  items       integer NOT NULL,
  status      text NOT NULL,   -- sent, failed, nothing (nothing was low), test
  error       text
);
CREATE INDEX alert_log_store ON alert_log (store_id, sent_at DESC);

-- Sales speed for "days left" reads sales by product and time.
CREATE INDEX stock_movements_sales ON stock_movements (store_id, product_id, created_at) WHERE reason = 'sale';
