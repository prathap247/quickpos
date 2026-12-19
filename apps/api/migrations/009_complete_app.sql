-- Members and member prices, offers, the 18+ check, end-of-day settlement,
-- store details, suppliers and purchase orders.

ALTER TABLE products ADD COLUMN age_restricted boolean NOT NULL DEFAULT false;
ALTER TABLE products ADD COLUMN supplier_id text;

ALTER TABLE stores ADD COLUMN address text;
ALTER TABLE stores ADD COLUMN phone text;

CREATE TABLE members (
  id          text PRIMARY KEY,
  store_id    text NOT NULL REFERENCES stores(id),
  name        text NOT NULL,
  phone       text,
  phone_digits text,
  email       text,
  card_code   text,
  active      boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX members_store_updated ON members (store_id, updated_at);
CREATE UNIQUE INDEX members_card ON members (store_id, card_code) WHERE card_code IS NOT NULL;
CREATE INDEX members_phone ON members (store_id, phone_digits);

ALTER TABLE sales ADD COLUMN member_id text;
ALTER TABLE sales ADD COLUMN age_verified boolean NOT NULL DEFAULT false;
ALTER TABLE sale_lines ADD COLUMN price_note text;

-- A special price for one product. Never below cost: the server raises a
-- lower price to cost when it is saved.
CREATE TABLE offers (
  id           text PRIMARY KEY,
  store_id     text NOT NULL REFERENCES stores(id),
  product_id   text NOT NULL REFERENCES products(id),
  price_cents  bigint NOT NULL CHECK (price_cents >= 0),
  label        text NOT NULL,
  members_only boolean NOT NULL DEFAULT false,
  starts_at    timestamptz,
  ends_at      timestamptz,
  active       boolean NOT NULL DEFAULT true,
  updated_at   timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX offers_store_updated ON offers (store_id, updated_at);

CREATE TABLE settlements (
  id                   text PRIMARY KEY,
  store_id             text NOT NULL REFERENCES stores(id),
  register_id          text NOT NULL,
  trading_day          date NOT NULL,
  sales_cents          bigint NOT NULL,
  by_tender            jsonb NOT NULL,
  float_cents          bigint NOT NULL,
  expected_cash_cents  bigint NOT NULL,
  counted_cash_cents   bigint NOT NULL,
  card_system_cents    bigint NOT NULL,
  card_terminal_cents  bigint,
  manual_card_count    integer NOT NULL DEFAULT 0,
  staff_name           text,
  note                 text,
  created_at           timestamptz NOT NULL
);
CREATE INDEX settlements_store_day ON settlements (store_id, trading_day);

CREATE TABLE suppliers (
  id          text PRIMARY KEY,
  store_id    text NOT NULL REFERENCES stores(id),
  name        text NOT NULL,
  contact     text,
  phone       text,
  email       text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX suppliers_store ON suppliers (store_id);

-- draft -> ordered -> received (or cancelled). Receiving adds stock moves
-- and updates product cost.
CREATE TABLE purchase_orders (
  id           text PRIMARY KEY,
  store_id     text NOT NULL REFERENCES stores(id),
  supplier_id  text NOT NULL REFERENCES suppliers(id),
  number       integer NOT NULL,
  status       text NOT NULL CHECK (status IN ('draft', 'ordered', 'received', 'cancelled')),
  note         text,
  created_at   timestamptz NOT NULL DEFAULT now(),
  ordered_at   timestamptz,
  received_at  timestamptz,
  UNIQUE (store_id, number)
);

CREATE TABLE purchase_order_lines (
  id               bigserial PRIMARY KEY,
  order_id         text NOT NULL REFERENCES purchase_orders(id) ON DELETE CASCADE,
  product_id       text NOT NULL REFERENCES products(id),
  quantity         integer NOT NULL CHECK (quantity > 0),
  unit_cost_cents  bigint NOT NULL CHECK (unit_cost_cents >= 0),
  received_qty     integer,
  UNIQUE (order_id, product_id)
);
