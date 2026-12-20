-- From a real shop's POS: a note and a discount on the whole bill, pay
-- later (credit sales for regular customers), and the drawer opened with
-- no sale, with the reason.

ALTER TABLE sales ADD COLUMN note text;
ALTER TABLE sales ADD COLUMN discount_cents bigint NOT NULL DEFAULT 0;

-- The drawer opened without a sale (change for the till, swapping coins).
CREATE TABLE drawer_opens (
  id           text PRIMARY KEY,
  store_id     text NOT NULL REFERENCES stores(id),
  register_id  text NOT NULL,
  reason       text NOT NULL,
  staff_name   text,
  created_at   timestamptz NOT NULL,
  received_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX drawer_opens_store_created ON drawer_opens (store_id, created_at);

-- Pay later: what a member owes is the sum of their 'account' payments
-- (+ bought on account, - paid off).
CREATE INDEX payments_account ON payments (sale_id) WHERE tender = 'account';
