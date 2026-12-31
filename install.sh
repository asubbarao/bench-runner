#!/bin/bash
# Puts what the runner needs into tools/: the official DuckDB 2.0.0 and oha, both checked against a fixed checksum, and installs the DuckDB extensions.
# `bench-runner install` calls it. Run it again at any time: what is there already is kept. An extension that you built yourself: README.md, "If an extension is missing".
set -euo pipefail
tools=$(cd "$(dirname "$0")" && pwd)/tools; mkdir -p "$tools"
case "$(uname -s) $(uname -m)" in
    'Linux x86_64')
        duckdb_url=https://files.pythonhosted.org/packages/0c/4e/23b9734e839eef5f004b3b533f52fcd0ad8f1b9b8ae1b30f4c02a4678b19/duckdb_cli-2.0.0-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl
        duckdb_sum=3bc5fc0cdf0736270cc9e88bea6d16bc01c3a093f504a52557af100693202dbf
        oha_url=https://github.com/hatoo/oha/releases/download/v1.17.0/oha-linux-amd64 oha_sum=85c6eb98066b8c8bd513b2dd96fafd8f9863249ea653606bae1ca2e3a75c43d2 ;;
    'Linux aarch64')
        duckdb_url=https://files.pythonhosted.org/packages/d2/19/afc598497a5413658be7611a3b51c1dbd4893d0dcb816f8198b7adb56e7a/duckdb_cli-2.0.0-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.whl
        duckdb_sum=407ed63d6bf84990e7ddcc6d03fa32f8554edb0b00db392a59bb70df2cfb6cb6
        oha_url=https://github.com/hatoo/oha/releases/download/v1.17.0/oha-linux-arm64 oha_sum=0b360c858f6277a5fca691d38adbd2dbc8c344d049ddf1a12fee8a762351ea24 ;;
    *) echo "bench-runner runs on Linux only, not on $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
fetch() { curl -fsSL --retry 3 -o "$3" "$1" && echo "$2  $3" | sha256sum --quiet -c -; }

for tool in curl jq ss taskset setsid pgrep unzip; do command -v "$tool" > /dev/null || missing="${missing:-} $tool"; done
[ -z "${missing:-}" ] || { echo "Install these first:$missing (on Debian and Ubuntu: apt install curl jq iproute2 util-linux procps unzip)" >&2; exit 1; }

if [ ! -x "$tools/duckdb" ]; then
    fetch "$duckdb_url" "$duckdb_sum" "$tools/duckdb.whl"
    unzip -pq "$tools/duckdb.whl" duckdb_cli/duckdb > "$tools/duckdb.part" && chmod +x "$tools/duckdb.part" && mv "$tools/duckdb.part" "$tools/duckdb"; rm "$tools/duckdb.whl"
fi
if [ ! -x "$tools/oha" ]; then fetch "$oha_url" "$oha_sum" "$tools/oha.part"; chmod +x "$tools/oha.part"; mv "$tools/oha.part" "$tools/oha"; fi

folder=${EXTENSIONS_DIR:-}
sql() { "${RUNNER_BIN:-$tools/duckdb}" -unsigned -no-agent -batch -init /dev/null :memory: -c "$1" 2>&1; }
works() { local file="$folder/$1.duckdb_extension"; if [ -n "$folder" ] && [ -f "$file" ]; then sql "LOAD '$file'; $2"; else sql "LOAD $1; $2"; fi > /dev/null; }
failed=0
while IFS='|' read -r name purpose check; do
    said=''
    if ! works "$name" "$check"; then
        # Query.Farm publishes its extensions for DuckDB 2.0 in a repository of its own; the community repository only holds a note that says so.
        case "$name" in
            tera | shellfs | quickjs) from=query_farm; first="SET allow_extension_repositories = 'allowed'; CREATE EXTENSION REPOSITORY IF NOT EXISTS query_farm WITH PREFIX 'https://duckdb-extensions.query.farm';" ;;
            *) from=community; first='' ;;
        esac
        said=$(sql "$first FORCE INSTALL $name FROM $from; LOAD $name; $check" | grep -m 1 -A 12 Error | tr -s '\n ' ' ') || true
    fi
    if works "$name" "$check"; then echo "ok       $name"; else echo "missing  $name: $purpose"; [ -z "$said" ] || echo "         DuckDB says: ${said:0:900}"; case "$purpose" in required*) failed=1 ;; esac; fi
done <<'L'
quackapi|required, from December 2026 or later. README.md says how to build it|CREATE OR REPLACE QUEUE check_age WITH (max_attempts = 1)
tera|required|
shellfs|required|
quickjs|without it there is no results page|
duckfn_kuva|without it there is no live page|
quack_flamegraph|without it there are no flame graphs|
L
[ "$failed" = 0 ] || exit 1
echo "Ready. Try: ./bench-runner run examples/two-servers --repeats 6 --seconds 1 --warmup 500ms"
