-- Before run.sql: how many calls this run will have when it is done, those of an earlier start included.
INSERT OR REPLACE INTO run_plans
SELECT run_id, count(repeat_no) AS calls_planned
FROM (SELECT run_id, backend, test, connections, server, repeat_no FROM calls SEMI JOIN settings USING (run_id)
      UNION SELECT run_id, backend, test, connections, server, repeat_no FROM planned_calls SEMI JOIN picked_tests USING (test, connections) SEMI JOIN picked_servers USING (backend, server))
GROUP BY ALL;
