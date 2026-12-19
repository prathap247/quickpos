-- Member discount % (basis points, 1000 = 10%), and offers whose name stays
-- off the customer's receipt unless the owner turns it on.
ALTER TABLE members ADD COLUMN discount_bp integer NOT NULL DEFAULT 0 CHECK (discount_bp BETWEEN 0 AND 5000);
ALTER TABLE offers ADD COLUMN show_on_receipt boolean NOT NULL DEFAULT false;
-- The bill number printed on the receipt (per till), so the owner can find a bill.
ALTER TABLE sales ADD COLUMN bill_number integer;
