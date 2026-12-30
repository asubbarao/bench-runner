-- After run.sql: how much of the plan is left, the answer, anything that went wrong, and one line of JSON for whoever started the run.
INSERT OR REPLACE INTO run_progress
SELECT s.run_id, count(p.repeat_no) FILTER (c.run_id IS NULL) AS missing
FROM settings s LEFT JOIN (FROM planned_calls SEMI JOIN picked_tests USING (test, connections) SEMI JOIN picked_servers USING (backend, server)) p USING (run_id)
LEFT JOIN calls c ON c.run_id = p.run_id AND c.backend = p.backend AND c.test = p.test AND c.connections = p.connections AND c.server = p.server AND c.repeat_no = p.repeat_no
GROUP BY ALL;
COPY (FROM run_summary SEMI JOIN settings USING (run_id)) TO (concat(getenv('RESULTS_DIR'), '/run_summary')) (FORMAT parquet, PARTITION_BY (run_id), OVERWRITE_OR_IGNORE);
SELECT backend, test, connections, server, requests_per_s, against_requests_per_s, ratio, ratio_low, ratio_high, verdict, repeats, judged_on
FROM comparison SEMI JOIN settings USING (run_id) WHERE verdict <> 'baseline';
SELECT step, backend, server, test, connections, repeat_no, problem FROM problems SEMI JOIN settings USING (run_id);
.mode list
.headers off
SELECT to_json({run_id: run_id, status: status, valid: valid, calls: calls, calls_missing: calls_missing, verdicts: verdicts, problems: problems, first_problems: first_problems, labels: labels, results: getenv('RESULTS_DIR'), page: concat(getenv('RESULTS_DIR'), '/dashboard.html')})
FROM run_summary SEMI JOIN settings USING (run_id);
