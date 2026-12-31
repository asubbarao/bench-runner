# Extensions

## What the runner uses

`./bench-runner install` gets these from DuckDB's community repository, and `tera`, `shellfs` and `quickjs` from [Query.Farm's own](https://query.farm), which is where they are published for DuckDB 2.0.

| Extension | What for | Source |
|---|---|---|
| `quackapi` | Runs the statements a query makes, one after the other, and serves the pages | [asubbarao/quackapi](https://github.com/asubbarao/quackapi) |
| `tera` | Renders every statement and page | [query-farm/tera](https://github.com/query-farm/tera) |
| `shellfs` | Runs the load generator and reads `ss`, `perf` and `/proc` | [query-farm/shellfs](https://github.com/query-farm/shellfs) |
| `quickjs` | Draws the results page | [quackscience/duckdb-quickjs](https://github.com/quackscience/duckdb-quickjs) |
| `duckfn_kuva` | Live charts as SVG, about 3 ms each, with nothing loaded from the internet | [shijianjs/duckfn-kuva](https://github.com/shijianjs/duckfn-kuva) |
| `quack_flamegraph` | Reads profiler stacks as tables | [kevintruong/quack-flamegraph](https://github.com/kevintruong/quack-flamegraph) |

## Build one yourself

This is only needed when one has no build for DuckDB 2.0.0 on your machine. For `quackapi`, `tera`, `shellfs` and `quickjs`, which are written in C++,
take the branch for DuckDB 2.0 if there is one, and follow the README of the repository:

```bash
git clone --recurse-submodules https://github.com/query-farm/tera && cd tera && git checkout v2.0 && git submodule update --init --recursive
GEN=ninja make release      # build/release/extension/tera/tera.duckdb_extension
```

`quack_flamegraph` and `duckfn_kuva` are written in Rust. This is the first, on x86-64; the second needs no `sed`. The script that adds the metadata comes with the
[extension CI tools](https://github.com/duckdb/extension-ci-tools).

```bash
git clone https://github.com/duckdb/extension-ci-tools
git clone https://github.com/kevintruong/quack-flamegraph && cd quack-flamegraph && git checkout 253fab90
sed -i 's/version = "~1.10505.0"/version = "=1.20000.2"/' Cargo.toml && cargo build --release
python3 ../extension-ci-tools/scripts/append_extension_metadata.py -l target/release/libquack_flamegraph.so \
  -n quack_flamegraph -p linux_amd64 -dv v1.2.0 -ev 0.1.0 --abi-type C_STRUCT -o quack_flamegraph.duckdb_extension
```

Install the file from the runner's folder, and run `./bench-runner install` again to see that it works:

```bash
./tools/duckdb -unsigned -c "FORCE INSTALL '/path/to/quack_flamegraph.duckdb_extension'"
```

## What else was considered

All 491 community extensions were read in December 2026 for anything that helps with load, metrics, charts or live pages. None generates HTTP load, so `oha` does. "Tried"
means run on DuckDB 2.0.0, "read" means judged from its documentation or source.

| Extension | Status | Why |
|---|---|---|
| `stats_duck` | tried, a candidate | Has `mann_whitney_u`, `ttest_2samp` and `bootstrap`, which could replace the runner's rule for `too close to call` |
| `duckdb_query_flow` | not on DuckDB 2.0.0 | Shows running queries stage by stage. Its code needs a DuckDB 2.0.1 interface. Try it again after the upgrade, for slow analytical routes: it samples every 100 ms by default, and its own benchmark reports about 1 ms per query |
| `sazgar` | tried, out | CPU and memory per process, but each call waits 200 ms and gives a percentage. `/proc` gives exact counters in about 3 ms. Reconsider for a runner on macOS, which has no `/proc` |
| `system_stats` | tried, out | Memory and network of the whole machine, not of one server |
| `miniplot` | tried, out | Many chart types, but its pages load Plotly from a CDN |
| `quack_metrics` | read, out | Rates and latency for the `quack` protocol, not for HTTP |
| `pyroscope` | read, out | Sends profiles to an outside server |
| `otlp` | read, out | A telemetry receiver that commits about every 5 seconds. The runner already has its rows in tables |
| `lttb` | does not compile on 2.0.0 | Thins long series for charts. Two minutes of samples need no thinning |
| `anofox_visualization` | read, out | SVG charts too, under the BSL licence |
| `cronjob` | read, out | Schedules by the second at best. An interval stream does the same without another extension |
| `cpt` | read, a candidate | Finds the point where a series shifts, for long runs |
| `http_stats`, `observefs` | read, out | Watch DuckDB's own outgoing HTTP and file reads |
| `dash`, `duckdbi`, `sqlnb` | read, out | Interactive tools for a person at the keyboard, not pages the runner can serve by itself |
| `datadog`, `loki`, `prometheus`, `cloudwatch`, `splunk` | read, out | Read from other monitoring systems, and this has none |
