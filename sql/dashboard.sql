-- The results dashboard: one page per run, built from the runner's own tables, so it shows a new run as soon as its rows are there.
-- Load after log.sql and profile_log.sql, with tera and quickjs. SQL finds every number, templates/charts.tera draws them
-- (quickjs), templates/page.tera is the frame that the live view shares.
--   GET /             the latest run that compares a server with its baseline (a tuning run does not: it gets a section on every page)
--   GET /?run=<id>    any other run
-- dashboard_files.sql points it at the Parquet copies instead, and dashboard_page.sql saves one run's page as a file.
-- The names on every page. Old runs keep their names when a setup drops a server or a backend.
-- A variant takes the name of its server: 'api, 8 threads' reads 'My API, 8 threads'.
CREATE OR REPLACE VIEW shown_servers AS
WITH known AS (
    SELECT DISTINCT server FROM server_log UNION SELECT server FROM servers
), split AS (
    SELECT server AS full_name, string_split(server, ', ') AS words, words[1] AS server FROM known
), alone AS (                                   -- servers that were only ever compared with themselves
    SELECT server AS full_name, bool_and(against = server) AS alone FROM calls GROUP BY ALL
)
SELECT full_name AS server, coalesce(role, CASE WHEN alone THEN 'baseline' ELSE 'subject' END) AS role,
       array_to_string(list_prepend(coalesce(title, concat(upper(server[1]), server[2:])), words[2:]), ', ') AS title, len(words) > 1 AS is_variant
FROM split LEFT JOIN server_roles USING (server) LEFT JOIN alone USING (full_name);

-- The title is empty when there is one kind of backend and nobody named it: then no page mentions it.
CREATE OR REPLACE VIEW shown_backends AS
WITH known AS (
    SELECT DISTINCT backend FROM server_log UNION SELECT backend FROM servers
), named AS (
    SELECT NULL::VARCHAR AS backend, NULL::VARCHAR AS title, NULL::VARCHAR AS family, NULL::INTEGER AS place WHERE false UNION ALL BY NAME FROM project_backends
)
SELECT backend, coalesce(title, CASE WHEN count(backend) OVER () = 1 THEN '' ELSE concat(upper(backend[1]), backend[2:]) END) AS title,
       coalesce(family, backend) AS family, row_number() OVER (ORDER BY place NULLS LAST, backend) AS place
FROM known LEFT JOIN named USING (backend);

-- What the text calls the two sides: the setup's words, or else the title of the one server that has the part.
CREATE OR REPLACE VIEW page_names AS
WITH parts AS (
    SELECT role, CASE WHEN count(DISTINCT title) = 1 THEN any_value(title) END AS title FROM shown_servers WHERE NOT is_variant GROUP BY ALL
)
SELECT p.title, p.about, coalesce(p.subject, s.title, 'the server') AS subject, coalesce(p.baseline, b.title, 'the baseline') AS baseline
FROM project_facts p LEFT JOIN parts s ON s.role = 'subject' LEFT JOIN parts b ON b.role = 'baseline';

-- What each change did to the speed. A change is a row of the setup's project_fixes and a run that had both builds in it, side by side:
-- the subject without the change and the candidate with it. The numbers come from the run, so a new change needs one row and one run.
-- `kind` is 'fix', 'setback' (a change that cost speed), 'benchmark' (the measurement changed, not the server) or 'total' (all changes
-- at once); `measure` is what the change was for, 'speed' or 'memory'; `pull_request` is a link.
CREATE OR REPLACE VIEW fixes AS
SELECT * REPLACE (coalesce(kind, 'fix') AS kind, coalesce(measure, 'speed') AS measure)
FROM (SELECT NULL::VARCHAR AS run_id, NULL::VARCHAR AS kind, NULL::VARCHAR AS measure, NULL::VARCHAR AS pull_request, NULL::VARCHAR AS title, NULL::VARCHAR AS story WHERE false
      UNION ALL BY NAME FROM project_fixes);

-- One row per fix and test: the build with the change against the build without it, from the pairs of each repeat, with the same
-- 95% range as `comparison`. Above 1 is better: more requests per second, a lower 99th percentile at a fixed rate, or less memory.
CREATE OR REPLACE VIEW fix_effects AS
WITH both_builds AS (
    SELECT run_id, backend, test, connections, w.server AS candidate, o.server AS subject, f.measure, coalesce(r.reached, false) AS fixed_rate,
           CASE WHEN f.measure = 'memory' THEN o.memory_mb / w.memory_mb WHEN fixed_rate THEN o.p99_ms / w.p99_ms ELSE w.rps / o.rps END AS gain,
           CASE WHEN f.measure = 'memory' THEN o.memory_mb WHEN fixed_rate THEN o.p99_ms ELSE o.rps END AS value_before,
           CASE WHEN f.measure = 'memory' THEN w.memory_mb WHEN fixed_rate THEN w.p99_ms ELSE w.rps END AS value_after
    FROM fixes f JOIN measurements w USING (run_id) JOIN measurements o USING (run_id, backend, test, connections, repeat_no)
    LEFT JOIN fixed_rates r USING (run_id, backend, test, connections)
    SEMI JOIN (FROM shown_servers WHERE role = 'candidate' AND NOT is_variant) c ON c.server = w.server
    SEMI JOIN (FROM shown_servers WHERE role = 'subject' AND NOT is_variant) s ON s.server = o.server
    WHERE w.all_correct AND o.all_correct AND w.rps IS NOT NULL
), summed AS (
    SELECT run_id, backend, test, connections, candidate, subject, fixed_rate, CASE WHEN measure = 'memory' THEN 'MB' WHEN fixed_rate THEN 'ms, 99th percentile' ELSE 'requests per second' END AS unit,
           count(gain) AS repeats, median(gain) AS gain, median(value_before) AS value_before, median(value_after) AS value_after,
           array_agg(gain ORDER BY gain) AS gains, greatest(1, floor(count(gain) / 2 - 0.98 * sqrt(count(gain))))::INTEGER AS low_rank
    FROM both_builds GROUP BY ALL HAVING count(gain) >= 6
)
SELECT s.* EXCLUDE (gains, low_rank), gains[low_rank] AS gain_low, gains[-low_rank] AS gain_high,
       CASE WHEN gain_low > 1 THEN 'better' WHEN gain_high < 1 THEN 'worse' ELSE 'no clear change' END AS verdict,
       o.ratio AS ratio_before, w.ratio AS ratio_after
FROM summed s
LEFT JOIN comparison o ON o.run_id = s.run_id AND o.backend = s.backend AND o.test = s.test AND o.connections = s.connections AND o.server = s.subject
LEFT JOIN comparison w ON w.run_id = s.run_id AND w.backend = s.backend AND w.test = s.test AND w.connections = s.connections AND w.server = s.candidate;
-- One row per test and server that was measured under load: the medians over its repeats. Up to 12 repeats are kept one by one.
CREATE OR REPLACE VIEW server_speeds AS
WITH measured AS (
    SELECT m.*, r.rate, r.missed_by, coalesce(r.reached, false) AS fixed_rate, CASE WHEN fixed_rate THEN p99_ms ELSE rps END AS shown,
           coalesce(list_sum(map_values(statuses)), 0) - requests + coalesce(list_sum(map_values(errors)), 0) AS failed
    FROM measurements m LEFT JOIN fixed_rates r USING (run_id, backend, test, connections) WHERE rps IS NOT NULL
)
SELECT run_id, backend, test, connections, server, against, any_value(rate) AS rate, any_value(missed_by) AS missed_by, bool_or(fixed_rate) AS fixed_rate, median(rps) AS rps, median(p50_ms) AS p50_ms, median(p90_ms) AS p90_ms, median(p99_ms) AS p99_ms,
       median(p999_ms) AS p999_ms, max(max_ms) AS max_ms, median(cpu_us_per_request) AS cpu_us, median(memory_mb) AS memory_mb, max(memory_growth_mb) AS memory_growth_mb,
       sum(failed) AS failed, sum(requests) AS requests, max(finished_at) AS finished_at, quantile_cont(shown, [0, 0.25, 0.5, 0.75, 1]) AS spread,
       CASE WHEN count(shown) <= 12 THEN array_agg(shown ORDER BY repeat_no) END AS repeats, first(load_command ORDER BY repeat_no) AS load_command
FROM measured GROUP BY ALL;

-- Each server beside its baseline. The ratio, its 95% range and the verdict are `comparison`'s; `course` is the ratio of every repeat, in order.
CREATE OR REPLACE VIEW speeds_against_baseline AS
SELECT s.*, course, u.processes, u.uneven_repeats, u.uneven_rps, u.even_rps, c.ratio, c.ratio_low, c.ratio_high, c.difference_under, c.verdict, c.not_valid_because, c.pairs_won, c.repeats AS repeats_done, c.failed_repeats
FROM server_speeds s JOIN comparison c USING (run_id, backend, test, connections, server)
LEFT JOIN (SELECT run_id, backend, test, connections, server, array_agg(round(ratio, 2) ORDER BY repeat_no) AS course FROM pairs WHERE ratio IS NOT NULL GROUP BY ALL) USING (run_id, backend, test, connections, server)
LEFT JOIN (SELECT * EXCLUDE (repeats) FROM uneven_loads) u USING (run_id, backend, test, connections, server)
WHERE NOT ends_with(server, ' threads') AND c.verdict <> 'no baseline';     -- a tuning run has no baseline beside each server

-- The full runs in order: every test at least 50 times, and a fifth or more of the tests of the largest run. Smaller runs answer one question each
-- and are left out. A build whose version names no commit is called by the commit in its label.
CREATE OR REPLACE VIEW milestones AS
WITH results AS (
    SELECT s.* REPLACE (max(s.finished_at) OVER (PARTITION BY s.run_id) AS finished_at), r.started_at, string_split(string_split(l.version, ', ')[1], ' ') AS words, coalesce(nullif(words[2], ''), nullif(regexp_extract(l.label, '\b[0-9a-f]{7,40}\b'), ''), words[1], '') AS build
    FROM speeds_against_baseline s JOIN runs r USING (run_id) JOIN server_log l USING (run_id, backend, server) JOIN shown_servers n USING (server)
    WHERE n.role IN ('subject', 'candidate') AND s.rate IS NULL AND s.repeats_done >= 50 AND s.verdict <> 'not valid' AND s.ratio IS NOT NULL
), sizes AS (
    SELECT run_id, count(DISTINCT (backend, test, connections)) AS tests FROM results GROUP BY ALL
)
SELECT r.* EXCLUDE (words), dense_rank() OVER (ORDER BY started_at, server) AS milestone
FROM results r SEMI JOIN (FROM sizes QUALIFY tests >= max(tests) OVER () / 5) USING (run_id);

-- How many request handlers suit each server: the newest tuning run, one row per test, server and total handlers.
CREATE OR REPLACE VIEW tuning AS
SELECT s.run_id, r.started_at, l.version, l.label, s.backend, s.test, s.connections, string_split(s.server, ', ')[1] AS server, l.processes * l.threads AS handlers, s.rps, s.p99_ms
FROM server_speeds s JOIN server_log l USING (run_id, backend, server) JOIN runs r USING (run_id)
WHERE ends_with(s.server, ' threads') AND NOT contains(s.load_command, '--latency-correction')
QUALIFY r.started_at = max(r.started_at) OVER ();

-- How far a run is, and why it is only preliminary. A problem that touches 1 measurement in 20 or fewer is not a reason.
CREATE OR REPLACE VIEW run_doubts AS
WITH unequal AS (                               -- runs made with --until-clear are complete when every test is settled or has all its repeats
    SELECT r.run_id, bool_and(s.repeats IS NOT NULL OR c.repeats >= r.settings.repeats) AS enough
    FROM runs r JOIN comparison c USING (run_id) LEFT JOIN settled_tests s USING (run_id, backend, test, connections) WHERE r.until_clear AND c.judged_on IS NOT NULL GROUP BY ALL
), facts AS (
    SELECT r.run_id, r.settings.repeats AS planned, CASE WHEN any_value(u.run_id) IS NOT NULL AND bool_and(u.enough) THEN any_value(r.settings.repeats) ELSE max(m.repeat_no) END AS done, nullif(regexp_extract(r.machine, 'CPU\(s\):\s+(\d+)', 1), '')::INTEGER AS cores,
           round(100 * avg((m.stolen_cpu_s > 0.1)::INTEGER)) AS robbed, round(100 * avg((m.load_generator_busy > 0.95)::INTEGER)) AS load_bound
    FROM runs r JOIN measurements m USING (run_id) LEFT JOIN unequal u USING (run_id) GROUP BY ALL
)
SELECT run_id, planned, done, {machine_changes: machine_changes, ratios_moved: ratios_moved, ratios: ratios} AS steadiness, list_filter([
    CASE WHEN planned < 6 THEN concat('each test ran ', CASE planned WHEN 1 THEN 'once' ELSE concat(planned, ' times') END, ', which is too few to judge') END,
    CASE WHEN cores <= 4 THEN concat('the servers and the load shared one ', cores, '-core machine') END,
    CASE WHEN robbed > 5 THEN concat('the host took CPU time away during ', robbed::INTEGER, '% of the measurements') END,
    CASE WHEN load_bound > 5 THEN concat('the load generator was at its limit in ', load_bound::INTEGER, '% of the measurements') END,
    CASE WHEN len(machine_changes) > 0 THEN concat('the machine changed speed after repeat ', array_to_string(list_transform(machine_changes, lambda c: concat(c.after_repeat, ' (', round(100 * abs(c.ratio - 1))::INTEGER, '% ', CASE WHEN c.ratio < 1 THEN 'slower)' ELSE 'faster)' END)), ', then ')) END,
    CASE WHEN ratios_moved > ratios / 20 THEN concat('the comparison itself moved during the run in ', ratios_moved, ' of ', ratios, ' tests, so look at them before and after') END,
    CASE WHEN uneven_tests > 0 THEN concat('in ', uneven_tests, CASE uneven_tests WHEN 1 THEN ' test' ELSE ' tests' END, ' one process of a server did nearly all the work, which makes it look slower than it is') END
], lambda reason: reason IS NOT NULL) AS doubts
FROM facts LEFT JOIN steadiness USING (run_id) LEFT JOIN (SELECT run_id, count(DISTINCT (backend, test, connections)) AS uneven_tests FROM uneven_loads GROUP BY ALL) USING (run_id);

-- Everything one page shows, as one JSON document per run.
CREATE OR REPLACE VIEW dashboard_data AS
WITH tests_of_run AS (
    SELECT run_id, backend, test, connections, fixed_rate, rate, missed_by,
           array_agg({server: server, ratio: ratio, low: ratio_low, high: ratio_high, under: difference_under, uneven: CASE WHEN uneven_repeats > 0 THEN {repeats: uneven_repeats, processes: processes, rps: uneven_rps, even_rps: even_rps} END, verdict: verdict, why: not_valid_because, won: pairs_won, done: repeats_done, failed_repeats: failed_repeats, rps: rps, p50: p50_ms, p90: p90_ms, p99: p99_ms,
                      p999: p999_ms, max: max_ms, cpu: cpu_us, memory: memory_mb, growth: memory_growth_mb, failed: failed, requests: requests, spread: spread, repeats: repeats, course: CASE WHEN role IN ('subject', 'candidate') THEN course END, command: load_command} ORDER BY server) AS servers,
           max(ratio) FILTER (WHERE role IN ('subject', 'candidate')) AS subject_ratio, coalesce(any_value(area), 'tests') AS area      -- an old test that the setup no longer has
    FROM (FROM speeds_against_baseline WHERE NOT (rate IS NOT NULL AND ends_with(test, concat(' at ', rate, '/s')))) JOIN shown_servers USING (server) LEFT JOIN (SELECT DISTINCT test, area FROM tests) USING (test) GROUP BY ALL
), speed_tests AS (
    SELECT run_id, array_agg(t ORDER BY backend, fixed_rate, subject_ratio DESC, test, connections) AS tests FROM tests_of_run t GROUP BY ALL
), answer_tests AS (
    SELECT run_id, array_agg({backend: backend, test: test, server: server, verdict: verdict} ORDER BY test, backend, server) AS answers
    FROM comparison JOIN shown_servers USING (server) WHERE requests_per_s IS NULL AND role IN ('subject', 'candidate') GROUP BY ALL
), servers_of_run AS (
    SELECT run_id, array_agg({server: server, version: version, label: label} ORDER BY server) AS servers
    FROM (SELECT DISTINCT run_id, server, version, label FROM server_log) GROUP BY ALL
), problems_of_run AS (
    SELECT run_id, array_agg({step: step, backend: backend, server: server, test: test, problem: problem}) AS problems
    FROM (SELECT DISTINCT run_id, step, backend, server, test, problem FROM problems) GROUP BY ALL
), milestones_counted AS (
    SELECT milestone, run_id, build, strftime(timezone('UTC', finished_at), '%-d %b') AS day, min(repeats_done) AS repeats, count(ratio) AS tests,
           count_if(verdict = 'faster') AS faster, count_if(verdict = 'slower') AS slower
    FROM milestones GROUP BY ALL
), milestone_list AS (
    SELECT array_agg(m ORDER BY milestone) AS milestones FROM milestones_counted m
), journeys AS (                                -- one test through all full runs
    SELECT backend, test, connections, array_agg({milestone: milestone, ratio: round(ratio, 2), verdict: verdict, rps: round(rps)} ORDER BY milestone) AS steps
    FROM milestones GROUP BY ALL
), journey_list AS (
    SELECT array_agg(j ORDER BY backend, test, connections) AS journeys FROM journeys j
), changes AS (                                 -- what each fix did, test by test
    SELECT f.*, r.started_at, strftime(timezone('UTC', r.started_at), '%-d %b') AS day, max(e.repeats) AS repeats,
           array_agg({backend: e.backend, test: e.test, connections: e.connections, unit: e.unit, gain: round(e.gain, 3), low: round(e.gain_low, 2), high: round(e.gain_high, 2), verdict: e.verdict,
                      value_before: e.value_before, value_after: e.value_after, ratio_before: e.ratio_before, ratio_after: e.ratio_after} ORDER BY e.gain DESC) AS effects
    FROM fixes f JOIN fix_effects e USING (run_id) JOIN runs r USING (run_id) GROUP BY ALL
), change_list AS (
    SELECT array_agg(c ORDER BY started_at) AS changes FROM changes c
), newest_profiles AS (                         -- where the time goes was measured in runs of its own
    FROM layer_time JOIN runs USING (run_id) SELECT layer_time.*, started_at
    QUALIFY started_at = max(started_at) OVER (PARTITION BY backend)
), profiled AS (
    SELECT array_agg({run: p.run_id, version: l.version, build: l.label, server: p.server, backend: p.backend, test: p.test, connections: p.connections, layer: p.layer, us: p.us_per_request}) AS profile
    FROM newest_profiles p JOIN server_log l USING (run_id, backend, server)
), newest_flames AS (                          -- boxes narrower than 1 part in 400 are left out: nobody can point at them
    FROM flame_boxes JOIN runs USING (run_id) SELECT flame_boxes.*, started_at
    WHERE width_us > total_us / 400
    QUALIFY started_at = max(started_at) OVER (PARTITION BY backend)
), flames AS (
    SELECT b.backend, b.test, b.connections, b.server, l.version, l.label AS build, b.total_us,
           array_agg({d: depth, x: round(starts_us, 1), w: round(width_us, 1), n: frame, l: layer} ORDER BY depth, starts_us) AS boxes
    FROM newest_flames b JOIN server_log l USING (run_id, backend, server) GROUP BY ALL
), flame_list AS (
    SELECT array_agg(f ORDER BY backend, test, connections, server DESC) AS flames FROM flames f
), parts AS (
    SELECT array_agg(g ORDER BY place) AS groups FROM layer_groups g
), tuned AS (
    SELECT array_agg(t ORDER BY backend, test, connections, server, handlers) AS tuning FROM tuning t
), server_list AS (
    SELECT array_agg({server: server, role: role, title: title}) AS roles FROM shown_servers WHERE NOT is_variant
), backend_list AS (                            -- a run of one backend of several still says which one
    SELECT array_agg(b ORDER BY place) AS backends FROM shown_backends b
), area_list AS (                               -- in the order of the setup's tests
    SELECT array_agg(area ORDER BY place) AS areas FROM (SELECT area, min(place) AS place FROM (SELECT area, row_number() OVER () AS place FROM tests) GROUP BY ALL)
), speeds_of_run AS (                          -- how fast the machine was in every repeat
    SELECT series AS run_id, array_agg({n: place, v: round(value, 3)} ORDER BY place) AS speeds FROM machine_speed GROUP BY ALL
), ladders_of_run AS (
    SELECT run_id, array_agg({backend: backend, test: ladder, connections: connections, server: server, rate: rate, answered: answered_per_s, kept_up: kept_up, p50: p50_ms, p99: p99_ms, repeats: repeats, requests: requests, failed: failed} ORDER BY backend, ladder, connections, server, rate) AS ladders
    FROM ladder_steps GROUP BY ALL
), trace_list AS (
    SELECT array_agg(t ORDER BY backend, test, connections, server) AS traces FROM newest_traces t
), other_runs AS (
    SELECT array_agg({run: run_id, started: strftime(started_at, '%-d %b %Y, %H:%M')} ORDER BY started_at DESC) AS runs FROM runs SEMI JOIN speed_tests USING (run_id)
)
SELECT r.run_id, r.started_at, to_json({project: n, roles: w.roles, backends: b.backends, areas: e.areas, run: r.run_id, started: strftime(timezone('UTC', r.started_at), '%-d %b %Y, %H:%M UTC'), settings: r.settings, machine: r.machine, versions: r.versions,
       rig: r.rig_commit, steadiness: d.steadiness, machine_speed: v.speeds, ladders: l.ladders, traces: y.traces, until_clear: r.until_clear, planned: d.planned, done: d.done, doubts: d.doubts, servers: s.servers, tests: t.tests, answers: a.answers, problems: p.problems, milestones: h.milestones, journeys: j.journeys, changes: c.changes, flames: x.flames, groups: g.groups, profile: f.profile, tuning: u.tuning, runs: o.runs}) AS data
FROM (FROM runs SEMI JOIN speeds_against_baseline USING (run_id)) r LEFT JOIN speed_tests t USING (run_id) JOIN run_doubts d USING (run_id) JOIN servers_of_run s USING (run_id)
LEFT JOIN answer_tests a USING (run_id) LEFT JOIN problems_of_run p USING (run_id)
LEFT JOIN speeds_of_run v USING (run_id) LEFT JOIN ladders_of_run l USING (run_id) CROSS JOIN trace_list y
CROSS JOIN milestone_list h CROSS JOIN journey_list j CROSS JOIN change_list c CROSS JOIN flame_list x CROSS JOIN parts g CROSS JOIN profiled f CROSS JOIN tuned u CROSS JOIN other_runs o
CROSS JOIN page_names n CROSS JOIN server_list w CROSS JOIN backend_list b CROSS JOIN area_list e;

-- `nav` holds the links that only work when the runner serves the page; dashboard_page.sql leaves them out of the saved copy.
CREATE OR REPLACE VIEW dashboard_pages AS
WITH drawn AS (
    SELECT run_id, started_at, concat(quickjs(render('charts.tera', {data: data::VARCHAR})),
                                       render('results_client.tera', '{}')) AS body
    FROM dashboard_data
)
SELECT run_id, started_at, body, '<a href="/" aria-current="page">Results</a><a href="/live">Live</a>' AS nav FROM drawn;

CREATE OR REPLACE ROUTE dashboard GET '/' EMPTY STATUS 404 BODY '{"detail":"No finished run with that name"}'
  PARAM run VARCHAR DEFAULT ''
  AS WITH picked AS (
      SELECT run_id FROM runs SEMI JOIN speeds_against_baseline USING (run_id)
      WHERE run_id = coalesce(nullif($run, ''), run_id) QUALIFY row_number() OVER (ORDER BY started_at DESC) = 1
  )
  SELECT render('page.tera', {title: title, project: title, about: about, nav: nav, body: body}) AS html
  FROM dashboard_pages CROSS JOIN project_facts SEMI JOIN picked USING (run_id);
