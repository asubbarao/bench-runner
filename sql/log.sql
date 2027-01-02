-- The log: five tables in the runner's database. Every row names its run, so any number can be traced to what made it.
CREATE TABLE IF NOT EXISTS runs (           -- one row per run: settings, machine, tool versions
    run_id VARCHAR PRIMARY KEY, started_at TIMESTAMPTZ, settings STRUCT(server_cpus VARCHAR, load_cpus VARCHAR, repeats INTEGER, seconds INTEGER),
    rig_commit VARCHAR, runner VARCHAR, machine VARCHAR, versions VARCHAR);
CREATE TABLE IF NOT EXISTS server_log (     -- one row per server and run: the exact command and build
    run_id VARCHAR, backend VARCHAR, server VARCHAR, started_at TIMESTAMPTZ, ready_at TIMESTAMPTZ, ready BOOLEAN,
    version VARCHAR, binary_sha256 VARCHAR, processes INTEGER, threads INTEGER, port INTEGER, start_command VARCHAR, output VARCHAR,
    PRIMARY KEY (run_id, backend, server));
ALTER TABLE server_log ADD COLUMN IF NOT EXISTS label VARCHAR;      -- which build this is, in words
ALTER TABLE runs ADD COLUMN IF NOT EXISTS setup_commit VARCHAR;     -- the commit of the setup folder; rig_commit is the runner's own
ALTER TABLE runs ADD COLUMN IF NOT EXISTS until_clear BOOLEAN;      -- made with --until-clear: a test stops once it is settled, so tests have different numbers of repeats
CREATE TABLE IF NOT EXISTS call_starts (    -- one row per call, written before it starts; without a row in `calls` it is running or was cut off
    run_id VARCHAR, backend VARCHAR, test VARCHAR, connections INTEGER, server VARCHAR, repeat_no INTEGER, started_at TIMESTAMPTZ, port INTEGER, seconds INTEGER,
    PRIMARY KEY (run_id, backend, test, connections, server, repeat_no));
CREATE TABLE IF NOT EXISTS calls (          -- one row per call: the exact command, what the load generator said, and the CPU counters around it
    run_id VARCHAR, backend VARCHAR, test VARCHAR, connections INTEGER, server VARCHAR, repeat_no INTEGER, against VARCHAR,
    started_at TIMESTAMPTZ, load_started_at TIMESTAMPTZ, finished_at TIMESTAMPTZ, expected VARCHAR, load_command VARCHAR,
    sample_command VARCHAR, answer VARCHAR, load_cpus VARCHAR, load_json VARCHAR,
    server_before VARCHAR, server_after VARCHAR, machine_before VARCHAR, machine_after VARCHAR, server_output VARCHAR,
    PRIMARY KEY (run_id, backend, test, connections, server, repeat_no));
ALTER TABLE calls ADD COLUMN IF NOT EXISTS others_before VARCHAR;       -- the CPU counters of the other servers, which should have nothing to do
ALTER TABLE calls ADD COLUMN IF NOT EXISTS others_after VARCHAR;
CREATE TABLE IF NOT EXISTS run_plans (run_id VARCHAR PRIMARY KEY, calls_planned BIGINT);     -- how many calls a run will have when it is done; written before it starts
CREATE TABLE IF NOT EXISTS dispatches (     -- one row per statement the runner sent: the statement, its status and its error
    run_id VARCHAR, step VARCHAR, step_no INTEGER, backend VARCHAR, server VARCHAR, test VARCHAR, connections INTEGER, repeat_no INTEGER,
    status INTEGER, error VARCHAR, executable_sql VARCHAR, logged_at TIMESTAMPTZ DEFAULT current_timestamp);

-- One row per call, as numbers. Server CPU and memory come from /proc/<pid>/stat, the machine's from /proc/stat, in 10 ms ticks.
CREATE OR REPLACE VIEW measurements AS
WITH parsed AS (
    SELECT * EXCLUDE (load_json),
           from_json(load_json, '{"summary":{"total":"DOUBLE","slowest":"DOUBLE","sizePerRequest":"BIGINT"},"latencyPercentiles":"MAP(VARCHAR, DOUBLE)","statusCodeDistribution":"MAP(VARCHAR, BIGINT)","errorDistribution":"MAP(VARCHAR, BIGINT)"}') AS report,
           list_transform([server_before, server_after], lambda s: list_transform(string_split(s, ') ')[2:], lambda p: string_split(p, ' '))) AS processes,
           list_transform([others_before, others_after], lambda s: list_transform(string_split(s, ') ')[2:], lambda p: string_split(p, ' '))) AS other_processes,
           list_transform([machine_before, machine_after], lambda s: list_transform(string_split(s, chr(10)), lambda c: string_split(c, ' '))) AS cores,
           string_split(answer, chr(10)) AS lines, array_to_string(lines[:-2], chr(10)) AS body, lines[-1] AS sample_status
    FROM calls
), counted AS (
    SELECT *, report.statusCodeDistribution AS statuses, report.errorDistribution AS errors, report.summary.total AS load_s,
           list_transform(processes, lambda s: list_sum(list_transform(s, lambda f: f[12]::BIGINT + f[13]::BIGINT)) / 100) AS server_cpu_s,
           list_transform(other_processes, lambda s: list_sum(list_transform(s, lambda f: f[12]::BIGINT + f[13]::BIGINT)) / 100) AS others_cpu_s,
           list_transform(cores, lambda s: list_filter(s, lambda c: list_contains(list_transform(string_split(load_cpus, ','), lambda n: concat('cpu', n)), c[1]))) AS load_cores,
           list_transform(load_cores, lambda s: list_sum(list_transform(s, lambda c: list_sum(c[2:9]::BIGINT[])))) AS load_ticks,
           list_transform(load_cores, lambda s: list_sum(list_transform(s, lambda c: c[5]::BIGINT + c[6]::BIGINT))) AS load_idle_ticks,
           list_transform(cores, lambda s: list_sum(list_transform(list_filter(s, lambda c: starts_with(c[1], 'cpu')), lambda c: c[9]::BIGINT))) AS steal_ticks
    FROM parsed
)
SELECT run_id, backend, test, connections, server, repeat_no, against, started_at, finished_at,
       statuses[expected] AS requests, requests / load_s AS rps,      -- correct answers only; oha's own figure also counts failures
       report.latencyPercentiles['p50'] * 1000 AS p50_ms, report.latencyPercentiles['p90'] * 1000 AS p90_ms, report.latencyPercentiles['p99'] * 1000 AS p99_ms,
       report.latencyPercentiles['p99.9'] * 1000 AS p999_ms, report.summary.slowest * 1000 AS max_ms, report.summary.sizePerRequest AS bytes_per_request,
       (server_cpu_s[2] - server_cpu_s[1]) * 1e6 / requests AS cpu_us_per_request, (server_cpu_s[2] - server_cpu_s[1]) / load_s AS server_cores_used,
       (others_cpu_s[2] - others_cpu_s[1]) / load_s AS others_cores_used,     -- by the servers that were not being measured
       list_sum(list_transform(processes[2], lambda f: f[22]::BIGINT)) * 4096 / 1e6 AS memory_mb, memory_mb - list_sum(list_transform(processes[1], lambda f: f[22]::BIGINT)) * 4096 / 1e6 AS memory_growth_mb,
       1 - (load_idle_ticks[2] - load_idle_ticks[1]) / nullif(load_ticks[2] - load_ticks[1], 0) AS load_generator_busy,
       (steal_ticks[2] - steal_ticks[1]) / 100 AS stolen_cpu_s,       -- CPU time the host took away from this machine
       statuses, errors, sample_status,
       sample_status = expected AND map_keys(coalesce(statuses, CASE WHEN starts_with(load_command, 'true ') THEN MAP {expected: 1} ELSE MAP {} END)) = [expected] AND cardinality(coalesce(errors, MAP {})) = 0 AS all_correct,
       CASE sample_status WHEN '422'            -- the wording of a rejection differs; the rejected fields must not. 'body.7' is a position in broken JSON, not a field
            THEN list_sort(list_transform(from_json(body, '{"detail":[{"loc":["VARCHAR"]}]}').detail, lambda d: regexp_replace(array_to_string(d.loc, '.'), '^body\.\d+$', 'body')))::VARCHAR
            ELSE coalesce(try_cast(body AS JSON)::VARCHAR, body) END AS comparable_answer,
       coalesce(started_at >= lag(finished_at) OVER (PARTITION BY run_id ORDER BY started_at), true) AND coalesce(others_cores_used < 0.1, true) AS ran_alone, load_command
FROM counted;

-- Tests with a fixed request rate, and the servers that did not keep up: their median is below 95% of the rate. Latency then measures a queue that grows for as
-- long as the load lasts, not the server, so such a test is judged on requests per second, for every server in it.
CREATE OR REPLACE VIEW fixed_rates AS
SELECT run_id, backend, test, connections, any_value(rate) AS rate, coalesce(array_agg(server ORDER BY server) FILTER (answered < 0.95 * rate), []) AS missed_by, len(missed_by) = 0 AS reached
FROM (SELECT run_id, backend, test, connections, server, any_value(regexp_extract(load_command, '--latency-correction -q (\d+)', 1)::INTEGER) AS rate, coalesce(median(rps), 0) AS answered
      FROM measurements WHERE contains(load_command, '--latency-correction') GROUP BY ALL)
GROUP BY ALL;

-- One row per repeat: the server and the one it is compared with, measured one right after the other, so noise on the machine hits both.
-- `ratio` is above 1 when the server did better: in requests per second, or in 99th percentile latency where a test fixes the request rate and every server reached it.
CREATE OR REPLACE VIEW pairs AS
SELECT s.*, f.rps AS against_rps, f.comparable_answer AS against_answer, s.all_correct AND s.ran_alone AS good, f.all_correct AND f.ran_alone AS against_good, f.all_correct AS against_all_correct,
       CASE WHEN r.reached THEN 'p99 latency' WHEN r.rate IS NOT NULL THEN 'requests per second, rate not reached' ELSE 'requests per second' END AS judged_on,
       CASE WHEN good AND against_good THEN CASE judged_on WHEN 'p99 latency' THEN f.p99_ms / s.p99_ms ELSE s.rps / f.rps END END AS ratio,
       CASE WHEN good AND against_good THEN s.p99_ms / f.p99_ms END AS p99_ratio
FROM measurements s
LEFT JOIN fixed_rates r ON r.run_id = s.run_id AND r.backend = s.backend AND r.test = s.test AND r.connections = s.connections
LEFT JOIN measurements f ON f.run_id = s.run_id AND f.backend = s.backend AND f.test = s.test AND f.connections = s.connections AND f.repeat_no = s.repeat_no AND f.server = s.against;

-- Each server beside the one it is compared with. `ratio` is the median ratio of the pairs, and `ratio_low` to `ratio_high` its
-- 95% range, read off the sorted ratios (a sign test), so it assumes nothing about how they are spread. The verdict is 'faster' or 'slower'
-- only when that range leaves out 1. `precision` is half the range as a part of the ratio (0.03: give or take 3%), and `difference_under` the largest lead of either
-- side that the range leaves open: with 'too close to call' and 0.04, neither is more than 4% ahead. `slower_by_at_least` is how far even the best end of the range is below 1, or 0. It is 'no baseline' when the run left out the server to compare with. A failed repeat is left out and counted; more than 1 in 20 makes the result not valid.
CREATE OR REPLACE VIEW comparison AS
WITH per_server AS (
    SELECT run_id, backend, test, connections, server, against, judged_on, len(array_agg(repeat_no)) AS repeats, count(ratio) AS pairs,
           count_if(good IS DISTINCT FROM true) AS failed_repeats, count_if(against_good IS DISTINCT FROM true) AS against_failed_repeats,
           count_if(NOT (all_correct AND against_all_correct)) AS wrong_repeats,
           array_agg(ratio ORDER BY ratio) FILTER (ratio IS NOT NULL) AS ratios, greatest(1, floor(count(ratio) / 2 - 0.98 * sqrt(count(ratio))))::INTEGER AS low_rank,
           median(ratio) AS ratio, median(p99_ratio) AS p99_ratio, count_if(ratio > 1) / nullif(count(ratio), 0) AS pairs_won,
           median(rps) AS rps, median(against_rps) AS against_rps, min(rps) AS slowest, max(rps) AS fastest, quantile_cont(rps, 0.25) AS lower_quarter, quantile_cont(rps, 0.75) AS upper_quarter,
           median(p50_ms) AS p50_ms, median(p99_ms) AS p99_ms, median(cpu_us_per_request) AS cpu_us, median(server_cores_used) AS server_cores,
           median(load_generator_busy) AS load_busy, max(stolen_cpu_s) AS stolen_cpu_s,
           array_agg(DISTINCT comparable_answer ORDER BY comparable_answer) AS answers, array_agg(DISTINCT against_answer ORDER BY against_answer) AS against_answers,
           bool_and(all_correct) AS all_correct, bool_and(ran_alone) AS ran_alone
    FROM pairs GROUP BY ALL
)
SELECT run_id, backend, test, connections, server, round(rps) AS requests_per_s, round(against_rps) AS against_requests_per_s, round(ratio, 2) AS ratio,
       round(ratios[low_rank], 2) AS ratio_low, round(ratios[-low_rank], 2) AS ratio_high,
       round((ratios[-low_rank] - ratios[low_rank]) / 2 / ratio, 3) AS precision, round(greatest(ratios[-low_rank], 1 / ratios[low_rank]) - 1, 3) AS difference_under,
       CASE WHEN pairs >= 6 THEN round(greatest(1 - ratios[-low_rank], 0), 4) END AS slower_by_at_least,
       CASE WHEN len(list_filter(against_answers, lambda a: a IS NOT NULL)) = 0 THEN 'no baseline'
            WHEN answers IS DISTINCT FROM against_answers OR greatest(failed_repeats, against_failed_repeats) > repeats / 20 THEN 'not valid'
            WHEN server = against THEN 'baseline'
            WHEN rps IS NULL THEN 'same answer'
            WHEN pairs < 6 THEN 'too few repeats'
            WHEN ratios[low_rank] > 1 THEN 'faster'
            WHEN ratios[-low_rank] < 1 THEN 'slower'
            ELSE 'too close to call' END AS verdict,
       CASE WHEN verdict = 'not valid' THEN CASE WHEN answers IS DISTINCT FROM against_answers THEN 'the answers differ' WHEN wrong_repeats > 0 THEN 'requests failed' ELSE 'another server was busy meanwhile' END END AS not_valid_because,
       judged_on, round(pairs_won, 2) AS pairs_won, repeats, failed_repeats,
       round(slowest) AS slowest_repeat, round(lower_quarter) AS lower_quarter, round(upper_quarter) AS upper_quarter, round(fastest) AS fastest_repeat,
       round(p50_ms, 2) AS p50_ms, round(p99_ms, 2) AS p99_ms, round(p99_ratio, 2) AS p99_ratio, round(cpu_us) AS cpu_us_per_request,
       round(server_cores, 2) AS server_cores_used, round(load_busy, 2) AS load_generator_busy, round(stolen_cpu_s, 2) AS stolen_cpu_s,
       all_correct, answers = against_answers AS same_answer, ran_alone
FROM per_server ORDER BY run_id, backend, test, connections, server;

-- The tests that `--until-clear` repeats no further: at least 20 repeats, and for every server compared either a clear lead (the whole range at least 10% from 1) or
-- a range of 3% either way. Stopping as soon as a verdict turns 'faster' would double the wrong ones; these two rules do not (docs/TECHNIQUES.md).
CREATE OR REPLACE VIEW settled_tests AS
SELECT run_id, backend, test, connections, min(repeats) AS repeats FROM comparison WHERE verdict NOT IN ('baseline', 'same answer')
GROUP BY ALL HAVING bool_and(coalesce(repeats - failed_repeats >= 20 AND verdict <> 'not valid' AND (ratio_low > 1.1 OR ratio_high < 0.9 OR precision <= 0.03), false));

-- Everything that went wrong, in the latest attempt at each run.
CREATE OR REPLACE VIEW problems AS
SELECT run_id, step, backend, server, test, connections, repeat_no, error AS problem
FROM (FROM dispatches QUALIFY logged_at = max(logged_at) OVER (PARTITION BY run_id)) WHERE status IS DISTINCT FROM 200
UNION ALL BY NAME
SELECT run_id, 'start' AS step, backend, server, concat('did not start: ', output) AS problem FROM server_log WHERE NOT ready
UNION ALL BY NAME
SELECT run_id, 'call' AS step, backend, server, test, connections, repeat_no,
       concat('expected ', expected, ', sample ', sample_status, ', load ', coalesce(statuses::VARCHAR, 'none'), ', errors ', coalesce(errors::VARCHAR, 'none')) AS problem
FROM (SELECT m.*, c.expected FROM measurements m JOIN calls c USING (run_id, backend, test, connections, server, repeat_no)) WHERE NOT all_correct
UNION ALL BY NAME
SELECT run_id, 'call' AS step, backend, server, test, connections, repeat_no,
       CASE WHEN others_cores_used >= 0.1 THEN format('the servers that were not being measured used {:.1f} CPU cores', others_cores_used) ELSE 'overlapped the call before it' END AS problem FROM measurements WHERE NOT ran_alone
UNION ALL BY NAME                               -- one row per test, with the first answer that only one side gave
SELECT run_id, 'compare' AS step, backend, server, test, connections,
       concat('answered ', left(coalesce(list_filter(answers, lambda a: NOT list_contains(against_answers, a))[1], answers[1], 'nothing'), 120), ', but ', against, ' answered ',
              left(coalesce(list_filter(against_answers, lambda a: NOT list_contains(answers, a))[1], against_answers[1]), 120)) AS problem
FROM (SELECT run_id, backend, server, against, test, connections, array_agg(DISTINCT comparable_answer ORDER BY comparable_answer) AS answers, array_agg(DISTINCT against_answer ORDER BY against_answer) AS against_answers
      FROM pairs WHERE server <> against GROUP BY ALL)
WHERE answers IS DISTINCT FROM against_answers AND len(list_filter(against_answers, lambda a: a IS NOT NULL)) > 0;

-- What a run came to, for whoever started it: one row per run. 'partial' is one that is still going, or was stopped before its end. `valid` is what the exit code of `bench-runner run` says.
CREATE OR REPLACE VIEW run_summary AS
WITH verdicts AS (
    SELECT run_id, map_from_entries(array_agg({k: verdict, v: n})) AS verdicts FROM (SELECT run_id, verdict, count(verdict) AS n FROM comparison WHERE verdict <> 'baseline' GROUP BY ALL) GROUP BY ALL
), made AS (
    SELECT run_id, count(repeat_no) AS calls, max(finished_at) AS finished_at FROM calls GROUP BY ALL
), wrong AS (
    SELECT run_id, count(problem) AS problems, array_agg(DISTINCT left(concat_ws(', ', step, backend, server, test, problem), 300))[:5] AS first_problems FROM problems GROUP BY ALL
), broken AS (                                  -- a step that failed altogether, unlike a call that got a wrong answer. A page that was not saved spoils nothing
    SELECT run_id, count(run_id) AS steps
    FROM (SELECT run_id FROM (FROM dispatches QUALIFY logged_at = max(logged_at) OVER (PARTITION BY run_id)) WHERE status IS DISTINCT FROM 200 AND step <> 'page' UNION ALL SELECT run_id FROM server_log WHERE NOT ready) GROUP BY ALL
), labelled AS (
    SELECT run_id, map_from_entries(array_agg({k: server, v: label})) AS labels FROM (SELECT DISTINCT run_id, server, label FROM server_log WHERE label <> '' QUALIFY row_number() OVER (PARTITION BY run_id, server) = 1) GROUP BY ALL
)
SELECT r.run_id, coalesce(calls, 0) AS calls, greatest(coalesce(p.calls_planned, 0) - coalesce(calls, 0), 0) AS calls_missing, coalesce(verdicts, MAP {}) AS verdicts, coalesce(problems, 0) AS problems, coalesce(first_problems, []) AS first_problems,
       coalesce(labels, MAP {}) AS labels, calls > 0 AND calls_missing = 0 AND b.steps IS NULL AND verdicts['not valid'] IS NULL AS valid,
       CASE WHEN valid THEN 'finished' WHEN calls_missing > 0 AND b.steps IS NULL THEN 'partial' ELSE 'finished with problems' END AS status, r.started_at, finished_at
FROM runs r LEFT JOIN made USING (run_id) LEFT JOIN verdicts USING (run_id) LEFT JOIN wrong USING (run_id) LEFT JOIN broken b USING (run_id) LEFT JOIN labelled USING (run_id)
LEFT JOIN run_plans p USING (run_id);

-- The same, as the command prints it and GET /runs/:id answers it.
CREATE OR REPLACE VIEW run_reports AS
SELECT run_id, status, valid, calls, calls_missing, verdicts, problems, first_problems, labels, started_at, finished_at, getenv('RESULTS_DIR') AS results,
       CASE WHEN p.run_id IS NOT NULL THEN concat(getenv('RESULTS_DIR'), '/dashboard.html') END AS page       -- the file holds the page of the last run that saved one
FROM run_summary LEFT JOIN (SELECT run_id FROM dispatches WHERE step = 'page' AND status = 200 QUALIFY row_number() OVER (ORDER BY logged_at DESC) = 1) p USING (run_id);
