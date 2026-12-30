# One shape for every number

Tools that measure something can share their readers (comparisons, charts, exports) if a number looks the same everywhere. This is that shape. It is also
what the self-improvement chain stores, as `signals.metrics` and `signals.metric_kinds`.

`metrics`, one row per number:

| Column | Type | |
|---|---|---|
| `observed_at` | `TIMESTAMPTZ` | When it was measured |
| `source` | `VARCHAR` | The tool that measured it |
| `name` | `VARCHAR` | Like Prometheus: snake case with the base unit at the end, such as `_seconds` or `_bytes`, and `_total` for counters |
| `labels` | `MAP(VARCHAR, VARCHAR)` | What was measured. Keep the keys in alphabetical order: DuckDB calls two maps different when only their order differs |
| `value` | `DOUBLE` | |

`metric_kinds`, one row per name: `unit`, `kind` (`gauge` or `counter`), `better` (`higher`, `lower`, or NULL when neither is), and `about`, a sentence.

Finished comparisons don't belong in it. A ratio, its range and a verdict are one fact, not four numbers: keep them as a row of `comparison`, or make them with the macro below.

## What bench-runner writes

Every run saves `metrics/run_id=<name>/` beside its other Parquet. `source` is `bench-runner`, and the labels are `backend`, `test`, `connections`, `server`, `against`,
`repeat_no`, `run_id`, and `label` if the server has one.

| Name | |
|---|---|
| `bench_requests_per_second`, `bench_latency_p50_seconds`, `bench_latency_p99_seconds` | Speed |
| `bench_cpu_seconds_per_request`, `bench_memory_bytes` | Cost |
| `bench_call_valid` | 1 or 0, for every call. A call with 0 has no other rows |

## Compare anything measured in pairs

`comparison` judges a server on its speed alone. `compare_metrics` judges every number, from any tool. It needs only the two relations above:

```bash
bench-runner sql my-setup "SELECT subject['test'] AS test, name, ratio, ratio_low, ratio_high, verdict FROM compare_metrics('server', 'now')"
```

For numbers of your own, load `sql/compare.sql` into any DuckDB 2.0. Here two PDF readers read the same documents, so the document makes the pair:

```sql
CREATE VIEW metrics AS
SELECT now() AS observed_at, 'pdf' AS source, unnest(['pdf_read_seconds', 'pdf_words_read']) AS name, unnest([seconds, words]) AS value,
       MAP {'document': file, 'side': reader} AS labels FROM 'readings.parquet';
CREATE VIEW metric_kinds AS SELECT unnest([
    {name: 'pdf_read_seconds', unit: 'seconds', kind: 'gauge', better: 'lower', about: 'Time to read the text of one document'},
    {name: 'pdf_words_read', unit: 'words', kind: 'gauge', better: 'higher', about: 'Words found in one document'}], recursive := true);
.read sql/compare.sql
FROM compare_metrics('side', 'pymupdf', pair_by := 'document');
```

| Column | Meaning |
|---|---|
| `side`, `against`, `subject`, `pairs` | What was compared with what, the other labels they share, and how many pairs there were |
| `value`, `baseline_value` | Median of each side |
| `ratio`, `ratio_low`, `ratio_high` | Median of side / baseline over the pairs, and its 95% range. **Not turned round**: 0.5 is half as many seconds, or half as many requests |
| `difference`, `difference_low`, `difference_high` | The same for side minus baseline. It decides when a value is zero or negative, where a ratio means nothing |
| `verdict` | `better` or `worse`; `higher` or `lower` when `better` is not known; `too close to call`; `too few pairs` (under 6); `several values per pair`, when a label is missing |

Many comparisons at once find something by chance: with a 95% range, about 1 in 20 of the numbers that did not change will look changed.
