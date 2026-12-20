-- When the sell price last changed, so a cost rise that already got a new
-- price stops asking for one (owner Cost changes and Needs your attention).

ALTER TABLE products ADD COLUMN price_changed_at timestamptz;
