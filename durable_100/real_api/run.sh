#!/usr/bin/env bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
export ERL_LIBS="$(cd ../../jido_core/jido && pwd)/_build/test/lib"
pgbin="${PG_BIN:-/Applications/Postgres.app/Contents/Versions/17/bin}"
if [[ ! -x "$pgbin/initdb" ]]; then pgbin="$(pg_config --bindir)"; fi
export SPIKE_RESULTS="${SPIKE_RESULTS:-$PWD/real_api/run-$(date +%Y%m%d-%H%M%S).ndjson}"
if [[ -e "$SPIKE_RESULTS" ]]; then echo "Choose a new output file" >&2; exit 1; fi
export SPIKE_PG_SOCKET="$(mktemp -d /tmp/jido-api25.XXXXXXXX)"
export SPIKE_PG_DATABASE=durable_spike_api25
cleanup() {
  if [[ -f "$SPIKE_PG_SOCKET/data/postmaster.pid" ]]; then
    "$pgbin/pg_ctl" -D "$SPIKE_PG_SOCKET/data" -m fast -w stop || return 1
  fi
  rm -rf -- "$SPIKE_PG_SOCKET"
}
trap cleanup EXIT
"$pgbin/initdb" -D "$SPIKE_PG_SOCKET/data" --username=spike --auth-local=trust --auth-host=reject --no-locale --encoding=UTF8 >/dev/null
"$pgbin/pg_ctl" -D "$SPIKE_PG_SOCKET/data" -l "$SPIKE_PG_SOCKET/server.log" -o "-c listen_addresses='' -k $SPIKE_PG_SOCKET -p 55432 -c autovacuum=off -c checkpoint_timeout=1h -c max_wal_size=4GB" -w start
"$pgbin/createdb" -h "$SPIKE_PG_SOCKET" -p 55432 -U spike "$SPIKE_PG_DATABASE"
for task in ${API_TASKS:-measure contracts public-contracts persist recover ownership migration disconnect layout}; do
  for mode in ${API_MODES:-baseline paged rolling 10 25 native25 journal25}; do
    if [[ "$task" != measure && "$task" != layout && "$mode" != baseline && "$mode" != journal25 ]]; then continue; fi
    if [[ "$task" == layout && "$mode" != journal25 && "$mode" != native25 ]]; then continue; fi
    if [[ "$task" == migration ]]; then
      if [[ "$mode" == journal25 ]]; then
        elixir bench.exs api baseline seed-legacy
        elixir bench.exs api journal25 verify-legacy
      fi
      continue
    fi
    if [[ "$task" == ownership || "$task" == disconnect ]]; then
      role_prefix=""
      if [[ "$task" == disconnect ]]; then
        if [[ "$mode" != journal25 ]]; then continue; fi
        role_prefix="lease-"
      fi
      elixir bench.exs api "$mode" "${role_prefix}holder" &
      holder=$!
      gate_table=cross_owner
      if [[ "$task" == disconnect ]]; then gate_table=lease_fault; fi
      for ((i=0; i<150; i++)); do
        ready=$("$pgbin/psql" -h "$SPIKE_PG_SOCKET" -p 55432 -U spike -d "$SPIKE_PG_DATABASE" -Atqc "SELECT to_regclass('$gate_table') IS NOT NULL")
        if [[ "$ready" == t ]]; then
          gate="mode='$mode' AND marker='ready'"
          if [[ "$gate_table" == lease_fault ]]; then gate="marker LIKE 'pid:%'"; fi
          ready=$("$pgbin/psql" -h "$SPIKE_PG_SOCKET" -p 55432 -U spike -d "$SPIKE_PG_DATABASE" -Atqc "SELECT EXISTS(SELECT 1 FROM $gate_table WHERE $gate)")
          if [[ "$ready" == t ]]; then break; fi
        fi
        if ! kill -0 "$holder" 2>/dev/null; then wait "$holder"; exit 1; fi
        sleep 0.2
      done
      elixir bench.exs api "$mode" "${role_prefix}contender" || { kill "$holder" 2>/dev/null || true; wait "$holder" || true; exit 1; }
      wait "$holder"
    else
      elixir bench.exs api "$mode" "$task"
    fi
  done
done
