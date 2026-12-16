#!/bin/sh
set -eu

require_env() {
  name="$1"
  eval "value=\${$name:-}"
  if [ -z "$value" ]; then
    echo "gbrain-entrypoint: required environment variable $name is not set" >&2
    exit 1
  fi
}

require_env GBRAIN_PORT
require_env GBRAIN_BIND_ADDRESS
require_env GBRAIN_PUBLIC_URL
require_env GBRAIN_DATABASE_URL
require_env GBRAIN_ADMIN_BOOTSTRAP_TOKEN

mkdir -p "$GBRAIN_HOME" "$HOME"

if [ ! -f "$GBRAIN_HOME/.gbrain/config.json" ]; then
  echo "gbrain-entrypoint: initializing PostgreSQL-backed brain in $GBRAIN_HOME/.gbrain" >&2
  gbrain init --non-interactive --no-embedding --search-mode conservative --db-only
fi

exec gbrain serve --http \
  --port "$GBRAIN_PORT" \
  --bind "$GBRAIN_BIND_ADDRESS" \
  --public-url "$GBRAIN_PUBLIC_URL" \
  --suppress-bootstrap-token
