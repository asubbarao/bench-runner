-- What the profiler logs: one table beside those in log.sql, with the same key, and the views that read it. Every time is CPU
-- time in microseconds per request, so servers and tests compare.
CREATE TABLE IF NOT EXISTS profiles (       -- one row per profiled load: what oha said, what perf counted, and the stacks it sampled
    run_id VARCHAR, backend VARCHAR, test VARCHAR, connections INTEGER, server VARCHAR, repeat_no INTEGER,
    started_at TIMESTAMPTZ, finished_at TIMESTAMPTZ, expected VARCHAR, load_command VARCHAR, sample_hz INTEGER, sampled_s INTEGER,
    load_json VARCHAR, counts STRUCT(event VARCHAR, "counter-value" VARCHAR)[], stacks STRUCT(frames VARCHAR[], samples BIGINT)[],
    PRIMARY KEY (run_id, backend, test, connections, server, repeat_no));

-- One row per profiled load, as numbers. `times_unprofiled` is how much of its speed the server kept: its rate while profiled over
-- the median rate that the same binary reached in `measurements`, or NULL if that was never measured.
CREATE OR REPLACE VIEW profiled_loads AS
WITH parsed AS (
    SELECT * EXCLUDE (load_json, stacks), list_sum(list_transform(stacks, lambda s: s.samples)) AS samples,
           from_json(nullif(load_json, ''), '{"summary":{"total":"DOUBLE"},"latencyPercentiles":"MAP(VARCHAR, DOUBLE)","statusCodeDistribution":"MAP(VARCHAR, BIGINT)","errorDistribution":"MAP(VARCHAR, BIGINT)"}') AS report
    FROM profiles
), counted AS (
    SELECT * EXCLUDE (report, counts), report.statusCodeDistribution AS statuses, report.errorDistribution AS errors, statuses[expected] AS requests,
           requests / report.summary.total AS rps, report.latencyPercentiles['p50'] * 1000 AS p50_ms,
           map_keys(statuses) = [expected] AND cardinality(coalesce(errors, MAP {})) = 0 AS all_correct,
           map_from_entries(list_transform(counts, lambda c: (replace(c.event, 'syscalls:sys_enter_', ''), c."counter-value"::DOUBLE / requests))) AS per_request
    FROM parsed
), unprofiled AS (
    SELECT l.binary_sha256, m.backend, m.test, m.connections, m.server, median(m.rps) AS rps
    FROM measurements m JOIN server_log l USING (run_id, backend, server) GROUP BY ALL
)
SELECT c.*, c.rps / u.rps AS times_unprofiled
FROM counted c JOIN server_log l USING (run_id, backend, server)
LEFT JOIN unprofiled u ON u.binary_sha256 = l.binary_sha256 AND u.backend = c.backend AND u.test = c.test AND u.connections = c.connections AND u.server = c.server;

-- What each part of a request looks like in a stack, as the setup's rules say. A sample belongs to the matching frame nearest the end of its stack,
-- so time in malloc under a parser counts as parsing. Where two rules match one function, the later rule wins.
CREATE OR REPLACE VIEW layers AS SELECT layer, frame FROM project_layers;

-- What the last frame of a stack was doing, whatever layer it is in.
CREATE OR REPLACE VIEW leaf_kinds AS
SELECT UNNEST([
    {kind: 'memory', frame: '^(malloc|calloc|realloc|cfree|free|_int_|operator new|operator delete|unlink_chunk|sysmalloc|tcache|je_)'},
    {kind: 'copy', frame: '^(__mem|mem)(cpy|move|set|cmp)'},
    {kind: 'lock', frame: 'pthread_mutex|futex'}
], recursive := true);

-- One row per different stack, with each frame cut down to its function name. The samples give each stack its share of the
-- CPU time that perf counted, so a sample that perf lost does not make a request look cheaper.
CREATE OR REPLACE VIEW profiled_stacks AS
WITH stacks AS (
    SELECT run_id, backend, test, connections, server, repeat_no, UNNEST(stacks, recursive := true), generate_subscripts(stacks, 1) AS stack_id FROM profiles
)
SELECT s.* REPLACE (list_transform(frames, lambda f: regexp_replace(replace(f, '(anonymous namespace)', 'anon'), '[(\[].*$', '')) AS frames),
       1000 * l.per_request['task-clock'] * s.samples / l.samples AS us_per_request
FROM stacks s JOIN profiled_loads l USING (run_id, backend, test, connections, server, repeat_no);

-- The layer of every function name that has one. The later rule wins where two match.
CREATE OR REPLACE VIEW frame_layers AS
SELECT f.frame, arg_max(l.layer, l.rule) AS layer
FROM (SELECT DISTINCT UNNEST(frames) AS frame FROM profiled_stacks) f
JOIN (SELECT *, row_number() OVER () AS rule FROM layers) l ON regexp_matches(f.frame, l.frame)
GROUP BY ALL;

-- Where each request's CPU time goes, by layer. `memory_us` is the part of it spent allocating and freeing.
CREATE OR REPLACE VIEW layer_time AS
WITH frames AS (
    SELECT * EXCLUDE (frames), frames[-1] AS leaf, UNNEST(frames) AS frame, generate_subscripts(frames, 1) AS depth
    FROM profiled_stacks
), placed AS (
    SELECT run_id, backend, test, connections, server, repeat_no, stack_id, us_per_request, leaf,
           coalesce(arg_max(k.layer, depth), 'other') AS layer
    FROM frames LEFT JOIN frame_layers k USING (frame) GROUP BY ALL
), summed AS (
    SELECT run_id, backend, test, connections, server, repeat_no, layer, sum(us_per_request) AS us_per_request,
           coalesce(sum(us_per_request) FILTER (WHERE k.kind = 'memory'), 0) AS memory_us
    FROM placed p LEFT JOIN leaf_kinds k ON regexp_matches(p.leaf, k.frame) GROUP BY ALL
)
SELECT *, 100 * us_per_request / sum(us_per_request) OVER (PARTITION BY run_id, backend, test, connections, server, repeat_no) AS percent
FROM summed;

-- CPU time by function: `self_us` in the function itself, `total_us` including everything it called.
CREATE OR REPLACE VIEW function_time AS
WITH calls AS (
    SELECT * EXCLUDE (frames), frames[-1] AS leaf, UNNEST(list_distinct(frames)) AS function FROM profiled_stacks
)
SELECT run_id, backend, test, connections, server, repeat_no, function, sum(us_per_request) AS total_us,
       coalesce(sum(us_per_request) FILTER (WHERE leaf = function), 0) AS self_us
FROM calls GROUP BY ALL;

-- Counts per request over the whole load: `task-clock` is CPU milliseconds, the rest are events and system calls.
-- For a server with a database behind it, sendto beyond the one that answers the client is a message to the database.
CREATE OR REPLACE VIEW request_counts AS
SELECT run_id, backend, test, connections, server, repeat_no, UNNEST(map_keys(per_request)) AS event, UNNEST(map_values(per_request)) AS per_request
FROM profiled_loads;

-- The layers in a few groups, for people: what a chart calls them and the class that gives them their colour (templates/page.tera).
CREATE OR REPLACE VIEW layer_groups AS SELECT place, title, css, layers FROM project_layer_groups;

-- The stacks in a folded file, which templates/profile.tera and live_perf.tera write: a stack a line, its frames split by ';', then a space and the number of samples.
-- A frame can have spaces too, as in `operator new(unsigned long)`, so the number is what follows the last one. A line without a number is an error.
CREATE OR REPLACE MACRO read_folded(path) AS TABLE
SELECT list_filter(string_split(regexp_replace(line, ' [^ ]*$', ''), ';'), lambda f: f <> '') AS frames, regexp_extract(line, '[^ ]*$')::BIGINT AS samples
FROM (SELECT UNNEST(string_split(content, chr(10))) AS line FROM read_text(path)) WHERE line <> '';

-- The boxes of a flame graph, one graph per profiled load: every start of a stack is one box, as wide as the CPU time spent under it.
-- Sorting the stacks puts the parts of every box side by side. `stack_table` has the columns of profiled_stacks.
CREATE OR REPLACE MACRO flame_layout(stack_table) AS TABLE
WITH placed AS (
    SELECT * EXCLUDE (samples), sum(us_per_request) OVER (PARTITION BY run_id, backend, test, connections, server, repeat_no ORDER BY frames, stack_id) - us_per_request AS starts_at,
           sum(us_per_request) OVER (PARTITION BY run_id, backend, test, connections, server, repeat_no) AS total_us
    FROM query_table(stack_table)
), boxes AS (
    SELECT run_id, backend, test, connections, server, repeat_no, total_us, frames[:depth] AS path, depth, min(starts_at) AS starts_us, sum(us_per_request) AS width_us
    FROM placed CROSS JOIN UNNEST(range(1, len(frames) + 1)) AS d(depth) GROUP BY ALL
), steps AS (
    SELECT *, UNNEST(path) AS step_frame, generate_subscripts(path, 1) AS step
    FROM boxes WHERE width_us > total_us / 2000
), known_frames AS (
    SELECT f.frame, arg_max(l.layer, l.rule) AS layer
    FROM (SELECT DISTINCT step_frame AS frame FROM steps) f JOIN (SELECT *, row_number() OVER () AS rule FROM layers) l ON regexp_matches(f.frame, l.frame) GROUP BY ALL
)                                               -- a box takes the layer of the nearest frame below it that has one
SELECT s.* EXCLUDE (path, step_frame, step), path[-1] AS frame, coalesce(arg_max(l.layer, step), 'other') AS layer
FROM steps s LEFT JOIN known_frames l ON l.frame = s.step_frame GROUP BY ALL;
CREATE OR REPLACE VIEW flame_boxes AS FROM flame_layout('profiled_stacks');
