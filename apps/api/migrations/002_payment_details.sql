-- M4: card, bank transfer and delivery platform tenders.
ALTER TABLE payments ADD COLUMN card_label text;
ALTER TABLE payments ADD COLUMN moto boolean NOT NULL DEFAULT false;
-- Card machine lost connection; the cashier confirmed approval from the
-- machine's screen or slip. Checked against the terminal settlement.
ALTER TABLE payments ADD COLUMN confirmed_manually boolean NOT NULL DEFAULT false;
