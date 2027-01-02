# Guide

What the [README](../README.md) leaves out: the verdicts, the tables, the live page, runs over HTTP, and profiling.

## Read the answer

The last line that `run` prints is JSON, and the exit code says whether to trust the run:

| Exit code | Meaning |
|---|---|
| 0 | Everything ran and nothing failed |
| 2 | Do not judge this run: something failed, or it is not complete. `problems` and `calls_missing` say what. With `--max-slower`, also a test without a verdict |
| 3 | Only with `--max-slower`: a test is slower than that allows. `too_slow` lists them |
| 1 | It could not run |

Every repeat measures the servers one right after the other, in a shuffled order, so noise on the machine hits both. That gives one
ratio per repeat. The table `comparison` has a row per test and server:

| Column | Meaning |
|---|---|
| `requests_per_s`, `against_requests_per_s` | Median of this server, and of the one it is compared with |
| `ratio` | Median of the ratios. **Above 1, this server did better**: 1.20 is 20% more requests per second |
| `ratio_low`, `ratio_high` | The 95% range of that median, from a sign test, so it does not assume a bell curve |
| `precision` | Half the range as a part of the ratio: 0.03 is give or take 3% |
| `difference_under` | The largest lead that the range leaves open. `too close to call` with 0.04 means that neither is more than 4% ahead |
| `slower_by_at_least` | How far even the best end of the range is below 1: 0.05 is at least 5% slower. 0 if the range reaches 1 |
| `judged_on` | Requests per second, or 99th percentile latency for tests with a fixed rate. If a server answers less than 95% of that rate, the test is judged on requests per second. Above 1 is always better |
| `verdict` | See below |

| Verdict | Meaning |
|---|---|
| `faster`, `slower` | The whole range is above 1, or below 1 |
| `too close to call` | The range includes 1 |
| `too few repeats` | Fewer than 6 repeats |
| `not valid` | The answers differ, or in more than 1 in 20 repeats a request failed or the other servers used more than 0.1 CPU cores. `not_valid_because` says which |
| `same answer` | A test of kind `answer` that matches |
| `no baseline` | The server it is compared with did not run |

The range covers noise on one machine during one run. It says nothing about other hardware, and two runs on different days can only be
compared through their ratios. To compare two builds, run both in the same run. `load_generator_busy` near 1 means that the load generator was
the limit, not the server. `stolen_cpu_s` is CPU time the host took away.

Under the table, `run` prints notes. If one says that the machine changed speed, or that ratios moved during the run, look at `machine_changes` and
`ratio_changes` before you quote a result: the run may hold two different answers. It takes about 20 repeats to see that.

A note that one process of a server did nearly all the work means that its connections were spread badly, which happens with few connections. The server
looks slower than it is. The note, and `uneven_loads`, give its speed with an even spread too, if any repeat had one.

## The results

Every call is saved as it finishes. Start again with the same `--run-id` and only the missing calls are made. `--batch 5` stops after five more repeats, so a long run can be done in
parts.

`--until-clear` repeats each test only until its result is clear, up to `--repeats` (100). On old runs that needed a third to 40% of the calls. Small real differences are
more often `too close to call`, so give published numbers a fixed number of repeats. [TECHNIQUES.md](TECHNIQUES.md) has the rule and its error rate.

Everything is in `$RESULTS_DIR` (`--results`), by default `results/` in the setup folder, which git ignores: a database, `runs.duckdb`, and a copy of each run as
Parquet in `<table>/run_id=<name>/`. Only one process can open the database, so other tools should read the Parquet, or ask here:

```bash
./bench-runner sql my-setup "SELECT test, ratio, verdict FROM comparison WHERE run_id = 'monday'"
```

| Table or view | One row per |
|---|---|
| `runs` | Run: settings, machine, versions, and the commits of the runner (`rig_commit`) and of the setup |
| `run_reports` | Run: the JSON that `run` prints |
| `server_log` | Server and run: its exact command, label, checksum, start-up time and first output |
| `calls` | Call: the exact command, all that `oha` reported, CPU counters, the sample answer, the server's last output |
| `measurements` | Call, as numbers: rate, latency, CPU per request, memory, statuses, errors |
| `pairs`, `comparison` | Repeat, and test: the ratios and the verdict |
| `metrics` | Number, in [the shape other tools share](METRICS.md). `compare_metrics` gives a verdict on each: speed, latency, CPU and memory |
| `machine_changes`, `ratio_changes` | Moment at which the machine, or one ratio, moved to another level |
| `uneven_loads` | Test and server of several processes whose load landed on one of them |
| `ladder_steps`, `capacity()` | Rate and server, and server: tests with `rates`. `FROM capacity(limit_ms := 10)` also asks for a 99th percentile of at most 10 ms |
| `traced_requests`, `traces`, `trace_pauses` | Request, load and pause, from `trace` |
| `problems` | Anything that went wrong |
| `call_starts`, `dispatches` | In the database only: calls that began, and every statement the runner sent |

A run also saves its results as one web page, `dashboard.html`, that opens anywhere. `./bench-runner page my-setup --run-id monday` makes it again
for an older run. The servers stay up after a run so that you can try them; `./bench-runner stop my-setup` ends them.

## Watch a run

Open http://127.0.0.1:8200/live during a run, or `/` for the results so far. `PAGE_PORT` changes the port.

| `--live` | What it does |
|---|---|
| left out | Reads `/proc` and the kernel's TCP counters once a second, the same way for every server |
| `inside` | Also asks Quackapi servers about their running requests, through the setup's `inside_path`. Needs Quackapi 0.3.0. It costs them about 4% |
| `flame` | Also samples the server under load with `perf` and draws a flame graph. It slows the server |
| `off` | Nothing |

Watching from outside cost nothing measurable on small answers and about 2% on Postgres lookups, for both servers alike. The rate shown is too low
for tests that reconnect for every request, and for servers that close every connection, and latency is wrong for tests with a fixed rate. The final results do not use either.

## Stop a pull request that makes something slower

`--max-slower 3` ends with exit code 3 if a test is clearly more than 3% slower than the server it is compared with. Clearly means the whole 95% range, so
noise alone rarely fails it. Describe two servers, one from each version of the code, and run both in the same job. Machines differ from one job to the next, so a number saved
from an earlier job is no use here.

```yaml
name: Speed
on: pull_request
permissions:
  contents: read
jobs:
  speed:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v5                                # the pull request, merged into its target
      - uses: actions/checkout@v5
        with: { ref: "${{ github.base_ref }}", path: before }    # the target as it is now
      - uses: actions/checkout@v5
        with: { repository: asubbarao/bench-runner, path: bench-runner }
      - run: ./bench-runner/bench-runner install
      # build both versions here
      - run: ./bench-runner/bench-runner run my-setup --max-slower 3 --repeats 20 --seconds 1 --warmup 500ms
```

In `my-setup/setup.sql`, one `start_command` starts the server in this folder and the other the one in `before`, with `against` naming the second.

Tried on 2 January 2027 on 12 of GitHub's Linux machines, of five processor models, with 20 repeats and the servers in [`test/slowdown`](../test/slowdown), which do nothing but count:

| The second server was | Failed the limit of 3% |
|---|---|
| the same | 0 of 24 tests |
| 5% slower | 19 of 24 |
| 10% slower | 24 of 24 |
| 20% slower | 24 of 24 |

Real servers swing more. On saved results of Quackapi against FastAPI with slowdowns put in afterwards, 20 repeats caught 30% of those of 5%, 81% of 10% and 98% of 20%, and 1 of 735
tests without one failed. So it stops big mistakes, and small ones can still add up over many pull requests.

It needs at least 6 repeats. A test that got no verdict ends the run with 2, not 0, so a broken test can't pass.

## Which step of the SQL takes the time

`perf` names functions, not parts of your SQL. [FLAME.md](FLAME.md) turns DuckDB's own profiles into a flame graph by the steps of a query, compares two versions,
and draws the stacks of any profiler. It is one SQL file that works in every project.

## Start runs over HTTP

`./bench-runner serve my-setup` keeps the pages up and takes runs from other programs on the same machine. Runs wait in a queue and go one at a time.
Starting runs this way needs Quackapi 0.3.0 or later. With an older one, `serve` says so and only shows the pages and the results.

```bash
curl -X POST http://127.0.0.1:8200/runs -H 'Content-Type: application/json' \
  -d '{"run_id": "monday", "tests": ["primes"], "repeats": 10, "labels": {"cache": "abc123"}}'
curl http://127.0.0.1:8200/runs/monday
```

| Route | Answer |
|---|---|
| `POST /runs` | A job, at once. Only `run_id` is required; `tests`, `servers`, `backends`, `repeats`, `seconds`, `warmup` and `labels` are optional |
| `GET /runs`, `GET /runs/:id` | What `run` prints. `status` is `partial` until the run ends |
| `GET /runs/:id/comparison` | The rows of `comparison` |

Tests and servers are picked by name, never by SQL. The job ends with an error if the setup has no such name. It listens on 127.0.0.1 and has no login.

## See every request

```bash
./bench-runner trace my-setup --tests "test = 'json'" --seconds 10      # writes trace.html
```

`trace` makes one load per test and server from a cold start, and keeps every request. The page is a heat map of latency over time, which shows warm-up, drift and pauses that no percentile does.
One load is a picture, not a comparison, so it never changes `comparison`. The newest one is also on the results page.

![Every request to two servers over ten seconds. The second one has a gap at second five, with a red mark under it.](images/requests.png)

## See where the time goes

```bash
./bench-runner profile my-setup --tests "test = 'json'" --servers "server = 'api'" --run-id why
RUN_ID=why BACKEND=main TEST=json SERVER=api ./bench-runner sql my-setup ".read $PWD/sql/flame.sql"     # writes flame-main-json.html
```

`profile` runs the tests with `perf` attached. That slows a server down, so its results go to `profiles` and never into `comparison`.
`layer_time` has the CPU time per request by layer, with the rules from the setup's `project_layers`; `function_time` has it by function, and
`request_counts` the system calls and context switches. It needs root, or `kernel.perf_event_paranoid` at 1 or lower, and servers built
with symbols. If `/usr/bin/perf` says that it was not found for your kernel, name one that runs with `PERF_BIN`, such as `/usr/lib/linux-tools/*/perf`. Python's own functions have no names in these stacks.
