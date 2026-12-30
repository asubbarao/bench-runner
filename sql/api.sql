-- For `bench-runner serve`: start a run over HTTP and read what came of it. Load after live.sql.
-- A caller picks tests and servers by name, never by SQL, so a request can only start what the setup declares. Runs wait in a queue and go one at a time.
--   POST /runs                    {"run_id": "x", "tests": ["json"], "servers": ["api"], "backends": ["main"], "repeats": 10, "seconds": 5, "warmup": "2s", "labels": {"api": "abc123"}}
--                                 Only run_id is required. Without the rest it runs what the command runs by default. Answers 202 with a job to follow at /jobs/:id.
--   GET  /runs                    every run, newest first
--   GET  /runs/:id                what `bench-runner run` prints as its last line
--   GET  /runs/:id/comparison     one row per test and server
CREATE OR REPLACE QUEUE runs WITH (max_attempts=1);

CREATE OR REPLACE VIEW picked_tests AS SELECT t.* FROM tests t CROSS JOIN asked a WHERE CASE WHEN a.tests IS NULL THEN kind = 'speed' ELSE list_contains(a.tests, test) END;
CREATE OR REPLACE VIEW picked_servers AS
SELECT s.* FROM servers s CROSS JOIN asked a
WHERE CASE WHEN a.servers IS NULL THEN kind = 'compare' ELSE list_contains(a.servers, server) END AND coalesce(list_contains(a.backends, backend), true);

-- First the request as a row, then how many calls that makes, then the same query that the command runs. Each step is built from the receipts of the one before.
CREATE OR REPLACE ROUTE start_run POST '/runs' ASYNC (queue = runs, timeout = '168h', keep = '168h')
  PARAM run_id VARCHAR PATTERN '^[A-Za-z0-9._-]+$'
  PARAM tests VARCHAR[] DEFAULT NULL
  PARAM servers VARCHAR[] DEFAULT NULL
  PARAM backends VARCHAR[] DEFAULT NULL
  PARAM repeats INTEGER DEFAULT NULL GE 1
  PARAM seconds INTEGER DEFAULT NULL GE 1
  PARAM warmup VARCHAR DEFAULT NULL PATTERN '^[0-9]+(ms|s|m)$'
  PARAM labels JSON DEFAULT NULL
AS WITH wanted AS (
    SELECT render('ask.tera', {request: concat('''', replace({run_id: $run_id, tests: $tests, servers: $servers, backends: $backends, repeats: $repeats, seconds: $seconds, warmup: $warmup, labels: $labels}::JSON::VARCHAR, '''', ''''''), '''')}) AS executable_sql
), written AS MATERIALIZED (
    SELECT quackapi_selfdispatch(executable_sql) AS receipt FROM wanted
), sized AS MATERIALIZED (
    SELECT quackapi_selfdispatch(content) AS receipt FROM written CROSS JOIN read_text(concat(getenv('RUNNER_HOME'), '/sql/plan_size.sql')) WHERE written.receipt.status = 200
), ran AS MATERIALIZED (
    SELECT quackapi_selfdispatch(content) AS receipt FROM sized CROSS JOIN read_text(concat(getenv('RUNNER_HOME'), '/sql/run.sql')) WHERE sized.receipt.status = 200
), steps AS (
    FROM written UNION ALL FROM sized UNION ALL FROM ran
)
SELECT $run_id AS run_id, concat('/runs/', $run_id) AS summary_url, count(receipt) AS steps, coalesce(any_value(receipt.error) FILTER (receipt.status <> 200), CASE WHEN count(receipt) < 3 THEN 'a step did not run' END) AS error FROM steps;

CREATE OR REPLACE ROUTE all_runs GET '/runs' AS SELECT * FROM run_reports ORDER BY started_at DESC;
CREATE OR REPLACE ROUTE one_run GET '/runs/:id' EMPTY STATUS 404 BODY '{"detail":"No run with that name"}' ENVELOPE object AS SELECT * FROM run_reports WHERE run_id = $id;
CREATE OR REPLACE ROUTE one_comparison GET '/runs/:id/comparison' AS SELECT * FROM comparison WHERE run_id = $id;
