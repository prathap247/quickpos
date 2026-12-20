-- Supermarket-style bill numbers: the till's lane in front (01-000123).
-- Each till counts its own bills; the lane tells two 000123s apart.

ALTER TABLE sales ADD COLUMN lane smallint;
