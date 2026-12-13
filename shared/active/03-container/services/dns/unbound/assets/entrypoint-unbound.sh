#!/usr/bin/env bash
# Entrypoint script for Unbound container.
# Substitutes environment variables into the config file and starts Unbound.
# Supports three modes via UNBOUND_MODE env var:
#   validator — validating cache between CoreDNS and fallback tiers
#   tor       — Unbound over Tor (Tier 3)
#   root      — Unbound recursive to root (Tier 10)

set -uo pipefail

UNBOUND_MODE="${UNBOUND_MODE:-validator}"
BASE_CONFIG_PATH="/etc/unbound"
TEMPLATE_FILE="/templates${BASE_CONFIG_PATH}/unbound-${UNBOUND_MODE}.conf.template"
DEST_CONFIG_FILE="${BASE_CONFIG_PATH}/unbound.conf"

echo "[ENTRYPOINT] Starting Unbound entrypoint script" >&2
echo "[ENTRYPOINT] UNBOUND_MODE=${UNBOUND_MODE}" >&2

if [ ! -r "$TEMPLATE_FILE" ]; then
  echo "[ENTRYPOINT] ERROR: Template file not found at $TEMPLATE_FILE" >&2
  echo "[ENTRYPOINT] Available templates:" >&2
  ls -la "/templates${BASE_CONFIG_PATH}/" 2>/dev/null || echo "[ENTRYPOINT] No template directory found" >&2
  exit 1
fi

echo "[ENTRYPOINT] Rendering config from ${TEMPLATE_FILE}" >&2
cp "$TEMPLATE_FILE" "$DEST_CONFIG_FILE"
chmod 644 "$DEST_CONFIG_FILE"

# Substitute only when legacy runtime placeholders are present. Linux
# deployments now render final configuration host-side; the initial copy above
# is then already the exact artifact whose hash was validated on the host.
if grep -qE '\{(DNS|PROXY)_[A-Z0-9_]+\}|\{\{[[:space:]]*(dns|proxy)_[a-z0-9_]+[[:space:]]*\}\}' "$TEMPLATE_FILE"; then
  for env_var in $(env | grep -E '^(DNS_|PROXY_)' | cut -d= -f1); do
    env_value="${!env_var}"
    local_name=$(printf '%s' "$env_var" | tr '[:upper:]' '[:lower:]')
    sed -i "s|{${env_var}}|${env_value}|g" "$DEST_CONFIG_FILE"
    sed -i "s|{{ ${local_name} }}|${env_value}|g" "$DEST_CONFIG_FILE"
  done
else
  echo "[ENTRYPOINT] Template is already host-rendered; copied verbatim" >&2
fi

echo "[ENTRYPOINT] Config rendered, starting Unbound..." >&2

# Initialize or refresh root.key for DNSSEC validation.
# Pattern adopted from desec-stack unbound/entrypoint.sh:
# Run unbound-anchor on every start to keep the trust anchor current.
# Exit code 1 means the anchor was updated (not an error); if the network
# is unavailable, unbound-anchor writes the built-in anchor instead.
ROOT_KEY="/var/lib/unbound/root.key"
BUNDLED_KEY="/usr/share/dnssec-keys/root.key"
echo "[ENTRYPOINT] Refreshing root trust anchor..." >&2
unbound-anchor -a "$ROOT_KEY" 2>&1
anchor_rc=$?
# unbound-anchor exit codes: 0 = anchor current, 1 = anchor updated —
# both are success. Only a real failure (network unreachable, bad
# signature) falls through to the bundled seed.
if [ "$anchor_rc" -eq 0 ] || [ "$anchor_rc" -eq 1 ]; then
  echo "[ENTRYPOINT] root.key refreshed (rc=$anchor_rc)" >&2
elif [ -s "$BUNDLED_KEY" ]; then
  echo "[ENTRYPOINT] unbound-anchor could not fetch, using bundled root trust anchor" >&2
  cp "$BUNDLED_KEY" "$ROOT_KEY"
elif [ ! -s "$ROOT_KEY" ]; then
  echo "[ENTRYPOINT] ERROR: No root trust anchor available" >&2
  exit 1
else
  echo "[ENTRYPOINT] unbound-anchor failed, keeping existing root.key" >&2
fi
chown unbound:unbound "$ROOT_KEY" 2>/dev/null || true
chmod 644 "$ROOT_KEY"

exec unbound -d -c "$DEST_CONFIG_FILE"
