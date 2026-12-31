#!/bin/bash
# Puts what the runner needs into tools/: the official DuckDB 2.0.1 and oha, both checked against a fixed checksum, and installs the DuckDB extensions.
# `bench-runner install` calls it. Run it again at any time: what is there already is kept. An extension that you built yourself: README.md, "If an extension is missing".
set -euo pipefail
tools=$(cd "$(dirname "$0")" && pwd)/tools; mkdir -p "$tools"
case "$(uname -s) $(uname -m)" in
    'Linux x86_64')
        duckdb_url=https://files.pythonhosted.org/packages/6a/a4/402c39041ccd4a0f6fac4e63ae42215a42d11336bace1278c48541febdf8/duckdb_cli-2.0.1-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl
        duckdb_sum=44131cf22c717febcb9bb9f1ae117690f1e2ff6947a3154150ddf2ad40d8b31b
        oha_url=https://github.com/hatoo/oha/releases/download/v1.17.0/oha-linux-amd64 oha_sum=85c6eb98066b8c8bd513b2dd96fafd8f9863249ea653606bae1ca2e3a75c43d2 ;;
    'Linux aarch64')
        duckdb_url=https://files.pythonhosted.org/packages/33/f1/88537dac2de8dcf1560eeeaa2da05576abf8c54c6ec8d5f2190a5d6a05ce/duckdb_cli-2.0.1-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.whl
        duckdb_sum=0086b3175b3bb7867fcc26558729c1764b61eb86f968fb14a7a4eac66105e028
        oha_url=https://github.com/hatoo/oha/releases/download/v1.17.0/oha-linux-arm64 oha_sum=0b360c858f6277a5fca691d38adbd2dbc8c344d049ddf1a12fee8a762351ea24 ;;
    *) echo "bench-runner runs on Linux only, not on $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
fetch() { curl -fsSL --retry 3 -o "$3" "$1" && echo "$2  $3" | sha256sum --quiet -c -; }

for tool in curl jq ss taskset setsid pgrep unzip; do command -v "$tool" > /dev/null || missing="${missing:-} $tool"; done
[ -z "${missing:-}" ] || { echo "Install these first:$missing (on Debian and Ubuntu: apt install curl jq iproute2 util-linux procps unzip)" >&2; exit 1; }

if ! "$tools/duckdb" --version 2> /dev/null | grep -q "^v2\.0\.1 "; then
    fetch "$duckdb_url" "$duckdb_sum" "$tools/duckdb.whl"
    unzip -pq "$tools/duckdb.whl" duckdb_cli/duckdb > "$tools/duckdb.part" && chmod +x "$tools/duckdb.part" && mv "$tools/duckdb.part" "$tools/duckdb"; rm "$tools/duckdb.whl"
fi
if [ ! -x "$tools/oha" ]; then fetch "$oha_url" "$oha_sum" "$tools/oha.part"; chmod +x "$tools/oha.part"; mv "$tools/oha.part" "$tools/oha"; fi

folder=${EXTENSIONS_DIR:-}
sql() { "${RUNNER_BIN:-$tools/duckdb}" -unsigned -no-agent -batch -init /dev/null :memory: -c "$1" 2>&1; }
signed() { "${RUNNER_BIN:-$tools/duckdb}" -no-agent -batch -init /dev/null :memory: -c "$1" 2>&1; }       # refuses an extension with a wrong signature
works() { local file="$folder/$1.duckdb_extension"; if [ -n "$folder" ] && [ -f "$file" ]; then sql "LOAD '$file'; $2"; else sql "LOAD $1; $2"; fi > /dev/null; }
# Query.Farm publishes its extensions for DuckDB 2.0 in a repository of its own; the community repository only holds a note that says so.
# DuckDB keeps such an extension in a folder where only LOAD ... FROM finds it. So once DuckDB has checked its signature, it is installed again from that file, for LOAD.
from_query_farm() {
    local file said allow="SET allow_extension_repositories = 'allowed'"
    said=$(signed "$allow; CREATE EXTENSION REPOSITORY IF NOT EXISTS query_farm WITH PREFIX '${QUERY_FARM:-https://duckdb-extensions.query.farm}'") &&
        said=$(signed "$allow; FORCE INSTALL $1 FROM query_farm; LOAD $1 FROM query_farm") || { echo "$said"; return; }
    file=$(ls "$HOME"/.duckdb/extensions/$version/*/repositories/query_farm/"$1".duckdb_extension) && sql "FORCE INSTALL '$file'"
}
version=$(sql "COPY (SELECT version()) TO '/dev/stdout' (HEADER false)" | head -1)
built() { sql "COPY (SELECT extension_version FROM duckdb_extensions() WHERE extension_name = '$1') TO '/dev/stdout' (HEADER false)" | head -1; }
failed=0
while IFS='|' read -r name purpose check; do
    said=''
    if ! works "$name" "$check"; then
        case "$name" in
            tera | shellfs | quickjs) said=$(from_query_farm "$name") ;;
            *) said=$(sql "FORCE INSTALL $name FROM community") ;;
        esac || true
        [ -n "$said" ] || said=$(sql "LOAD $name; $check") || true
        said=$(grep -m 1 -A 12 Error <<< "$said" | tr -s '\n ' ' ') || true
    fi
    if works "$name" "$check"; then echo "ok       $name $(built "$name")"; else echo "missing  $name $(built "$name"): $purpose"; [ -z "$said" ] || echo "         DuckDB says: ${said:0:900}"; case "$purpose" in required*) failed=1 ;; esac; fi
done <<'L'
quackapi|required, from December 2026 or later. README.md says how to build it|SET quackapi_job_workers = 1; CREATE OR REPLACE QUEUE check_age WITH (max_attempts = 1)
tera|required|
shellfs|required|
quickjs|without it there is no results page|
duckfn_kuva|without it there is no live page|
quack_flamegraph|without it there are no flame graphs|
L
[ "$failed" = 0 ] || exit 1
echo "Ready. Try: ./bench-runner run examples/two-servers --repeats 6 --seconds 1 --warmup 500ms"
