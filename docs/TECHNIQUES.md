# Which benchmarking techniques are in here, and why

A review of what well-known benchmarking tools and papers do, from December 2026. Each idea was tried on saved runs of the
[Quackapi against FastAPI](https://github.com/asubbarao/quackapi/tree/main/bench) benchmark, mostly on its largest one: 153 comparisons, 100 repeats each, 129 million requests.
An idea went in if it showed something that the runner could not show before.

## Added, the most useful first

### 1. Did the machine change in the middle of the run?

`machine_changes`, `ratio_changes`, and a chart under "Errors and checks". Every run gets this check.

![Machine speed in each of 100 repeats: around 115% until repeat 54, then around 87%.](images/steady.png)

The large run took 18 hours. The cloud restarted it on a slower computer after repeat 54. The check finds that repeat from the numbers alone, and
says that 60 of the 153 ratios moved with it. In the full run of the day before, the machine also changed (12% faster after repeat 20), and no ratio moved, so that one is fine. The other 24 saved runs show no change of machine, though some are too short to show one.

It looks for the split that best divides a series in two, then looks again on both sides. MongoDB [does this](https://arxiv.org/abs/2003.00584) to its nightly benchmarks, and so does
[Hunter](https://arxiv.org/abs/2301.03034), now [Apache Otava](https://otava.apache.org/docs/math). The test for a split is Pettitt's, which only ranks the values, so one wild repeat cannot
trigger it. On 100 made-up series without a change it reported none, and it found both of two planted changes in 96 of 100. `level_changes` works on any series, such as one test over many commits.

### 2. How much traffic does each server take?

`rates: [250, 500, 1000, 2000]` in a test, `capacity(limit_ms := 10)`, and a chart.

![99th percentile latency at rising request rates. One worker holds 1,000 requests per second, four workers hold 2,000.](images/ladder.png)

At full speed each client waits for its answer before it asks again, so a slow server gets fewer requests, and that hides how long real visitors would wait
([Schroeder and others, 2006](https://www.usenix.org/conference/nsdi-06/open-versus-closed-cautionary-tale)). [wrk2](https://github.com/giltene/wrk2) made fixed rates popular, and k6 calls a rising rate a
[breakpoint test](https://grafana.com/blog/breakpoint-testing/). Latency counts from the moment a request was due.

### 3. Every request, drawn

`bench-runner trace`, and `trace_pauses`.

![Every request to two servers over ten seconds. The second one has a gap at second five, with a red mark under it.](images/requests.png)

*One worker was frozen on purpose here for 350 ms. Its 99th percentile was still 31 ms.*

A percentile over a whole load cannot show a stall: too few requests are in flight to move it. A [latency heat map](https://www.brendangregg.com/HeatMaps/latency.html) can, and `trace_pauses` measured this
one as 353 ms. The load starts cold, so the first second also shows the warm-up, which [does not always end the way people assume](https://arxiv.org/abs/1602.00602).

### 4. Stop when the answer is clear

`bench-runner run --until-clear`. Off by default.

A test at 3 times the speed does not need 100 repeats. This looks after 20 repeats and then every 10, and stops a test when the whole 95% range is at least 10% away from 1, or is as narrow as 3% either way.
Replayed on the saved full runs, tests needed 33 to 40 repeats on average instead of 100. The verdict differed in 9 of 454 comparisons, and none turned from faster to slower.

The obvious rule, to stop as soon as a verdict says "faster", is wrong: with two equal servers it gave a wrong verdict in 9 to 10% of simulated tests. This rule gave 2 to 5%, the same as a fixed 100 repeats (3 to 4%).
The price is that real differences around 3% end more often as "too close to call". Use 100 repeats for numbers that you publish.

### 5. How large could a difference be that we missed?

`difference_under` in `comparison`, also in the page's tooltips.

"Too close to call" can mean that two servers are equal, or that the test was too noisy to tell. This is the largest lead that the 95% range leaves open. In the large run, 10 of the 14 tests that were too close to
call are within 5%, so those are ties for most purposes. The other 4 are not known.

### 6. Did all of a server's processes work?

`uneven_loads`, and a note in the report and on the page.

A server of several processes shares one port, and the kernel hands each new connection to one of them. With few connections, they can all land on the same one. In the large run, FastAPI has two processes, and in the 12 MB
tests with 4 connections one of them did nearly all the work in 81 to 89 of 100 repeats. Quackapi looked 13 to 17 times faster there. In the repeats with an even spread it was 4.5 to 8 times faster. No other test of that run is flagged, and the page no longer names such a test as the best or the worst.

## Already here

| Technique | Known from | In the runner |
|---|---|---|
| Measure both sides in turn, in random order | [Fleming and Wallace](https://cacm.acm.org/research/how-not-to-lie-with-statistics-the-correct-way-to-summarize-benchmark-results) for ratios, `benchstat` for pairs | Every repeat. This matters more than anything on this page |
| A range instead of an average, without assuming a bell curve | Criterion, `benchstat` | A sign test on the median ratio |
| Latency counted from when a request was due | wrk2, ["coordinated omission"](https://www.scylladb.com/2021/04/22/on-coordinated-omission/) | Tests with a fixed rate, through `oha` |
| Warm-up, pinned cores, checking that the load generator is not the limit | most guides | `--warmup`, `SERVER_CPUS`, `load_generator_busy` |
| Comparing a build with itself, to see what noise alone gives | A/A tests | Add the same build twice as two servers |

## Tried or considered, and left out

| Technique | Why not |
|---|---|
| Correct the verdicts because there are 153 of them | At most 2 borderline verdicts of 153 would change |
| Restart the servers between repeats, because [each start can have its own speed](https://kar.kent.ac.uk/id/document/3127886) | In a full run whose servers were started several times, the typical test showed no effect of the start; 17 of 153 may have one. `--until-clear` restarts them every 10 repeats anyway |
| Correct for which server of a pair goes first | The effect in one run did not predict the next one (correlation 0.18), and the order is random, so it evens out |
| Run both servers at the same time ([duet benchmarking](https://arxiv.org/abs/2001.05811)) | They would compete for the same cores, and need twice as many to avoid it. Running in turn already cancels slow drift |
| Shuffle the memory layout of the program (Stabilizer) | Needs its own compiler, and does not work on finished programs |
| Ask what a function's speed-up would bring ([coz](https://github.com/plasma-umass/coz)) | Useful for tuning, but it says nothing about which server is faster. `profile` covers most of it |
| Fit a scaling formula to the results | The ladder shows the limit directly |
