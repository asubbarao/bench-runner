-- What `bench-runner trace` logs: every single request of one load, and the views that draw it. An average, or even a 99th percentile, cannot show that a server
-- answered nothing for a third of a second; a picture of every request can. The load starts cold, so the first seconds also show how long warming up takes.
CREATE TABLE IF NOT EXISTS traced_requests (    -- one row per request, in the order they were sent
    run_id VARCHAR, backend VARCHAR, test VARCHAR, connections INTEGER, server VARCHAR, sent_s DOUBLE, latency_ms DOUBLE, status VARCHAR);

-- The heat map: 120 columns over the time of the load, and 6 rows to every doubling of latency. The same grid for every server of a test.
CREATE OR REPLACE VIEW trace_cells AS
WITH spans AS (
    SELECT run_id, backend, test, connections, greatest(round(max(sent_s)), 1) / 120 AS column_s FROM traced_requests GROUP BY ALL
)
SELECT run_id, backend, test, connections, server, column_s, least(floor(sent_s / column_s), 119)::INTEGER AS at_column, floor(6 * log2(latency_ms))::INTEGER AS latency_step, count(sent_s) AS requests
FROM traced_requests JOIN spans USING (run_id, backend, test, connections) WHERE latency_ms > 0 GROUP BY ALL;

-- Moments when a server answered nobody: at least 20 ms, and 10 times longer than all but the longest 1% of the waits between two answers.
CREATE OR REPLACE VIEW trace_pauses AS
WITH answers AS (
    SELECT * EXCLUDE (sent_s, latency_ms, status), sent_s + latency_ms / 1000 AS answered_s FROM traced_requests
), waits AS (
    SELECT *, 1000 * (answered_s - lag(answered_s) OVER (PARTITION BY run_id, backend, test, connections, server ORDER BY answered_s)) AS pause_ms FROM answers
), usual AS (
    SELECT run_id, backend, test, connections, server, quantile_cont(pause_ms, 0.99) AS usual_ms FROM waits GROUP BY ALL
)
SELECT run_id, backend, test, connections, server, round(answered_s - pause_ms / 1000, 3) AS from_s, round(pause_ms, 1) AS pause_ms
FROM waits JOIN usual USING (run_id, backend, test, connections, server) WHERE pause_ms >= greatest(20, 10 * usual_ms);

-- One row per traced load, with everything its picture needs.
CREATE OR REPLACE VIEW traces AS
WITH cells AS (
    SELECT run_id, backend, test, connections, server, any_value(column_s) AS column_s, array_agg([at_column, latency_step, requests] ORDER BY at_column, latency_step) AS cells FROM trace_cells GROUP BY ALL
), pauses AS (
    SELECT run_id, backend, test, connections, server, count(from_s) AS pauses, sum(pause_ms) AS paused_ms, array_agg({from_s: from_s, ms: pause_ms} ORDER BY pause_ms DESC)[:5] AS longest FROM trace_pauses GROUP BY ALL
), latencies AS (
    SELECT run_id, backend, test, connections, server, count(sent_s) AS requests, quantile_cont(latency_ms, [0.5, 0.99, 0.999, 1]) AS latency FROM traced_requests GROUP BY ALL
)
SELECT l.*, column_s, cells, coalesce(pauses, 0) AS pauses, coalesce(paused_ms, 0) AS paused_ms, coalesce(longest, []) AS longest
FROM latencies l JOIN cells USING (run_id, backend, test, connections, server) LEFT JOIN pauses USING (run_id, backend, test, connections, server);

-- The newest traces of each backend, for the results page.
CREATE OR REPLACE VIEW newest_traces AS
WITH traced AS (
    SELECT run_id, backend, max(started_at) AS started_at FROM runs JOIN (SELECT DISTINCT run_id, backend FROM traced_requests) USING (run_id) GROUP BY ALL
), newest AS (
    SELECT backend, arg_max(run_id, started_at) AS run_id FROM traced GROUP BY ALL
)
SELECT traces.* FROM traces SEMI JOIN newest USING (run_id, backend);
