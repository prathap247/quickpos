-- Faster checkout and less owner work: EFTPOS cash out, department keys,
-- gift cards and store credit, how 18+ was checked and refusals, receipt
-- links (QR), till settings from the owner site, purchase orders emailed
-- to suppliers and received by scanning at the till.

ALTER TABLE payments ADD COLUMN cash_out boolean NOT NULL DEFAULT false;
ALTER TABLE products ADD COLUMN open_price boolean NOT NULL DEFAULT false;
ALTER TABLE sale_lines ADD COLUMN gift_card_code text;
ALTER TABLE sales ADD COLUMN age_check text;
ALTER TABLE sales ADD COLUMN receipt_key text;

-- A gift card or store credit. The balance is the sum of its moves: money
-- put on (a sale line, or a refund to store credit) and money spent.
CREATE TABLE gift_cards (
  store_id    text NOT NULL REFERENCES stores(id),
  code        text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (store_id, code)
);

CREATE TABLE gift_card_moves (
  id            text PRIMARY KEY,            -- the sale line or payment id
  store_id      text NOT NULL,
  code          text NOT NULL,
  amount_cents  bigint NOT NULL,             -- + put on, - spent
  sale_id       text NOT NULL,
  created_at    timestamptz NOT NULL,
  FOREIGN KEY (store_id, code) REFERENCES gift_cards (store_id, code)
);
CREATE INDEX gift_card_moves_card ON gift_card_moves (store_id, code);

-- 18+ items the cashier refused to sell, for the liquor licence's records.
CREATE TABLE age_refusals (
  id           text PRIMARY KEY,
  store_id     text NOT NULL REFERENCES stores(id),
  register_id  text NOT NULL,
  item         text NOT NULL,
  staff_name   text,
  created_at   timestamptz NOT NULL,
  received_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX age_refusals_store_created ON age_refusals (store_id, created_at);

-- Store-wide till settings set on the owner site; tills pull them.
ALTER TABLE stores ADD COLUMN till_settings jsonb;
ALTER TABLE stores ADD COLUMN till_settings_at timestamptz;

ALTER TABLE purchase_orders ADD COLUMN emailed_at timestamptz;
ALTER TABLE purchase_orders ADD COLUMN emailed_to text;
