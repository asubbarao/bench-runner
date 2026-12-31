# A setup folder

A project keeps its servers and tests in a folder of its own. The runner reads two files there and starts everything from that folder, so
commands and file names may be relative to it.

| File | What it is |
|---|---|
| `setup.sql` | The views below. It may `.read` other files |
| `env` | Shell variables, kept out of git: paths, passwords, CPU cores. Optional; commit an `env.example` |

A variable that is already set wins over `env`, so `CANDIDATE_BIN=/tmp/new-build bench-runner run ...` can point a server at another build, if `setup.sql` reads that variable with
`getenv('CANDIDATE_BIN')`.

A view may have any part of the columns listed here, in any order. The runner fills in the rest.

## `project`: one row

| Column | Meaning | If left out |
|---|---|---|
| `title` | Title of the pages | `Server comparison` |
| `subject`, `baseline` | What the pages call the server being tested, and the one it is compared with | the title of that server |
| `about` | A sentence for search and link previews | the title |
| `before_run` | Shell commands run once, before the servers start. `$RESULTS_DIR` is the place for files that tests send | nothing |
| `versions_command` | Shell command whose output is logged with the run, such as tool versions | nothing |

## `project_servers`: one row per server

| Column | Meaning | If left out |
|---|---|---|
| `server` | Its name. A comma starts a variant: `api, 8 threads` | required |
| `port` | Its own port on 127.0.0.1, different for every row | required |
| `start_command` | Starts it in the foreground. The runner pins it to the server cores and stops it by its process group | required |
| `backend` | A group: servers are compared inside one backend. Use it for the database behind them | `main` |
| `against` | The server of the same backend that this one is compared with | itself, which makes it the baseline |
| `role` | `subject`, `candidate` (another build of the subject), `baseline` or `other`. Decides its colour | `baseline` if it is compared with itself, otherwise `subject` |
| `title` | Its name on the pages | the server's name |
| `kind` | `compare` is what runs by default. Any other word is only a name to pick by, except `tune`: the same servers with other thread counts, with a name such as `api, 8 threads` | `compare` |
| `label` | Which build this is, in words. `--label server=text` replaces it | empty |
| `ready_path` | A path that answers once the server is up | `/` |
| `prepare` | Shell commands run just before it starts, such as making a fresh database file | nothing |
| `version_command` | Prints its version, for the log | nothing |
| `bin` | The program file, whose checksum is logged | none |
| `processes`, `threads` | How many it runs, for the log and the tuning charts. With more than one process, a run warns when a single one did nearly all the work | 1 |
| `inside_path` | A Quackapi route that reports on the server from inside, for `--live inside` | none |
| `has_symbols` | The live flame graph (`--live flame`) samples only servers with this set | false |

Two macros help: `state_path(backend, server)` is the start of the name of every file that belongs to one server, inside `$RESULTS_DIR`,
and `server_file(backend, server)` is its last part.

## `project_tests`: one row per test

| Column | Meaning | If left out |
|---|---|---|
| `test` | Its name. Tests named `response <size>`, such as `response 12 MB`, are drawn together to show the effect of answer size | required |
| `target` | Path and query as a pattern: `/items/[1-9][0-9]{0,3}` asks for another id each time. Escape `?` as `\?` | required, except for `answer` tests |
| `sample` | One plain path. Its answer is compared between the servers | `target`, when that has no pattern in it |
| `kind` | `speed`: a load test. `stress`: one that may leave a server stuck, repeated at most 10 times. `long`: one long load. `ladder`: like `speed`, and what a test with `rates` is. `answer`: no load, only the answer is compared | `speed` |
| `connections` | A list: one test for each number | `[32]`, or `[1]` for `answer` |
| `method`, `headers`, `body` | `headers` is a list of `Name: value`. A body is sent as JSON | GET, or POST when there is a body |
| `body_file`, `form` | A file in `$RESULTS_DIR` to send as the body. With `form`, as a file upload named `file` | none |
| `expected` | The right status. Any other one counts as a failure | `200` |
| `rate` | Requests per second, fixed. The verdict then uses 99th percentile latency, if every server keeps up with the rate | as fast as it goes |
| `rates` | A list of rates: one test for each, named `<test> at <rate>/s`. The page draws latency as the traffic grows, and `capacity()` says what each server held. Start well below the limit and double | none |
| `load_seconds` | Length of the load, for `long` tests | the run's setting |
| `reconnect` | A new connection for every request | false |
| `before_load` | Shell commands run before each load, such as putting deleted rows back. `$url` is the server's address | nothing |
| `during` | A second load beside the measured one: `{method, target, connections, body, rate}` | none |
| `beside`, `beside_clients` | Other clients meanwhile: `idle` ones stay silent, `slow` ones never finish a request | none |
| `backends` | A list of the backends it runs on | all |
| `area` | A heading to group by | `tests` |

## Optional views

| View | One row per | Columns |
|---|---|---|
| `project_backends` | Backend, for the pages | `backend`, `title`, `family` (backends drawn together), `place` (order) |
| `project_fixes` | Change whose effect the page should show | `run_id` of a run that had both builds in it, `kind`, `measure`, `pull_request` (a full link), `title`, `story` |
| `project_layers` | Rule that puts a function of a profile in a layer | `layer`, `frame` (a regular expression). The later rule wins |
| `project_layer_groups` | Group of layers in the charts | `place`, `title`, `css` (`plan`, `run`, `database`, `session`, `web`, `rest`), `layers` |
