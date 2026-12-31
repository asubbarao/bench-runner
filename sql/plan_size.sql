-- Before run.sql: how many calls this run will have when it is done, those of an earlier start included. It fails when nothing is picked, or a caller names what the setup does not have.
-- With --until-clear it shrinks as tests settle, so it is counted again before every round and after the last.
INSERT OR REPLACE INTO run_plans
WITH known AS (
    SELECT 'test' AS what, test AS name FROM tests UNION SELECT 'server' AS what, server AS name FROM servers
), known_names AS (
    SELECT concat('Tests: ', string_agg(name, ', ' ORDER BY name) FILTER (what = 'test'), '. Servers: ', string_agg(name, ', ' ORDER BY name) FILTER (what = 'server'), '.') AS names FROM known
), asked_names AS (                             -- over HTTP, tests and servers are asked for by name
    SELECT 'test' AS what, UNNEST(tests) AS name FROM asked UNION ALL SELECT 'server' AS what, UNNEST(servers) AS name FROM asked
), unknown AS (
    SELECT string_agg(concat(what, ' ', name), ', ') AS names FROM asked_names ANTI JOIN known USING (what, name)
), planned AS (
    SELECT run_id, backend, test, connections, server, repeat_no FROM calls SEMI JOIN settings USING (run_id)
    UNION SELECT run_id, backend, test, connections, server, repeat_no FROM planned_calls SEMI JOIN picked_tests USING (test, connections) SEMI JOIN picked_servers USING (backend, server)
    ANTI JOIN (SELECT s.* FROM settled_tests s JOIN settings USING (run_id) WHERE until_clear) USING (run_id, backend, test, connections)
), counted AS (
    SELECT count(repeat_no) AS calls FROM planned
)
SELECT run_id, CASE WHEN unknown.names IS NOT NULL THEN error(concat('The setup has no ', unknown.names, '. ', left(known_names.names, 1000)))
                    WHEN calls = 0 THEN error(concat('Nothing to run: no test and server were picked. ', left(known_names.names, 1000))) ELSE calls END AS calls_planned
FROM settings CROSS JOIN unknown CROSS JOIN known_names CROSS JOIN counted;
