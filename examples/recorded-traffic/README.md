# Benchmark a change on real traffic

Record what people ask your app, then replay it on today's version and on a changed one. The recording is the test, so there are no tests to write.
You get a verdict per route, one for the whole mix, and a check that the change alters no answer.

## Try it on the example shop

`shop.sql` is a small [Quackapi](https://github.com/asubbarao/quackapi) app with a slow route, and `change.sql` is an index that may help.
Recording is new in Quackapi 0.3.0. With an older one, `shop.sql` stops with an error that `quackapi_record` does not exist.

```bash
cd examples/recorded-traffic
mkdir -p /tmp/shop && rm -f /tmp/shop/* && cp env.example env
PORT=18700 ../../tools/duckdb -unsigned /tmp/shop/shop.duckdb -cmd "LOAD quackapi" -f shop.sql &     # the app, recording
bash traffic.sh 18700                                                                    # stands in for real use
curl -sf http://127.0.0.1:18700/recorded -o /tmp/shop/traffic.parquet
kill %1

../../bench-runner run . --repeats 8 --seconds 1 --warmup 1s      # how much faster, per route and for the real mix (3 minutes)
../../bench-runner run . --answers --run-id answers               # the 50 commonest addresses: same answers? (20 seconds)
../../bench-runner sql . "SELECT left_out_because, count(*) AS requests FROM recorded GROUP BY ALL"
```

The index should come out faster on `customer_orders` and `all traffic`. `FROM compare_metrics('server', 'now')` ([METRICS.md](../../docs/METRICS.md))
also shows what it costs: more memory.

## Use it on your own app

1. Record: call `FROM quackapi_record()` when the app starts, and save `quackapi_recorded()` as Parquet. Any other server works too, if you can make a Parquet
   file with the columns `id` (rising), `route`, `method`, `path`, `query`, `signed_in` and `status`, for example from an access log.
2. In `env`, set `TRAFFIC` to that file, `APP_DB` to a copy of the database (empty if there is none), and `NOW_START` and `NEW_START` to the commands that start the two versions.
   Each has to listen on `$PORT` and use the database file `$DB`, a fresh copy for each side. `CONNECTIONS` is the number of clients (8).

## What it does and doesn't replay

- Only `GET` requests that were answered with 200 to somebody who was not signed in. The query above counts the rest, with the reason.
- An address goes into a shell command, so one with anything but letters, digits and `/_.~%=&+,:@?-` is left out.
- A request that was sent ten times is ten times as likely. At most the newest 300 requests of each route are used.
- It sends them as fast as it can, not at the pace they came.
- A recording can hold personal data. Keep it, and the results, out of git.
