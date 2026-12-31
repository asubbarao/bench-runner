-- What the runner can run, as rows, made from the setup's own views (project, project_servers, project_tests). Load after the setup.
-- Every run setting comes from the environment, or from the one row of `asked` when a run was started over HTTP (api.sql).
CREATE OR REPLACE TABLE asked (place INTEGER PRIMARY KEY, run_id VARCHAR, tests VARCHAR[], servers VARCHAR[], backends VARCHAR[], repeats INTEGER, seconds INTEGER, warmup VARCHAR, labels MAP(VARCHAR, VARCHAR));

CREATE OR REPLACE VIEW settings AS
WITH said AS (
    SELECT max(run_id) AS run_id, max(repeats) AS repeats, max(seconds) AS seconds, max(warmup) AS warmup FROM asked
)
SELECT coalesce(run_id, nullif(getenv('RUN_ID'), ''), strftime(get_current_timestamp(), '%Y%m%d-%H%M%S')) AS run_id,
       getenv('RESULTS_DIR') AS results_dir,                                    -- pid files, server logs, and the Parquet copies
       getenv('SERVER_CPUS') AS server_cpus, getenv('LOAD_CPUS') AS load_cpus,
       coalesce(repeats, nullif(getenv('REPEATS'), '')::INTEGER, 10) AS repeats,
       coalesce(seconds, nullif(getenv('LOAD_SECONDS'), '')::INTEGER, 5) AS seconds,
       coalesce(warmup, nullif(getenv('WARMUP'), ''), '2s') AS warmup,
       coalesce(nullif(getenv('BATCH'), ''), '1000000')::INTEGER AS batch,      -- how many repeats to do before stopping; the next start does the next ones
       coalesce(getenv('UNTIL_CLEAR'), '') <> '' AS until_clear,         -- no more repeats for a test that is settled (settled_tests in log.sql)
       getenv('OHA_BIN') AS oha_bin, getenv('RUNNER_HOME') AS runner_home
FROM said;

CREATE OR REPLACE VIEW project_facts AS
SELECT * REPLACE (coalesce(about, title) AS about,
                  coalesce(before_run, 'true') AS before_run, coalesce(versions_command, 'true') AS versions_command)
FROM (SELECT NULL::VARCHAR AS title, NULL::VARCHAR AS subject, NULL::VARCHAR AS baseline, NULL::VARCHAR AS about, NULL::VARCHAR AS before_run, NULL::VARCHAR AS versions_command WHERE false
      UNION ALL BY NAME FROM project);

-- One row per server. Every server has its own port, so any set of them can be compared. A label from --label wins over the setup's.
CREATE OR REPLACE VIEW servers AS
WITH declared AS (
    SELECT NULL::VARCHAR AS server, NULL::VARCHAR AS backend, NULL::INTEGER AS port, NULL::VARCHAR AS against, NULL::VARCHAR AS role, NULL::VARCHAR AS title, NULL::VARCHAR AS kind, NULL::VARCHAR AS label,
           NULL::VARCHAR AS start_command, NULL::VARCHAR AS prepare, NULL::VARCHAR AS ready_path, NULL::VARCHAR AS bin, NULL::VARCHAR AS version_command,
           NULL::INTEGER AS processes, NULL::INTEGER AS threads, NULL::VARCHAR AS inside_path, NULL::BOOLEAN AS has_symbols WHERE false
    UNION ALL BY NAME FROM project_servers
), given_labels AS (
    SELECT map_from_entries(array_agg({k: string_split(line, '=')[1], v: array_to_string(string_split(line, '=')[2:], '=')})) AS labels
    FROM (SELECT UNNEST(string_split(coalesce(getenv('LABELS'), ''), chr(10))) AS line) WHERE contains(line, '=')
), asked_labels AS (
    SELECT max(labels) AS labels FROM asked
)
SELECT d.* REPLACE (coalesce(backend, 'main') AS backend, coalesce(against, server) AS against, coalesce(kind, 'compare') AS kind,
                    coalesce(role, CASE WHEN coalesce(against, server) = server THEN 'baseline' ELSE 'subject' END) AS role,
                    coalesce(title, concat(upper(server[1]), server[2:])) AS title, replace(coalesce(a.labels[server], g.labels[server], label, ''), '$', '') AS label,
                    coalesce(prepare, 'true') AS prepare, coalesce(ready_path, '/') AS ready_path, coalesce(bin, '/dev/null') AS bin,
                    coalesce(version_command, 'echo') AS version_command, coalesce(processes, 1) AS processes, coalesce(threads, 1) AS threads, coalesce(has_symbols, false) AS has_symbols),
       state_path(coalesce(backend, 'main'), server) AS state_path
FROM declared d CROSS JOIN given_labels g CROSS JOIN asked_labels a;

-- How a page names and colours a server, also one of an old run that the setup no longer has. 'quackapi, 8 threads' is a variant of 'quackapi'.
CREATE OR REPLACE VIEW server_roles AS
SELECT server, any_value(role) AS role, any_value(title) AS title FROM servers WHERE NOT contains(server, ', ') GROUP BY ALL;

-- One row per test. `target` is a rand_regex pattern, so ids vary between requests; `sample` is the one request whose answer is compared between
-- servers. A test without `backends` runs on every backend. docs/SETUP.md explains the rest.
CREATE OR REPLACE VIEW tests AS
WITH declared AS (
    SELECT NULL::VARCHAR AS test, NULL::VARCHAR AS area, NULL::VARCHAR AS kind, NULL::VARCHAR AS method, NULL::VARCHAR AS target, NULL::VARCHAR AS sample, NULL::VARCHAR[] AS headers,
           NULL::VARCHAR AS body, NULL::VARCHAR AS body_file, NULL::BOOLEAN AS form, NULL::VARCHAR AS expected, NULL::INTEGER AS rate, NULL::INTEGER[] AS rates, NULL::INTEGER[] AS connections, NULL::BOOLEAN AS reconnect,
           NULL::VARCHAR AS before_load, NULL::VARCHAR AS beside, NULL::INTEGER AS beside_clients,
           NULL::STRUCT("method" VARCHAR, target VARCHAR, connections INTEGER, body VARCHAR, rate INTEGER) AS during,
           NULL::INTEGER AS load_seconds, NULL::VARCHAR[] AS backends WHERE false
    UNION ALL BY NAME FROM project_tests
), wanted AS (                                  -- with --answers every test becomes an 'answer' test: its sample is asked and compared, and there is no load
    SELECT * EXCLUDE (rates) REPLACE (concat(test, CASE WHEN rates IS NOT NULL THEN concat(' at ', step_rate, '/s') END) AS test, coalesce(step_rate, rate) AS rate,
                                      CASE WHEN rates IS NOT NULL THEN coalesce(kind, 'ladder') ELSE kind END AS kind)
    FROM declared CROSS JOIN UNNEST(coalesce(rates, [NULL])) AS u(step_rate) WHERE coalesce(getenv('ANSWERS_ONLY'), '') = ''        -- one test for each rate of a ladder
    UNION ALL BY NAME
    SELECT * EXCLUDE (rates) REPLACE ('answer' AS kind, [1] AS connections, NULL AS rate, NULL AS "during", NULL AS beside, NULL AS load_seconds) FROM declared WHERE getenv('ANSWERS_ONLY') <> ''
)
SELECT * REPLACE (coalesce(area, 'tests') AS area, coalesce(kind, 'speed') AS kind, coalesce(sample, target) AS sample, coalesce(headers, []) AS headers, coalesce(form, false) AS form, coalesce(expected, '200') AS expected,
                  UNNEST(coalesce(connections, CASE kind WHEN 'answer' THEN [1] ELSE [32] END)) AS connections, coalesce(reconnect, false) AS reconnect,
                  coalesce(method, CASE WHEN body IS NULL AND body_file IS NULL THEN 'GET' ELSE 'POST' END) AS method,
                  coalesce(before_load, 'true') AS before_load, coalesce(beside_clients, 0) AS beside_clients)
FROM wanted;

-- The statement that starts each server from scratch, on the server cores, and logs what was started.
CREATE OR REPLACE VIEW server_starts AS
WITH commands AS (
    SELECT v.* REPLACE (concat('taskset -c ', server_cpus, ' ', start_command) AS start_command), s.*, concat('http://127.0.0.1:', port) AS url
    FROM servers v CROSS JOIN settings s
)
SELECT *, render('start.tera', c) AS executable_sql FROM commands c;

-- Every call the runner can make: tests x servers x repeats, each with its load command, its one sample request, and what other clients do meanwhile.
CREATE OR REPLACE VIEW planned_calls AS
WITH requests AS (
    SELECT s.* REPLACE (coalesce(load_seconds, seconds) AS seconds), v.server, v.backend, v.state_path, v.against, v.port, t.* EXCLUDE (backends, load_seconds, headers), repeat_no,
           concat('http://127.0.0.1:', port) AS url, body IS NOT NULL OR body_file IS NOT NULL AS sends_body,
           list_contains(list_transform(t.headers, lambda h: lower(string_split(h, ':')[1])), 'accept-encoding') AS compressed,
           concat_ws(' ', nullif(array_to_string(list_transform(t.headers, lambda h: concat('-H ''', h, '''')), ' '), ''),
                     CASE WHEN sends_body AND NOT form THEN '-H ''Content-Type: application/json''' END, '-d ''' || body || '''',
                     CASE WHEN form THEN '-F ''file=@' || results_dir || '/' || body_file || '''' END) AS headers,
           results_dir || '/' || CASE WHEN NOT form THEN body_file END AS raw_body
    FROM servers v CROSS JOIN settings s
    JOIN tests t ON t.backends IS NULL OR list_contains(t.backends, v.backend)
    CROSS JOIN UNNEST(range(1, CASE t.kind WHEN 'speed' THEN repeats WHEN 'ladder' THEN repeats WHEN 'stress' THEN least(repeats, 10) ELSE 1 END + 1)) AS r(repeat_no)
)
SELECT *, CASE kind WHEN 'answer' THEN 'true' ELSE concat_ws(' ', 'taskset -c', load_cpus, oha_bin,
              '--no-tui --output-format json --disable-compression -w -t', CASE kind WHEN 'stress' THEN '5s' ELSE '60s' END, '--worker-threads', len(string_split(load_cpus, ',')), '-c', connections,
              '-m', method, '--latency-correction -q ' || rate, CASE WHEN reconnect THEN '--disable-keepalive' END) END AS load,
       concat_ws(' ', headers, '-D ' || raw_body, concat('--rand-regex-url ''', url, target, '''')) AS request,
       concat_ws(' ', 'curl -sS -w ''\n%{http_code}'' -X', method, CASE WHEN compressed THEN '--compressed' END, headers, '--data-binary @' || raw_body, concat('''', url, sample, '''')) AS sample_command,
       CASE WHEN during IS NOT NULL THEN concat_ws(' ', 'exec taskset -c', load_cpus, oha_bin, '--no-tui -z 600s -H ''Content-Type: application/json'' -c', during.connections, '-m', during.method,
                      '-q ' || during.rate, '-d ''' || during.body || '''', concat('--rand-regex-url ''', url, during.target, ''''))
            WHEN beside IS NULL THEN 'true' ELSE concat('timeout 600 bash -c ''for i in $(seq ', beside_clients, '); do exec {f}<>/dev/tcp/127.0.0.1/', port, '; clients="$clients $f"; done; ',
            CASE beside WHEN 'slow' THEN concat('for f in $clients; do printf "GET ', replace(sample, '%', '%%'), ' HTTP/1.1\r\nHost: slow\r\n" >&$f; done; ') END,
            'while sleep 1; do ', CASE beside WHEN 'slow' THEN 'for f in $clients; do printf "X-Slow: 1\r\n" >&$f; done' ELSE ':' END, '; done''') END AS beside_command
FROM requests;
