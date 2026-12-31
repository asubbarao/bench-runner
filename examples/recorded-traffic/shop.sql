-- The example app: 500,000 orders, and no index for the busiest question, "this customer's orders". It listens on $PORT.
-- It keeps its last requests in memory, and GET /recorded hands them out as Parquet. Give that route a login in a real app: recordings hold personal data.
.bail on
CREATE TABLE IF NOT EXISTS orders AS
SELECT id::INTEGER AS id, (hash(id, 1) % 20000)::INTEGER AS customer_id, ['north', 'south', 'east', 'west'][(hash(id, 2) % 4 + 1)::INTEGER] AS region, ((hash(id, 3) % 100000) / 100)::DECIMAL(12, 2) AS amount
FROM range(1, 500001) AS r(id);
CREATE UNIQUE INDEX IF NOT EXISTS orders_by_id ON orders (id);

CREATE ROUTE get_order GET '/orders/:id' ENVELOPE object EMPTY STATUS 404 AS SELECT id, customer_id, region, amount FROM orders WHERE id = $id::INTEGER;
CREATE ROUTE customer_orders GET '/customers/:id/orders' AS SELECT id, region, amount FROM orders WHERE customer_id = $id::INTEGER ORDER BY id;
CREATE ROUTE region_totals GET '/regions' PARAM min_amount INTEGER DEFAULT 0 AS SELECT region, count(id) AS orders, sum(amount) AS total FROM orders WHERE amount >= $min_amount GROUP BY region ORDER BY region;
CREATE ROUTE add_order POST '/orders' STATUS 201 ENVELOPE object PARAM customer_id INTEGER PARAM region VARCHAR PARAM amount DECIMAL(12, 2) AS
INSERT INTO orders BY NAME SELECT (SELECT max(id) + 1 FROM orders)::INTEGER AS id, $customer_id AS customer_id, $region AS region, $amount AS amount RETURNING *;

FROM quackapi_record();
CREATE ROUTE recorded GET '/recorded' FORMAT parquet AS
SELECT id, route, method, path, query, signed_in, status, duration_ms FROM quackapi_recorded() WHERE route <> 'recorded';
SET threads = 1;               -- requests already run side by side, so none needs several cores
FROM quackapi_serve(getenv('PORT')::INTEGER, access_log := false, http_client := 'httplib', block := true);
