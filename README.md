# bench-runner

Compares web servers under load, and says how sure it is. You describe your servers and tests in one SQL file. The runner starts the
servers, sends each the same requests in turn, checks that the answers match, and keeps every measurement in DuckDB tables.

```bash
./bench-runner run examples/two-servers --repeats 6 --seconds 1
```

The runner is itself one DuckDB with the [Quackapi](https://github.com/asubbarao/quackapi) extension: a run is one SQL query that starts
everything else. Quackapi's own comparison with FastAPI is the largest setup that uses it, in
[`quackapi/bench`](https://github.com/asubbarao/quackapi/tree/main/bench).

## Set up

It runs on Linux and needs:

- `duckdb` 2.0.0, the official build. From PyPI it is `duckdb-cli==2.0.0`; use the program `duckdb_cli/duckdb` in its site-packages.
- [`oha`](https://github.com/hatoo/oha) 1.17 or newer, which makes the load. Also `curl`, `jq`, `ss`, `taskset`, `setsid` and `pgrep`.
- Community extensions. Install each once with `INSTALL quackapi FROM community`, or put the files in a folder and set `EXTENSIONS_DIR`.

| Extension | For | Without it |
|---|---|---|
| `quackapi`, `tera`, `shellfs` | The run itself | It stops and says so |
| `quickjs` | The results page | No page |
| `duckfn_kuva` | The live page | No live page |
| `quack_flamegraph`, and Linux `perf` | `profile`, and flame graphs in the live page | Those two do not work |

If an extension has no build for your DuckDB yet, [EXTENSIONS.md](docs/EXTENSIONS.md) says how to build it.

Programs that are not on your `PATH` are named by `RUNNER_BIN` (duckdb), `OHA_BIN` and `PERF_BIN`. On four cores or more, the runner and
the load each get a core and the servers get the rest. `RUNNER_CPUS`, `LOAD_CPUS` and `SERVER_CPUS` change that.

## Compare your own servers

Make a folder with a `setup.sql` that lists servers and tests, like
[`examples/two-servers/setup.sql`](examples/two-servers/setup.sql). [docs/SETUP.md](docs/SETUP.md) explains every column. A second file, `env`,
holds paths and passwords and stays out of git. A variable that is already set wins over it, so
`CANDIDATE_BIN=/tmp/new-build bench-runner run ...` can point a server at another build, if your `setup.sql` reads that variable.

```bash
bench-runner plan my-setup                                             # what would run
bench-runner run my-setup --tests "test = 'json'" --servers "server IN ('api', 'other')"
```

No tests yet? [`examples/recorded-traffic`](examples/recorded-traffic) makes them from the requests your app really got.

`--tests` and `--servers` are SQL conditions on the columns in docs/SETUP.md. `bench-runner help` lists the other options.

To check only that the servers give the same answers, use `--answers`: it asks one request per test, without load, and takes seconds. It fits in
an automatic check, because timing does not matter there.

Every call is saved as it finishes. Start again with the same `--run-id` and only the missing calls are made. `--batch 5` stops after five
more repeats, so a long run can be done in parts.

## Read the answer

The last line that `run` prints is JSON, and the exit code says whether to trust the run:

| Exit code | Meaning |
|---|---|
| 0 | Everything ran and nothing failed |
| 2 | Do not judge this run: something failed, or it is not complete. `problems` and `calls_missing` say what |
| 1 | It could not run |

Every repeat measures the servers one right after the other, in a shuffled order, so noise on the machine hits both. That gives one
ratio per repeat. The table `comparison` has a row per test and server:

| Column | Meaning |
|---|---|
| `requests_per_s`, `against_requests_per_s` | Median of this server, and of the one it is compared with |
| `ratio` | Median of the ratios. **Above 1, this server did better**: 1.20 is 20% more requests per second |
| `ratio_low`, `ratio_high` | The 95% range of that median, from a sign test, so it does not assume a bell curve |
| `judged_on` | Requests per second, or 99th percentile latency for tests with a fixed rate. If a server answers less than 95% of that rate, the test is judged on requests per second. Above 1 is always better |
| `verdict` | See below |

| Verdict | Meaning |
|---|---|
| `faster`, `slower` | The whole range is above 1, or below 1 |
| `too close to call` | The range includes 1 |
| `too few repeats` | Fewer than 6 repeats |
| `not valid` | More than 1 in 20 repeats had a wrong status or a failed request, or the answers differ |
| `same answer` | A test of kind `answer` that matches |
| `no baseline` | The server it is compared with did not run |

The range covers noise on one machine during one run. It says nothing about other hardware, and two runs on different days can only be
compared through their ratios. To compare two builds, run both in the same run. `load_generator_busy` near 1 means that the load generator was
the limit, not the server. `stolen_cpu_s` is CPU time the host took away.

## The results

Everything is in `$RESULTS_DIR` (`--results`), by default `/tmp/bench-runner/<setup>`: a database, `runs.duckdb`, and a copy of each run as
Parquet in `<table>/run_id=<name>/`. Only one process can open the database, so other tools should read the Parquet, or ask here:

```bash
bench-runner sql my-setup "SELECT test, ratio, verdict FROM comparison WHERE run_id = 'monday'"
```

| Table or view | One row per |
|---|---|
| `runs` | Run: settings, machine, versions, and the commits of the runner (`rig_commit`) and of the setup |
| `run_reports` | Run: the JSON that `run` prints |
| `server_log` | Server and run: its exact command, label, checksum, start-up time and first output |
| `calls` | Call: the exact command, all that `oha` reported, CPU counters, the sample answer, the server's last output |
| `measurements` | Call, as numbers: rate, latency, CPU per request, memory, statuses, errors |
| `pairs`, `comparison` | Repeat, and test: the ratios and the verdict |
| `metrics` | Number, in [the shape other tools share](docs/METRICS.md). `compare_metrics` gives a verdict on each: speed, latency, CPU and memory |
| `problems` | Anything that went wrong |
| `call_starts`, `dispatches` | In the database only: calls that began, and every statement the runner sent |

A run also saves its results as one web page, `dashboard.html`, that opens anywhere. `bench-runner page my-setup --run-id monday` makes it again
for an older run. The servers stay up after a run so that you can try them; `bench-runner stop my-setup` ends them.

## Watch a run

Open http://127.0.0.1:8200/live during a run, or `/` for the results so far. `PAGE_PORT` changes the port.

| `--live` | What it does |
|---|---|
| left out | Reads `/proc` and the kernel's TCP counters once a second, the same way for every server |
| `inside` | Also asks Quackapi servers about their running requests, through the setup's `inside_path`. It costs them about 4% |
| `flame` | Also samples the server under load with `perf` and draws a flame graph. It slows the server |
| `off` | Nothing |

Watching from outside cost nothing measurable on small answers and about 2% on Postgres lookups, for both servers alike. The rate shown is wrong
for tests that reconnect for every request, and latency is wrong for tests with a fixed rate. The final results do not use either.

## Start runs over HTTP

`bench-runner serve my-setup` keeps the pages up and takes runs from other programs on the same machine. Runs wait in a queue and go one at a time.

```bash
curl -X POST http://127.0.0.1:8200/runs -H 'Content-Type: application/json' \
  -d '{"run_id": "monday", "tests": ["square"], "repeats": 10, "labels": {"threads": "abc123"}}'
curl http://127.0.0.1:8200/runs/monday
```

| Route | Answer |
|---|---|
| `POST /runs` | A job, at once. Only `run_id` is required; `tests`, `servers`, `backends`, `repeats`, `seconds`, `warmup` and `labels` are optional |
| `GET /runs`, `GET /runs/:id` | What `run` prints. `status` is `partial` until the run ends |
| `GET /runs/:id/comparison` | The rows of `comparison` |

Tests and servers are picked by name, never by SQL. It listens on 127.0.0.1 and has no login.

## See where the time goes

```bash
bench-runner profile my-setup --tests "test = 'json'" --servers "server = 'api'" --run-id why
RUN_ID=why BACKEND=main TEST=json SERVER=api bench-runner sql my-setup ".read $PWD/sql/flame.sql"     # writes flame-main-json.html
```

`profile` runs the tests with `perf` attached. That slows a server down, so its results go to `profiles` and never into `comparison`.
`layer_time` has the CPU time per request by layer, with the rules from the setup's `project_layers`; `function_time` has it by function, and
`request_counts` the system calls and context switches. It needs root, or `kernel.perf_event_paranoid` at 1 or lower, and servers built
with symbols. Python's own functions have no names in these stacks.
