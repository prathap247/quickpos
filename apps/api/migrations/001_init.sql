-- QuickPOS schema v0. Money is integer cents (bigint). Stock is the sum of
-- movements. Sales are never deleted: refunds and edits are new records.
-- Register-made ids (UUID v7 as text) make sync retries safe.

CREATE TABLE stores (
  id          text PRIMARY KEY,
  name        text NOT NULL,
  abn         text,
  timezone    text NOT NULL DEFAULT 'Australia/Sydney',
  created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE products (
  id                  text PRIMARY KEY,
  store_id            text NOT NULL REFERENCES stores(id),
  name                text NOT NULL,
  category            text,
  price_cents         bigint NOT NULL CHECK (price_cents >= 0),
  cost_cents          bigint NOT NULL CHECK (cost_cents >= 0),
  member_price_cents  bigint CHECK (member_price_cents >= 0),
  gst_free            boolean NOT NULL DEFAULT false,
  active              boolean NOT NULL DEFAULT true,
  updated_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX products_store_updated ON products (store_id, updated_at);

CREATE TABLE barcodes (
  store_id    text NOT NULL REFERENCES stores(id),
  code        text NOT NULL,
  product_id  text NOT NULL REFERENCES products(id) ON DELETE CASCADE,
  PRIMARY KEY (store_id, code)
);

CREATE TABLE stock_movements (
  id          bigserial PRIMARY KEY,
  store_id    text NOT NULL REFERENCES stores(id),
  product_id  text NOT NULL REFERENCES products(id),
  quantity    integer NOT NULL,             -- negative for sales
  reason      text NOT NULL,                -- sale, receive, adjust, stocktake, refund
  ref_id      text,                         -- e.g. sale id
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX stock_movements_product ON stock_movements (product_id);

CREATE TABLE shifts (
  id                    text PRIMARY KEY,
  store_id              text NOT NULL REFERENCES stores(id),
  register_id           text NOT NULL,
  staff_id              text NOT NULL,
  opened_at             timestamptz NOT NULL,
  closed_at             timestamptz,
  float_cents           bigint NOT NULL DEFAULT 0,
  counted_cash_cents    bigint,
  expected_cash_cents   bigint
);

CREATE TABLE sales (
  id              text PRIMARY KEY,           -- made on the register
  store_id        text NOT NULL REFERENCES stores(id),
  register_id     text NOT NULL,
  shift_id        text,
  status          text NOT NULL CHECK (status IN ('completed', 'voided', 'refund')),
  total_cents     bigint NOT NULL,
  gst_cents       bigint NOT NULL,
  rounding_cents  bigint NOT NULL DEFAULT 0,
  created_at      timestamptz NOT NULL,       -- time on the register
  received_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX sales_store_created ON sales (store_id, created_at);

CREATE TABLE sale_lines (
  id                 text PRIMARY KEY,
  sale_id            text NOT NULL REFERENCES sales(id),
  product_id         text NOT NULL,
  name               text NOT NULL,
  quantity           integer NOT NULL,
  unit_price_cents   bigint NOT NULL,
  shelf_price_cents  bigint NOT NULL,         -- snapshot at sale time
  cost_cents         bigint NOT NULL,         -- snapshot at sale time
  gst_free           boolean NOT NULL
);

CREATE TABLE payments (
  id            text PRIMARY KEY,
  sale_id       text NOT NULL REFERENCES sales(id),
  tender        text NOT NULL,                -- cash, card, transfer, ubereats, doordash
  amount_cents  bigint NOT NULL,
  in_drawer     boolean NOT NULL,
  reference     text
);

CREATE TABLE audit_log (
  id          bigserial PRIMARY KEY,
  store_id    text,
  actor       text,
  action      text NOT NULL,
  detail      jsonb,
  created_at  timestamptz NOT NULL DEFAULT now()
);
