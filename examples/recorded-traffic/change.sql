-- The change to try: run on the new side's copy of the database before the app starts.
CREATE INDEX orders_by_customer ON orders (customer_id);
