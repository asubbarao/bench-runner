-- Finds where a series of measurements changes level: the moment a machine got slower in the middle of a run, or the commit that made a test slower.
-- It splits a series at its likeliest change, then looks again on both sides, as MongoDB and Hunter (now Apache Otava) do for their nightly benchmarks.
-- The test for one change is Pettitt's (1979). It only ranks the values, so one wild measurement cannot make a change by itself.
--
--   FROM level_changes('my_series')      my_series: any relation with the columns series (any type), place (sorts the values) and value (above 0)
--
-- One row per change: `after_place` is the last place before it, `ratio` the median after it over the median before, up to the next change on either side.
-- `min_change` is how much the level has to move to count (0.05 is 5%), and `chance` how likely such a split is in a series that never changed.
-- About 16 values are the least that can show a change at a chance of 1 in 100, and 24 at 1 in 1000.
CREATE OR REPLACE MACRO level_changes(source, max_chance := 0.001, min_change := 0.05) AS TABLE
WITH RECURSIVE numbered AS MATERIALIZED (
    SELECT series, place, value, row_number() OVER (PARTITION BY series ORDER BY place) AS n FROM query_table(source) WHERE value > 0
), splits AS (                                  -- one row per stretch: its best split, or none
    SELECT series, 1::BIGINT AS from_n, max(n) AS to_n, NULL::BIGINT AS split_n, NULL::DOUBLE AS chance FROM numbered GROUP BY ALL
    UNION ALL
    SELECT series, from_n, to_n, CASE WHEN best_chance <= max_chance AND abs(ln(level_after / level_before)) >= ln(1 + min_change) THEN best_n END AS split_n, best_chance AS chance
    FROM (
        SELECT series, from_n, to_n, best_n, best_chance, median(value) FILTER (n <= best_n) AS level_before, median(value) FILTER (n > best_n) AS level_after
        FROM (
            SELECT *, arg_max(n, abs(lead_of)) OVER whole AS best_n, 2 * exp(-6 * (max(abs(lead_of)) OVER whole) ** 2 / (size ** 3 + size ** 2)) AS best_chance
            FROM (                              -- how far the ranks up to here are from what an even mix would give
                SELECT *, sum(2 * middle_rank - size - 1) OVER (PARTITION BY series, from_n ORDER BY n) AS lead_of
                FROM (
                    SELECT v.*, s.from_n, s.to_n, s.to_n - s.from_n + 1 AS size,
                           rank() OVER (PARTITION BY v.series, s.from_n ORDER BY value) + (count(value) OVER (PARTITION BY v.series, s.from_n, value) - 1) / 2 AS middle_rank
                    FROM (                      -- the whole series first, then both sides of every split found in the last round
                        SELECT series, from_n, to_n FROM splits WHERE split_n IS NULL AND chance IS NULL
                        UNION ALL
                        SELECT series, UNNEST([from_n, split_n + 1]) AS from_n, UNNEST([split_n, to_n]) AS to_n FROM splits WHERE split_n IS NOT NULL
                    ) s JOIN numbered v ON v.series = s.series AND v.n BETWEEN s.from_n AND s.to_n
                    WHERE s.to_n - s.from_n >= 9
                )
            )
            WINDOW whole AS (PARTITION BY series, from_n)
        ) GROUP BY ALL
    )
), found AS (
    SELECT series, split_n, chance, coalesce(lag(split_n) OVER (PARTITION BY series ORDER BY split_n), 0) AS previous_n,
           coalesce(lead(split_n) OVER (PARTITION BY series ORDER BY split_n), 1e15::BIGINT) AS next_n
    FROM splits WHERE split_n IS NOT NULL
)
SELECT f.series, arg_max(place, n) FILTER (n <= split_n) AS after_place, chance, median(value) FILTER (n <= split_n) AS level_before, median(value) FILTER (n > split_n) AS level_after,
       level_after / level_before AS ratio, count(value) FILTER (n <= split_n) AS values_before, count(value) FILTER (n > split_n) AS values_after
FROM found f JOIN numbered v ON v.series = f.series AND v.n > previous_n AND v.n <= next_n GROUP BY ALL;

-- How fast the machine was in every repeat, 1 being its usual speed: the baseline's requests per second against its own median, over all tests at once.
-- The baseline is the same program all along, so when all its tests move together, the machine moved.
CREATE OR REPLACE VIEW machine_speed AS
WITH steady AS (
    SELECT run_id, repeat_no, rps / median(rps) OVER (PARTITION BY run_id, backend, test, connections, server) AS speed
    FROM measurements ANTI JOIN fixed_rates USING (run_id, backend, test, connections)
    WHERE server = against AND all_correct AND ran_alone AND rps > 0
)
SELECT run_id AS series, repeat_no AS place, median(speed) AS value FROM steady GROUP BY ALL;

CREATE OR REPLACE VIEW ratio_series AS
SELECT {run_id: run_id, backend: backend, test: test, connections: connections, server: server} AS series, repeat_no AS place, ratio AS value FROM pairs WHERE ratio IS NOT NULL AND server <> against;

-- The repeats after which the machine ran at another speed, and the tests whose ratio moved within the run. A machine change alone does no harm, because both servers
-- of a pair feel it. It does when ratios move with it: then the run holds two different answers, and its median is neither.
CREATE OR REPLACE VIEW machine_changes AS SELECT * RENAME (series AS run_id, after_place AS after_repeat) FROM level_changes('machine_speed');
CREATE OR REPLACE VIEW ratio_changes AS
SELECT UNNEST(series), after_place AS after_repeat, level_before AS ratio_before, level_after AS ratio_after, chance, values_before, values_after FROM level_changes('ratio_series');

-- Servers of several processes whose load landed on one of them in at least 1 of 5 repeats: over 90% of the CPU time, while the server was busy. The kernel hands each new
-- connection to one process, so a few connections can all end up at the same one. The server then looks slower than it is, and the two rates here say by how much.
-- Only for servers whose setup says how many `processes` they have; a single connection always lands on one, so it is left out. It reads the raw calls, so it works for
-- runs that were saved before this check existed.
CREATE OR REPLACE VIEW uneven_loads AS
WITH counters AS (                              -- CPU ticks of each process, before and after the load
    SELECT run_id, backend, test, connections, server, repeat_no, l.processes,
           list_transform([server_before, server_after], lambda s: list_transform(string_split(s, ') ')[2:], lambda p: string_split(p, ' ')[12]::BIGINT + string_split(p, ' ')[13]::BIGINT)) AS ticks
    FROM calls JOIN server_log l USING (run_id, backend, server) WHERE l.processes > 1 AND connections > 1
), shares AS (
    SELECT * EXCLUDE (ticks), list_transform(list_zip(ticks[1], ticks[2]), lambda t: t[2] - t[1]) AS used, list_max(used) / nullif(list_sum(used), 0) AS busiest_share
    FROM counters WHERE len(ticks[1]) = len(ticks[2])
)
SELECT run_id, backend, test, connections, server, any_value(processes) AS processes, count(busiest_share) AS repeats, count(busiest_share) FILTER (busiest_share > 0.9) AS uneven_repeats,
       median(rps) FILTER (busiest_share > 0.9) AS uneven_rps, median(rps) FILTER (busiest_share < 0.6) AS even_rps      -- the second is NULL when no repeat was even
FROM shares JOIN measurements USING (run_id, backend, test, connections, server, repeat_no) WHERE rps > 0
GROUP BY ALL HAVING uneven_repeats > 0 AND uneven_repeats >= repeats / 5 AND median(server_cores_used) > 0.5;

-- One row per run whose machine changed speed: where, by how much, and how many tests' ratios moved during the run.
CREATE OR REPLACE VIEW steadiness AS
WITH moved AS (
    SELECT run_id, count(DISTINCT (backend, test, connections, server)) AS ratios_moved FROM ratio_changes GROUP BY ALL
), compared AS (
    SELECT series.run_id AS run_id, count(DISTINCT series) AS ratios FROM ratio_series GROUP BY ALL
), changed AS (
    SELECT run_id, array_agg({after_repeat: after_repeat, ratio: round(ratio, 2)} ORDER BY after_repeat) AS machine_changes FROM machine_changes GROUP BY ALL
)
SELECT run_id, coalesce(machine_changes, []) AS machine_changes, coalesce(ratios_moved, 0) AS ratios_moved, ratios FROM compared LEFT JOIN changed USING (run_id) LEFT JOIN moved USING (run_id);
