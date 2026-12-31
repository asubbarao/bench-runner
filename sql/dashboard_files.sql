-- Reads the Parquet copies in $RESULTS_DIR instead of the runner's database, which only one process can open.
-- Load after log.sql and profile_log.sql, before dashboard.sql, in a database of its own. A run saved before a column existed has NULL there, and
-- a kind of copy that was never saved stays the empty table it is.
WITH saved AS (
    SELECT parse_path(file)[-3] AS name, count(file) AS files
    FROM glob(concat(getenv('RESULTS_DIR'), '/*/run_id=*/*.parquet')) GROUP BY ALL
), swaps AS (
    SELECT UNNEST([
        {place: 1, statement: concat('CREATE TABLE ', name, '_layout AS FROM ', name, ' WITH NO DATA')},
        {place: 2, statement: concat('DROP ', CASE WHEN name IN ('measurements', 'run_summary') THEN 'VIEW ' ELSE 'TABLE ' END, name)},
        {place: 3, statement: concat('CREATE VIEW ', name, ' AS FROM ', name, '_layout UNION ALL BY NAME FROM read_parquet(concat(getenv(''RESULTS_DIR''), ''/', name, '/*/*.parquet''), hive_partitioning := true, union_by_name := true)')}
    ], recursive := true)
    FROM saved WHERE name IN ('runs', 'server_log', 'calls', 'measurements', 'profiles', 'run_summary', 'traced_requests')
), swapped AS MATERIALIZED (                    -- layouts first, because run_summary and measurements read the tables that go
    SELECT array_agg({statement: statement, receipt: quackapi_selfdispatch(statement)}) AS receipts FROM (FROM swaps ORDER BY place, statement)
)
SELECT s.statement, CASE WHEN s.receipt.status <> 200 THEN error(concat(s.statement, ': ', s.receipt.error)) END AS problem FROM swapped CROSS JOIN UNNEST(receipts) AS u(s);
