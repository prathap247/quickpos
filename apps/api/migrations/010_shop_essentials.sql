-- Weighed items, cartons and singles, multi-buy deals, supplier cost
-- changes and accounting export settings.

-- Sold by weight: prices and cost are per kg and stock is counted in grams.
ALTER TABLE products ADD COLUMN sold_by_weight boolean NOT NULL DEFAULT false;
-- A pack (carton, six-pack) sells from the stock of a single product:
-- selling one pack takes pack_units of pack_of out of stock.
ALTER TABLE products ADD COLUMN pack_of text REFERENCES products(id);
ALTER TABLE products ADD COLUMN pack_units integer CHECK (pack_units IS NULL OR pack_units >= 2);
-- The cost before the last change, so the owner can review prices.
ALTER TABLE products ADD COLUMN previous_cost_cents bigint;
ALTER TABLE products ADD COLUMN cost_changed_at timestamptz;
CREATE INDEX products_cost_changed ON products (store_id, cost_changed_at);

-- A weighed line's weight, and what the line moves in stock when that is
-- not its own product and quantity (a pack, a weighed item).
ALTER TABLE sale_lines ADD COLUMN weight_grams integer;
ALTER TABLE sale_lines ADD COLUMN stock_product_id text;
ALTER TABLE sale_lines ADD COLUMN stock_quantity integer;

-- Multi-buy: buy_quantity of any product in product_ids for price_cents.
-- A plain offer has buy_quantity 1 and only product_id.
ALTER TABLE offers ADD COLUMN buy_quantity integer NOT NULL DEFAULT 1 CHECK (buy_quantity BETWEEN 1 AND 99);
ALTER TABLE offers ADD COLUMN product_ids text[] NOT NULL DEFAULT '{}';

-- Account codes for the Xero and journal exports.
ALTER TABLE stores ADD COLUMN accounting jsonb NOT NULL DEFAULT '{}';
