-- For `bench-runner serve`: read over HTTP what came of the runs. Load after live.sql.
--   GET  /runs                    every run, newest first
--   GET  /runs/:id                what `bench-runner run` prints as its last line
--   GET  /runs/:id/comparison     one row per test and server
CREATE OR REPLACE ROUTE all_runs GET '/runs' AS SELECT * FROM run_reports ORDER BY started_at DESC;
CREATE OR REPLACE ROUTE one_run GET '/runs/:id' EMPTY STATUS 404 BODY '{"detail":"No run with that name"}' ENVELOPE object AS SELECT * FROM run_reports WHERE run_id = $id;
CREATE OR REPLACE ROUTE one_comparison GET '/runs/:id/comparison' AS SELECT * FROM comparison WHERE run_id = $id;
