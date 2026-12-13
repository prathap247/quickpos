-- Refunds point at the sale and lines they return, and who approved them.
-- No foreign key: a refund can arrive before the sale it returns (another
-- register still offline), and must never block the sync batch.
ALTER TABLE sales ADD COLUMN original_sale_id text;
ALTER TABLE sales ADD COLUMN approved_by text;
ALTER TABLE sale_lines ADD COLUMN original_line_id text;
CREATE INDEX sales_original ON sales (original_sale_id);
