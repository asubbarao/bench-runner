# bench-runner

Which of these web servers is faster, by how much, and could it be luck? You describe your servers and tests in one SQL file. bench-runner starts
the servers, sends each the same requests in turn, checks that their answers match, and tells you.

![The results page of one run: a changed version of an app against today's, on four tests. Two are faster, two are too close to call, and each has its 95% range.](docs/images/results.png)

*An example app before and after adding a database index, tested on requests it had recorded. [Try it yourself](examples/recorded-traffic).*

- **It doesn't call noise a result.** The servers take turns within every repeat, so a slow moment on the machine hits both. A test is only "faster" if the
  whole 95% range of the ratio is on one side.
- **It checks the answers.** A server that is fast because it returns something else, or errors, gets "not valid".
- **It keeps everything.** Exact commands, versions, latency percentiles, CPU, memory and every answer are rows in DuckDB and Parquet, so you can ask your own questions later.
- **It checks itself.** It says when the machine changed speed in the middle of a run, and [which techniques it uses and why](docs/TECHNIQUES.md).
- **You can watch.** A live page shows each server's rate, latency, CPU and memory, and a flame graph of where the time goes.
- **It works in a script.** The last line it prints is JSON, and the exit code says whether to trust the run.

## Try it

You need Linux, with `curl`, `jq`, `unzip`, `ss`, `taskset`, `setsid`, `pgrep` and, for this example, `python3`.

```bash
git clone https://github.com/asubbarao/bench-runner && cd bench-runner
./bench-runner install
./bench-runner run examples/two-servers --repeats 6 --seconds 1 --warmup 500ms
```

`install` puts the official DuckDB 2.0.1 and the load generator [`oha`](https://github.com/hatoo/oha) into `tools/`, installs the DuckDB extensions, and says which of
them work. If one is missing, see [below](#if-an-extension-is-missing).

**As of December 31, 2026, `quackapi` will be missing**: DuckDB's repository still has its November version, and the runner needs 0.3.0. Until that is out, [build it](#if-an-extension-is-missing).

The run asks whether a cache makes a small Python server faster, and takes about a minute and a half. At the end it prints a table and where it saved the results page.
Open http://127.0.0.1:8200/live while it runs. The servers stay up afterwards so that you can try them; `./bench-runner stop examples/two-servers` ends them.

## Compare your own servers

Make a folder with a `setup.sql` that says which servers there are and what to ask them. This is all of the example's:

```sql
CREATE OR REPLACE VIEW project AS
SELECT 'Does a cache help?' AS title, 'python3 --version' AS versions_command;

CREATE OR REPLACE VIEW project_servers AS
SELECT UNNEST([
    {server: 'cache', title: 'With a cache', port: 18601, against: 'plain', start_command: 'python3 server.py cache 18601'},
    {server: 'plain', title: 'Without', port: 18602, against: 'plain', start_command: 'python3 server.py plain 18602'}
], recursive := true);

CREATE OR REPLACE VIEW project_tests AS
SELECT UNNEST([
    {test: 'primes', target: '/primes/[1-9][0-9]{0,2}', sample: '/primes/100', connections: [1, 8], kind: 'speed', expected: '200'},
    {test: 'unknown path', target: '/nope', sample: '/nope', connections: [8], kind: 'speed', expected: '404'},
    {test: 'not a number', target: NULL, sample: '/primes/x', connections: NULL, kind: 'answer', expected: '404'}
], recursive := true);
```

`target` is a pattern, so every request asks for another number, and `sample` is the request whose answer is compared. `against` names the server to compare with.

```bash
./bench-runner plan my-setup                                             # what would run
./bench-runner run my-setup --tests "test = 'primes'" --repeats 20       # pick tests and servers with SQL conditions
./bench-runner run my-setup --answers                                    # no load: only check that the answers match, in seconds
```

[docs/SETUP.md](docs/SETUP.md) has every column: request bodies, uploads, fixed request rates, slow clients, several databases, other builds of the same server.
No tests yet? [`examples/recorded-traffic`](examples/recorded-traffic) makes them from the requests your app really got.

## Read the answer

`ratio` is how a server did against the other one. **Above 1 is better**: 1.20 is 20% more requests per second. The verdict is one of:

| Verdict | Meaning |
|---|---|
| `faster`, `slower` | The whole 95% range is above 1, or below 1 |
| `too close to call` | The range includes 1 |
| `too few repeats` | Fewer than 6 repeats |
| `not valid` | The answers differ, or in more than 1 in 20 repeats a request failed or another server kept the CPU busy. The page and `not_valid_because` say which |

The range covers noise on one machine during one run. It says nothing about other hardware, and two runs on different days can only be
compared through their ratios. To compare two builds, run both in the same run. `load_generator_busy` near 1 means that the load generator was
the limit, not the server. `stolen_cpu_s` is CPU time the host took away.

```bash
./bench-runner sql my-setup "SELECT test, connections, ratio, ratio_low, ratio_high, verdict FROM comparison WHERE run_id = 'monday' AND verdict <> 'baseline'"
```

A 95% range is wrong 1 time in 20: of 20 tests where nothing changed, expect one to look faster or slower. Run it again before you believe a small difference.

Results stay in `my-setup/results`, which git ignores. Name a run with `--run-id monday`, or it gets the time as its name.
`--until-clear` stops repeating a test once its result is clear, and `./bench-runner trace my-setup` draws every single request as a heat map.
[docs/GUIDE.md](docs/GUIDE.md) covers the exit codes and JSON, every table, resuming a run, starting runs over HTTP, and profiling.

## Watch it run

![The live page during a run: the test being measured, both servers' rate, latency, CPU cores and memory, as a table and as charts over the last two minutes.](docs/images/live.png)

With `--live flame` it also samples the server under load with Linux `perf` and draws where its CPU time goes:

![A flame graph of one second of a Quackapi server, coloured by what it is doing: planning the query, running it, HTTP and JSON.](docs/images/flame.png)

To see which step of your SQL takes the time instead of which function, read [docs/FLAME.md](docs/FLAME.md). It works for any DuckDB project, without the runner.

## How it works

The runner is itself one DuckDB with the [Quackapi](https://github.com/asubbarao/quackapi) extension, which turns SQL into HTTP servers and lets a query run other statements.
A run is one SQL query: it writes the command for each server and each measurement from a template, runs them one at a time, and ends by saving the results as Parquet and as a web page.

| | |
|---|---|
| `bench-runner` | The command. It checks what is installed and starts DuckDB |
| `sql/` | Everything else: the plan, the log, the verdicts, the pages. `run.sql` is the run itself |
| `templates/` | The statements and pages that the SQL fills in |
| `examples/` | Two setups to copy from |

On four cores or more, the runner and the load each get a core and the servers get the rest, so they don't disturb each other. `RUNNER_CPUS`, `LOAD_CPUS` and `SERVER_CPUS` change that.

The largest setup that uses it compares Quackapi with FastAPI: [`quackapi/bench`](https://github.com/asubbarao/quackapi/tree/main/bench).

## If an extension is missing

`quackapi`, `tera` and `shellfs` are required. Without `quickjs` there is no results page, without `duckfn_kuva` no live page, and without `quack_flamegraph` no flame graphs.

`./bench-runner install` prints what DuckDB says about each one that is missing. An extension only loads in the DuckDB version it was built for. To use a Quackapi you built
yourself, run the runner with the DuckDB that was built along with it. The build needs Git, CMake, Ninja, Python 3 and a C++ compiler, and takes a while:

```bash
git clone --recurse-submodules https://github.com/asubbarao/quackapi ../quackapi
(cd ../quackapi && GEN=ninja make release)
export RUNNER_BIN=$PWD/../quackapi/build/release/duckdb
"$RUNNER_BIN" -unsigned -c "FORCE INSTALL '../quackapi/build/release/extension/quackapi/quackapi.duckdb_extension'"
./bench-runner install      # gets the others for that DuckDB, and says what works now
```

[docs/EXTENSIONS.md](docs/EXTENSIONS.md) has the sources of the others, and how to build them.

## License

[MIT](LICENSE)
