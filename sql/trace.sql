-- Every request of one load per picked test and server, in one query: log the run, start the servers, make the loads, copy the rows, draw the page.
-- Picks its tests and servers like run.sql. The rows go to `traced_requests`, never to `calls`: one load each is a picture, not a comparison.
DELETE FROM traced_requests WHERE run_id IN (SELECT run_id FROM settings);
INSERT INTO dispatches BY NAME
WITH run_logged AS MATERIALIZED (               -- first step: the run, its machine and its versions
    SELECT run_id, results_dir, executable_sql, array_agg(quackapi_selfdispatch(executable_sql)) AS receipts
    FROM (SELECT *, render('run.tera', s) AS executable_sql FROM (FROM settings CROSS JOIN (SELECT before_run, versions_command FROM project_facts)) s) GROUP BY ALL
), started AS MATERIALIZED (                    -- second step: a clean start of each picked server
    SELECT s.run_id, backend, server, s.executable_sql, array_agg(quackapi_selfdispatch(s.executable_sql)) AS receipts
    FROM run_logged CROSS JOIN UNNEST(receipts) AS u(receipt)
    CROSS JOIN server_starts s SEMI JOIN picked_servers USING (backend, server)
    WHERE receipt.status = 200 GROUP BY ALL
), loads AS (                                   -- third step: one load per test and server, the servers of a test right after each other
    SELECT p.run_id, backend, server, test, connections, repeat_no, render('trace.tera', p) AS executable_sql
    FROM (SELECT backend, server FROM started CROSS JOIN UNNEST(receipts) AS u(receipt) WHERE receipt.rows[1].ready::BOOLEAN) ready_servers
    JOIN planned_calls p USING (backend, server) SEMI JOIN picked_tests USING (test, connections)
    WHERE repeat_no = 1 AND kind <> 'answer' ORDER BY backend, test, connections, server
), traced AS MATERIALIZED (
    SELECT array_agg({load: l, receipt: quackapi_selfdispatch(executable_sql)}) AS receipts FROM loads l
), copies AS (                                  -- fourth step: the rows of this run as Parquet, and the page
    SELECT run_id, 'copy' AS step, UNNEST(['runs', 'server_log', 'traced_requests']) AS step_table, concat('COPY (FROM ', step_table, ' WHERE run_id = ''', run_id, ''') TO ''', results_dir, '/', step_table,
                  ''' (FORMAT parquet, PARTITION_BY (run_id), OVERWRITE_OR_IGNORE)') AS executable_sql
    FROM run_logged CROSS JOIN traced
), drawn AS (
    SELECT run_id, 'page' AS step, render('save_trace.tera', {run_id: run_id, results_dir: results_dir}) AS executable_sql FROM run_logged CROSS JOIN traced
), finished AS MATERIALIZED (
    SELECT array_agg({sent: f, receipt: quackapi_selfdispatch(executable_sql)}) AS receipts FROM (SELECT * EXCLUDE (step_table) FROM copies UNION ALL BY NAME FROM drawn) f
), sent AS (
    SELECT run_id, 'run' AS step, executable_sql, receipt FROM run_logged CROSS JOIN UNNEST(receipts) AS u(receipt)
    UNION ALL BY NAME
    SELECT run_id, 'start' AS step, backend, server, executable_sql, receipt FROM started CROSS JOIN UNNEST(receipts) AS u(receipt)
    UNION ALL BY NAME
    SELECT 'trace' AS step, UNNEST(r.load), r.receipt AS receipt FROM traced CROSS JOIN UNNEST(receipts) AS u(r)
    UNION ALL BY NAME
    SELECT UNNEST(r.sent), r.receipt AS receipt FROM finished CROSS JOIN UNNEST(receipts) AS u(r)
)
SELECT * EXCLUDE (receipt), receipt.status, coalesce(receipt.error, CASE WHEN receipt.status <> 200 THEN receipt.body END) AS error FROM sent;

SELECT backend, test, connections, server, requests, round(latency[1], 2) AS p50_ms, round(latency[2], 2) AS p99_ms, round(latency[4], 1) AS slowest_ms,
       pauses, round(paused_ms) AS paused_ms, longest[1].from_s AS longest_pause_at_s, longest[1].ms AS longest_pause_ms
FROM traces SEMI JOIN settings USING (run_id) ORDER BY ALL;
SELECT step, backend, server, test, problem FROM problems SEMI JOIN settings USING (run_id);
SELECT concat(results_dir, '/trace.html') AS page FROM settings;
