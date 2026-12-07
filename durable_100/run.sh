#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
core="$(cd ../../jido_core/jido && pwd)"
lib="$core/_build/test/lib"
if [[ ! -f "$lib/jido/ebin/Elixir.Jido.Durable.beam" || ! -d "$lib/postgrex/ebin" ]]; then
  echo "Set up a compiled Jido test checkout before running this spike." >&2
  exit 1
fi
pgbin="${PG_BIN:-/Applications/Postgres.app/Contents/Versions/17/bin}"
if [[ ! -x "$pgbin/initdb" ]]; then pgbin="$(pg_config --bindir)"; fi
out="${SPIKE_RESULTS:-$PWD/measurements-$(date +%Y%m%d-%H%M%S).ndjson}"
if [[ -e "$out" ]]; then echo "Choose a new results file: $out" >&2; exit 1; fi
tmp="$(mktemp -d /tmp/jido-durable100.XXXXXXXX)"
cleanup() {
  if [[ -f "$tmp/data/postmaster.pid" ]]; then
    "$pgbin/pg_ctl" -D "$tmp/data" -m fast -w stop || return 1
  fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
"$pgbin/initdb" -D "$tmp/data" --username=spike --auth-local=trust --auth-host=reject --no-locale --encoding=UTF8 >/dev/null
"$pgbin/pg_ctl" -D "$tmp/data" -l "$tmp/server.log" -o "-c listen_addresses='' -k $tmp -p 55432 -c autovacuum=off -c checkpoint_timeout=1h -c max_wal_size=4GB" -w start
"$pgbin/createdb" -h "$tmp" -p 55432 -U spike durable_spike_benchmark
export ERL_LIBS="$lib" SPIKE_PG_SOCKET="$tmp" SPIKE_PG_DATABASE=durable_spike_benchmark SPIKE_RESULTS="$out"
elixir bench.exs
elixir bench.exs concurrent
elixir bench.exs persist-exit
elixir bench.exs recover-exit
elixir ablation.exs > "${out%.ndjson}-ablation.ndjson"
python3 summarize.py "$out"

