-- Low stock alerts: a level per product, or the store's default.
ALTER TABLE products ADD COLUMN reorder_at integer CHECK (reorder_at >= 0);
ALTER TABLE stores ADD COLUMN low_stock_default integer NOT NULL DEFAULT 5 CHECK (low_stock_default >= 0);
