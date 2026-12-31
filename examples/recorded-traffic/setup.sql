-- Benchmarks an app on the requests people really sent it: today's version beside a changed one. Nobody writes tests; the recording is the test.
-- README.md, next to this file, says how to record and what to put in `env`.
.read ../quackapi-layers.sql

CREATE OR REPLACE TABLE recorded AS
SELECT *, concat(path, '?' || nullif(query, '')) AS target,
       CASE WHEN method <> 'GET' THEN 'it writes' WHEN signed_in THEN 'it was signed in' WHEN status <> 200 THEN concat('it was answered with ', status)
            -- These go into a shell command, and strangers chose them. Nothing but the plain characters of an address gets through.
            WHEN NOT regexp_full_match(target, '/[A-Za-z0-9/_.~%=&+,:@?-]*') THEN 'its address has unusual characters'
            WHEN NOT regexp_full_match(route, '[A-Za-z0-9_ .:/-]+') THEN 'its route has unusual characters' END AS left_out_because
FROM read_parquet(getenv('TRAFFIC'));
SELECT error('No recorded request can be replayed: ' || coalesce(string_agg(DISTINCT left_out_because, ', '), 'the recording is empty')) FROM recorded HAVING count(*) FILTER (left_out_because IS NULL) = 0;

CREATE OR REPLACE VIEW project AS
SELECT coalesce(nullif(getenv('TITLE'), ''), 'Real traffic, before and after') AS title, 'the change' AS subject, 'today''s version' AS baseline,
       concat(count(*) FILTER (left_out_because IS NULL), ' of ', count(*), ' recorded requests, replayed on both versions') AS about FROM recorded;

-- Each side starts on its own fresh copy of the database, so neither sees what the other did.
CREATE OR REPLACE VIEW project_servers AS
SELECT server, port, 'now' AS against, role, title, true AS has_symbols, concat('env PORT=', port, ' DB="$RESULTS_DIR/', server, '.duckdb" sh -c "$', start_variable, '"') AS start_command,
       concat('if [ -n "$APP_DB" ]; then rm -f "$RESULTS_DIR/', server, '.duckdb.wal"; cp "$APP_DB" "$RESULTS_DIR/', server, '.duckdb"; if [ -f "$APP_DB.wal" ]; then cp "$APP_DB.wal" "$RESULTS_DIR/', server, '.duckdb.wal"; fi; fi') AS prepare
FROM (SELECT unnest([{server: 'now', port: 18701, role: 'baseline', title: 'Today', start_variable: 'NOW_START'}, {server: 'new', port: 18702, role: 'subject', title: 'With the change', start_variable: 'NEW_START'}], recursive := true));

-- One test per route and one for all of them mixed as they came. A request that was sent ten times is ten times as likely, so the load has the real mix.
CREATE OR REPLACE VIEW project_tests AS
WITH usable AS (
    SELECT * FROM recorded WHERE left_out_because IS NULL
), mixes AS (                                   -- the newest 300 of each, because they all go on one command line
    FROM (SELECT route AS test, id, target FROM usable UNION ALL SELECT 'all traffic' AS test, id, target FROM usable) QUALIFY row_number() OVER (PARTITION BY test ORDER BY id DESC) <= 300
), wanted AS (
    SELECT target, count(*) AS times, any_value(route) AS route FROM usable GROUP BY ALL ORDER BY times DESC, target LIMIT 50
)
SELECT test, 'speed' AS kind, 'recorded traffic' AS area, concat('(', string_agg(regexp_replace(target, '([.?+])', '\\\1', 'g'), '|'), ')') AS target,
       arg_max(target, id) AS sample, [coalesce(nullif(getenv('CONNECTIONS'), ''), '8')::INTEGER] AS connections FROM mixes GROUP BY test
UNION ALL BY NAME                               -- the 50 commonest addresses, each asked once on both sides: does the change alter an answer?
SELECT concat('answer of ', target) AS test, 'answer' AS kind, 'recorded traffic' AS area, target AS sample FROM wanted;
