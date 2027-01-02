# What comes next

| | What | State |
|---|---|---|
| 1 | Fail a pull request that makes a test slower: `--max-slower` | Here. [Quackapi](https://github.com/asubbarao/quackapi) should be the first to use it: its checks compare answers, not speed |
| 2 | A public page with the latest full results | Prepared, not published |
| 3 | Speed over time: each test by commit, and the commit that changed it. `level_changes` already finds the place in a series, but nothing saves one run per commit yet | Later |
| 4 | Recorded traffic with writes, signed-in requests and the pace at which they came. Today it replays signed-out `GET` requests as fast as they go | Later |
| 5 | A container image, so that it runs on a Mac | When somebody needs it |

Not planned:

- **Timing any command instead of a web server.** Other tools do that well, and [`compare_metrics`](METRICS.md) already judges numbers from any of them.
- **More statistics.** [TECHNIQUES.md](TECHNIQUES.md) lists what was tried and left out.
