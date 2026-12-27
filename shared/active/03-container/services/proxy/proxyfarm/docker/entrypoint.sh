#!/bin/sh
set -u

cd /app || exit 1

mode="${1:-console}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$mode" in
api)
  port="${PROXYFARM_API_PORT:-8899}"
  # First boot: api.py exits when the database does not exist yet, and the
  # database is created by the scheduler's first pass. Wait for it instead of
  # crash-looping (which also trips restart-count monitoring).
  db="${PROXYFARM_DB_PATH:-/app/data/proxydb.sqlite}"
  waited=0
  while [ ! -s "$db" ]; do
    if [ "$waited" -ge 1800 ]; then
      echo "proxyfarm api: database $db still missing after 1800s" >&2
      exit 1
    fi
    echo "proxyfarm api: waiting for database $db (created by scheduler first pass)" >&2
    sleep 15 &
    wait "$!"
    waited=$((waited + 15))
  done
  if [ -n "${PROXYFARM_API_KEY:-}" ]; then
    exec python -I api.py --host 0.0.0.0 --port "$port" --key "$PROXYFARM_API_KEY" "$@"
  fi
  exec python -I api.py --host 0.0.0.0 --port "$port" "$@"
  ;;
console)
  port="${PROXYFARM_CONSOLE_PORT:-8901}"
  if [ -n "${PROXYFARM_CONSOLE_KEY:-}" ]; then
    exec python console.py --host 0.0.0.0 --port "$port" --key "$PROXYFARM_CONSOLE_KEY" "$@"
  fi
  exec python console.py --host 0.0.0.0 --port "$port" "$@"
  ;;
scheduler)
  while :; do
    python -I scheduler.py run "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "proxyfarm scheduler pass failed with exit status $rc" >&2
      exit "$rc"
    fi
    sleep 900 &
    wait "$!"
  done
  ;;
help|-h|--help)
  cat <<'USAGE'
Usage: proxyfarm-entrypoint MODE [extra application arguments]

Modes:
  api        REST API on 0.0.0.0:8899 (override PROXYFARM_API_PORT;
             optional key via PROXYFARM_API_KEY)
  console    React console backend on 0.0.0.0:8901 (override
             PROXYFARM_CONSOLE_PORT; optional key via PROXYFARM_CONSOLE_KEY)
  scheduler  run scheduler.py immediately, then every 900 seconds
USAGE
  ;;
*)
  echo "unknown proxyfarm mode: $mode" >&2
  echo "expected one of: api, console, scheduler" >&2
  exit 64
  ;;
esac
