# Flame graphs for every tool

[`flame/flame.sql`](../flame/flame.sql) is one file. It needs DuckDB 2.0 and no extension, and it does three things:

- `query_stacks` turns DuckDB's own query profiles into flame graph stacks, named by the steps of the SQL (`WITH near AS …` becomes `step near`).
- `flame_changes` lists what got slower or faster between two sets of stacks.
- `flame_page` draws one set, or the change between two, as a web page that needs nothing else.

![Two routes: planning, running by step, and what DuckDB does not break down](images/steps.png)

## One shape for stacks

| Column | Type | |
|---|---|---|
| `observed_at` | `TIMESTAMPTZ` | When it was measured. Each different time of a profile is one round of it |
| `source` | `VARCHAR` | `duckdb`, `perf`, or whatever sampled it |
| `profile` | `VARCHAR` | What was profiled: a route, a query, a test |
| `stack` | `VARCHAR` | `outer;inner`, the form that `perf` tools call folded |
| `samples` | `BIGINT` | Samples, or microseconds for DuckDB's profiles |

## Two kinds of flame graph

| | Ask it | Doesn't show |
|---|---|---|
| Query profiles (`query_stacks`) | Which route, and which step of its SQL? Planning or running? | What DuckDB doesn't report. An `ORDER BY` is mostly missing: of a sort of 200,000 rows, two thirds of the time were `Not broken down` |
| A sampling profiler (`bench-runner profile`) | Which function of the server, DuckDB or the system? | Which part of the SQL called it |

Start with the first. When `Not broken down` is wide, use the second.

## Profile the routes of a Quackapi app

Load the app's tables and routes, without `quackapi_serve`, on a copy of its data. Use only routes that read: `EXPLAIN ANALYZE` really runs the SQL.

```sql
.read flame/flame.sql

CREATE TABLE asked AS SELECT unnest([
    {route: 'best', arguments: 'z := 50'},
    {route: 'one', arguments: 'id := 7'}], recursive := true);

CREATE TABLE plans AS
WITH statements AS (
    SELECT route, round_no, concat('PREPARE route AS ', handler, '; EXPLAIN (ANALYZE, FORMAT json) EXECUTE route(', arguments, ')') AS statement
    FROM asked JOIN quackapi_routes() ON name = route CROSS JOIN range(5) rounds(round_no)
), receipts AS (
    SELECT route, round_no, quackapi_selfdispatch(statement) AS receipt FROM statements
)
SELECT now() + to_seconds(round_no) AS observed_at, route AS profile,
       CASE receipt.status WHEN 200 THEN from_json(receipt.body, '[{"explain_value":"VARCHAR"}]')[1].explain_value ELSE error(receipt.body) END AS plan
FROM receipts;

CREATE TABLE stacks AS FROM query_stacks('plans');
COPY (FROM flame_page('stacks', title := 'My routes')) TO 'flame.html' (FORMAT csv, HEADER false, QUOTE '', DELIMITER '\0', ESCAPE '');
```

The rounds may run at the same time, which is fine for seeing where the time goes. To compare two versions, send one round after the other.

Leave out the arguments of a route without parameters, brackets too. The profile is of the SQL alone: no sign-in, no JSON, and no row policies.

## Any other query

Everything that ends in `observed_at`, `profile` and `plan` works. From files that DuckDB wrote after `SET enable_profiling = 'json'; SET profiling_output = 'plans/one.json';`:

```sql
CREATE TABLE plans AS SELECT now() AS observed_at, parse_filename(filename, true) AS profile, content AS plan FROM read_text('plans/*.json');
```

## Before and after

```sql
SELECT bar, before, after, verdict FROM flame_changes('stacks_after', 'stacks_before') WHERE verdict IN ('more', 'less') ORDER BY abs(difference) DESC;
FROM flame_page('stacks_after', title := 'Without the join', against := 'stacks_before');
```

`more` and `less` need at least 4 rounds of each side. Every round of one side must be beyond every round of the other, and the means must differ by more than a
tenth of the bar and a hundredth of everything. Chance alone does the first in about 1 bar of 35, so read a single small bar with care. To judge whether a
change is faster at all, use [`comparison` or `compare_metrics`](METRICS.md), not this.

`flame_bars('stacks')` has one row per bar, with `own` time. It is the quickest way for an AI agent to find the widest part.

## Profiles from this runner

```bash
./bench-runner sql my-setup ".read $PWD/flame/flame.sql"
```

```sql
CREATE TABLE stacks AS
SELECT now() AS observed_at, 'perf' AS source, concat_ws(' ', backend, test, server) AS profile,
       array_to_string(list_transform(frames, lambda f: replace(f, ';', ',')), ';') AS stack, sum(samples)::BIGINT AS samples
FROM profiled_stacks WHERE run_id = 'why' GROUP BY ALL;
FROM flame_page('stacks', unit := 'samples');
```

`sql/flame.sql` stays the one to use when colours should show the layers of a setup (`project_layers`).

## Who may see one

A stack holds names of steps, tables and columns, and never SQL text or values, so a page of them can be shown to the people who work on the app. The raw
`plan` is different: it holds the SQL, the constants in it and the number of rows at every operator, also of rows that a policy hides from the reader.
Keep `plan` where only people with access to the database can read it, and don't return it from a route.
