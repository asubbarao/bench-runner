-- After run.sql: the answer, anything that went wrong, and one line of JSON for whoever started the run.
COPY (FROM run_summary SEMI JOIN settings USING (run_id)) TO (concat(getenv('RESULTS_DIR'), '/run_summary')) (FORMAT parquet, PARTITION_BY (run_id), OVERWRITE_OR_IGNORE);
SELECT backend, test, connections, server, requests_per_s, against_requests_per_s, ratio, ratio_low, ratio_high, verdict, repeats, judged_on
FROM comparison SEMI JOIN settings USING (run_id) WHERE verdict <> 'baseline';
SELECT note FROM run_notes SEMI JOIN settings USING (run_id);
SELECT step, backend, server, test, connections, repeat_no, problem FROM problems SEMI JOIN settings USING (run_id);
.mode list
.headers off
SELECT to_json(r) FROM run_reports r SEMI JOIN settings USING (run_id);
