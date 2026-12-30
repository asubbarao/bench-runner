-- The same measurements in the shape that every tool of this family shares: one row per number (docs/METRICS.md). Load after log.sql.
-- A call that got wrong answers or did not run alone has only its bench_call_valid row, so nobody judges a bad call by accident.
CREATE OR REPLACE VIEW metrics AS
WITH labelled AS (
    SELECT m.*, m.all_correct AND m.ran_alone AS valid,
           -- the keys are in alphabetical order, because DuckDB calls two maps different when only the order differs
           map_from_entries(list_filter([{k: 'against', v: m.against}, {k: 'backend', v: m.backend}, {k: 'connections', v: m.connections::VARCHAR}, {k: 'label', v: nullif(s.label, '')},
                {k: 'repeat_no', v: m.repeat_no::VARCHAR}, {k: 'run_id', v: m.run_id}, {k: 'server', v: m.server}, {k: 'test', v: m.test}], lambda e: e.v IS NOT NULL)) AS labels
    FROM measurements m LEFT JOIN server_log s USING (run_id, backend, server)
), numbers AS (
    SELECT run_id, finished_at, labels, unnest([
        {name: 'bench_call_valid', value: coalesce(valid, false)::INTEGER::DOUBLE},
        {name: 'bench_requests_per_second', value: CASE WHEN valid THEN rps END},
        {name: 'bench_latency_p50_seconds', value: CASE WHEN valid THEN p50_ms / 1000 END},
        {name: 'bench_latency_p99_seconds', value: CASE WHEN valid THEN p99_ms / 1000 END},
        {name: 'bench_cpu_seconds_per_request', value: CASE WHEN valid THEN cpu_us_per_request / 1e6 END},
        {name: 'bench_memory_bytes', value: CASE WHEN valid THEN memory_mb * 1e6 END}
    ], recursive := true) FROM labelled
)
SELECT finished_at AS observed_at, 'bench-runner' AS source, name, labels, value, run_id FROM numbers WHERE value IS NOT NULL;

-- What each number means, and which way is better.
CREATE OR REPLACE VIEW metric_kinds AS
SELECT unnest([
    {name: 'bench_call_valid', unit: NULL, kind: 'gauge', better: 'higher', about: '1 when every answer of the call was right and nothing else was being measured, otherwise 0'},
    {name: 'bench_requests_per_second', unit: 'requests per second', kind: 'gauge', better: 'higher', about: 'Correct answers per second during one measurement'},
    {name: 'bench_latency_p50_seconds', unit: 'seconds', kind: 'gauge', better: 'lower', about: 'Median time to an answer during one measurement'},
    {name: 'bench_latency_p99_seconds', unit: 'seconds', kind: 'gauge', better: 'lower', about: '99th percentile time to an answer during one measurement'},
    {name: 'bench_cpu_seconds_per_request', unit: 'seconds', kind: 'gauge', better: 'lower', about: 'CPU time of the server and its processes per correct answer'},
    {name: 'bench_memory_bytes', unit: 'bytes', kind: 'gauge', better: 'lower', about: 'Resident memory of the server and its processes at the end of one measurement'}
], recursive := true);
