-- After run.sql: the answer, anything that went wrong, and one line of JSON for whoever started the run.
COPY (FROM run_summary SEMI JOIN settings USING (run_id)) TO (concat(getenv('RESULTS_DIR'), '/run_summary')) (FORMAT parquet, PARTITION_BY (run_id), OVERWRITE_OR_IGNORE);
-- With --max-slower: the tests whose whole range lies further below the baseline than that, and those that could not be judged. A check must not pass because of the second kind.
CREATE OR REPLACE TEMP VIEW held_to_limit AS
SELECT c.*, limit_percent, coalesce(slower_by_at_least > limit_percent / 100, false) AS too_slow, verdict IN ('too few repeats', 'no baseline', 'not valid') AS not_judged
FROM comparison c SEMI JOIN settings USING (run_id) CROSS JOIN (SELECT nullif(getenv('MAX_SLOWER'), '')::DOUBLE AS limit_percent)
WHERE verdict NOT IN ('baseline', 'same answer') AND limit_percent IS NOT NULL;

SELECT backend, test, connections, server, requests_per_s, against_requests_per_s, ratio, ratio_low, ratio_high, verdict, repeats, judged_on
FROM comparison SEMI JOIN settings USING (run_id) WHERE verdict <> 'baseline';
.mode list
.headers off
SELECT concat('Note: ', note) FROM run_notes SEMI JOIN settings USING (run_id);
SELECT concat('Problem: ', concat_ws(', ', step, nullif(backend, 'main'), server, test, connections || ' connections', 'repeat ' || repeat_no), ': ', problem) FROM problems SEMI JOIN settings USING (run_id);
SELECT format('Too slow: {}{}, {} connections: {} did {:.0f}% worse in {}, and at least {:.1f}%. The limit is {}%.', CASE WHEN backend <> 'main' THEN concat(backend, ', ') ELSE '' END, test, connections, server,
              100 * (1 - ratio), judged_on, 100 * slower_by_at_least, limit_percent::VARCHAR)
FROM held_to_limit WHERE too_slow ORDER BY ratio;
SELECT concat('Not judged: ', concat_ws(', ', nullif(backend, 'main'), test, connections || ' connections', server), ': ', verdict) FROM held_to_limit WHERE not_judged;
SELECT to_json(r)
FROM (SELECT r.*, l.* FROM run_reports r SEMI JOIN settings USING (run_id) CROSS JOIN (
          SELECT nullif(getenv('MAX_SLOWER'), '')::DOUBLE AS max_slower_percent, count_if(not_judged) AS not_judged,
                 coalesce(array_agg({backend: backend, test: test, connections: connections, server: server, ratio: ratio, slower_by_at_least: slower_by_at_least} ORDER BY ratio) FILTER (too_slow), []) AS too_slow FROM held_to_limit) l) r;
