-- Tests with several `rates` make a ladder: the same requests at a higher and higher fixed rate, the same rates for every server. At full speed a slow server gets fewer
-- requests, which hides how long its clients would wait. On a ladder every server gets the same traffic, and one that falls behind shows it. Load after log.sql.
-- One row per rate and server. `kept_up` is false when it answered less than 95% of the rate.
CREATE OR REPLACE VIEW ladder_steps AS
SELECT m.run_id, m.backend, regexp_replace(m.test, ' at \d+/s$', '') AS ladder, m.connections, m.server, m.against, r.rate, median(m.rps) AS answered_per_s, answered_per_s >= 0.95 * any_value(r.rate) AS kept_up,
       median(m.p50_ms) AS p50_ms, median(m.p99_ms) AS p99_ms, median(m.cpu_us_per_request) AS cpu_us, median(m.server_cores_used) AS server_cores, median(m.load_generator_busy) AS load_busy, count(m.repeat_no) AS repeats,
       sum(m.requests) AS requests, sum(coalesce(list_sum(map_values(m.statuses)), 0) - m.requests + coalesce(list_sum(map_values(m.errors)), 0)) AS failed
FROM measurements m JOIN fixed_rates r USING (run_id, backend, test, connections)
WHERE regexp_matches(m.test, ' at \d+/s$') AND m.sample_status IS NOT NULL GROUP BY ALL;

-- The highest rate each server held, with every lower rate held too: FROM capacity(limit_ms := 10) also asks for a 99th percentile of at most 10 ms.
-- `at_least` is true when it held the whole ladder, so that its real limit is higher. NULL means that it failed the first rate.
CREATE OR REPLACE MACRO capacity(limit_ms := 1e9) AS TABLE
WITH held AS (
    SELECT *, bool_and(kept_up AND p99_ms <= limit_ms) OVER (PARTITION BY run_id, backend, ladder, connections, server ORDER BY rate) AS held_so_far FROM ladder_steps
)
SELECT run_id, backend, ladder, connections, server, max(rate) FILTER (held_so_far) AS holds_per_s, bool_and(held_so_far) AS at_least,
       arg_max(p99_ms, rate) FILTER (held_so_far) AS p99_ms, arg_max(cpu_us, rate) FILTER (held_so_far) AS cpu_us FROM held GROUP BY ALL;

-- What else to know about a run, in sentences: a machine that changed speed, comparisons that moved, loads that landed on one process, and what each server held on a ladder.
CREATE OR REPLACE VIEW run_notes AS
SELECT run_id, concat('The machine ran ', round(100 * abs(ratio - 1))::INTEGER, '% ', CASE WHEN ratio < 1 THEN 'slower' ELSE 'faster' END, ' after repeat ', after_repeat) AS note FROM machine_changes
UNION ALL
SELECT run_id, concat('The ratio of ', ratios_moved, ' of ', ratios, ' comparisons moved during the run: see ratio_changes') AS note FROM steadiness WHERE ratios_moved > 0
UNION ALL
SELECT run_id, concat(test, ' (', backend, ', ', connections, ' connections): one of the ', processes, ' processes of ', server, ' did nearly all the work in ', uneven_repeats, ' of ', repeats, ' repeats',
                      CASE WHEN even_rps IS NOT NULL THEN concat(', at ', round(uneven_rps, 1), ' requests per second instead of ', round(even_rps, 1)) END) AS note FROM uneven_loads
UNION ALL
SELECT run_id, concat_ws(', ', concat(ladder, ' (', backend), concat(connections, ' connections): ', server, ' ',
                         CASE WHEN holds_per_s IS NULL THEN 'fell behind at the lowest rate' ELSE concat('held ', holds_per_s, ' requests per second', CASE WHEN at_least THEN ', the highest rate asked for' END) END)) AS note FROM capacity();
