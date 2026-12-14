#!/usr/bin/env bash
# Verify whether fresh UDP/41641 probes reach oci-cloud-server through the
# Oracle VCN, and report Tailscale direct-vs-relay path state.
#
# Read-only by design: the only remote action is a time-bounded tcpdump over
# ssh. No firewall, VCN, Tailscale, or host configuration is changed.
#
# Usage: scripts/verify-oci-tailscale-udp-ingress.sh [--help]

set -uo pipefail

OCI_SSH_HOST="${OCI_SSH_HOST:-oci}"
PUBLIC_IP="${OCI_PUBLIC_IP:-161.153.91.163}"
UDP_PORT="${TAILSCALE_UDP_PORT:-41641}"
INTERFACE="${OCI_INTERFACE:-enp0s6}"
PROBE_COUNT=5
CAPTURE_SECONDS=10
STARTUP_TIMEOUT=6
PEER_REGEX='oci'
TAILSCALE_PINGS=6
PROBE_VIA=''
SKIP_PROBE=0
SKIP_TAILSCALE=0
PATH_SSH_HOSTS=()

usage() {
  cat <<'USAGE'
Usage: scripts/verify-oci-tailscale-udp-ingress.sh [options]

Runs two read-only verification checks for the OCI/Tailscale UDP ingress
problem:

  1. UDP arrival probe: starts a time-bounded tcpdump on oci-cloud-server,
     sends plaintext UDP probe datagrams with a unique token to the instance's
     public IP at udp/41641, and reports whether the token was observed on
     the OCI interface.
  2. Tailscale path report: parses `tailscale status --json` and prints
     direct/relay/idle state per peer. The peer matching --peer-regex
     (default: oci) must have a current direct path for the check to pass.

Exit status:
  0  all enabled checks passed
  1  one or more verification checks failed
  2  usage, prerequisite, or execution error

Options:
  --oci-ssh HOST         ssh host for OCI (default: oci)
  --public-ip IPv4       OCI instance public IP (default: 161.153.91.163)
  --port N               Tailscale UDP port (default: 41641)
  --interface IFACE      OCI capture interface (default: enp0s6)
  --probe-count N        Number of UDP probes (default: 5)
  --capture-seconds N    Remote tcpdump duration (default: 10)
  --probe-via SSH_HOST   Send UDP probes through a LAN host over ssh instead
                         of from this machine
  --peer-regex REGEX     Target peer regex for tailscale status (default: oci)
  --path-ssh SSH_HOST    Additionally collect `tailscale status --json` over
                         ssh from HOST; may be repeated
  --tailscale-pings N    tailscale ping attempts before reading status
                         (default: 6)
  --probe-only           Only run the OCI UDP arrival probe
  --tailscale-only       Only run the Tailscale path report
  --help                 Show this help

Examples:
  scripts/verify-oci-tailscale-udp-ingress.sh
  scripts/verify-oci-tailscale-udp-ingress.sh --probe-via lzkmbp2016
  scripts/verify-oci-tailscale-udp-ingress.sh --tailscale-only --path-ssh kckinai
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --oci-ssh) OCI_SSH_HOST="${2:?missing value for --oci-ssh}"; shift 2 ;;
    --public-ip) PUBLIC_IP="${2:?missing value for --public-ip}"; shift 2 ;;
    --port) UDP_PORT="${2:?missing value for --port}"; shift 2 ;;
    --interface) INTERFACE="${2:?missing value for --interface}"; shift 2 ;;
    --probe-count) PROBE_COUNT="${2:?missing value for --probe-count}"; shift 2 ;;
    --capture-seconds) CAPTURE_SECONDS="${2:?missing value for --capture-seconds}"; shift 2 ;;
    --probe-via) PROBE_VIA="${2:?missing value for --probe-via}"; shift 2 ;;
    --peer-regex) PEER_REGEX="${2:?missing value for --peer-regex}"; shift 2 ;;
    --path-ssh) PATH_SSH_HOSTS+=("${2:?missing value for --path-ssh}"); shift 2 ;;
    --tailscale-pings) TAILSCALE_PINGS="${2:?missing value for --tailscale-pings}"; shift 2 ;;
    --probe-only) SKIP_TAILSCALE=1; shift ;;
    --tailscale-only) SKIP_PROBE=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

info() { printf 'INFO: %s\n' "$*"; }
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
error() { printf 'ERROR: %s\n' "$*" >&2; }

validate_inputs() {
  case "$PUBLIC_IP" in
    ''|*[!0-9.]*) error "invalid IPv4 address: $PUBLIC_IP"; return 2 ;;
  esac
  case "$UDP_PORT" in
    ''|*[!0-9]*) error "invalid UDP port: $UDP_PORT"; return 2 ;;
  esac
  case "$PROBE_COUNT" in
    ''|*[!0-9]*) error "invalid probe count: $PROBE_COUNT"; return 2 ;;
  esac
  case "$CAPTURE_SECONDS" in
    ''|*[!0-9]*) error "invalid capture duration: $CAPTURE_SECONDS"; return 2 ;;
  esac
  case "$TAILSCALE_PINGS" in
    ''|*[!0-9]*) error "invalid tailscale ping count: $TAILSCALE_PINGS"; return 2 ;;
  esac
  case "$INTERFACE" in
    ''|*[!A-Za-z0-9_.:-]*) error "invalid interface name: $INTERFACE"; return 2 ;;
  esac
  case "$OCI_SSH_HOST" in
    ''|*[[:space:]]*) error "invalid ssh host: $OCI_SSH_HOST"; return 2 ;;
  esac
  if [ "$UDP_PORT" -lt 1 ] || [ "$UDP_PORT" -gt 65535 ]; then
    error "UDP port out of range: $UDP_PORT"
    return 2
  fi
  if [ "$PROBE_COUNT" -lt 1 ] || [ "$CAPTURE_SECONDS" -lt 3 ] || [ "$TAILSCALE_PINGS" -lt 1 ]; then
    error "probe count and tailscale pings must be >=1; capture seconds must be >=3"
    return 2
  fi
  return 0
}

find_tailscale() {
  if command -v tailscale >/dev/null 2>&1; then
    command -v tailscale
    return 0
  fi
  if [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then
    printf '%s\n' /Applications/Tailscale.app/Contents/MacOS/Tailscale
    return 0
  fi
  return 1
}

write_helper_scripts() {
  cat > "$WORKDIR/send-udp-probes.py" <<'PY'
import socket
import sys
import time

ip = sys.argv[1]
port = int(sys.argv[2])
token = sys.argv[3]
count = int(sys.argv[4])

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
try:
    for seq in range(1, count + 1):
        payload = f"{token}-{seq}".encode("ascii")
        sock.sendto(payload, (ip, port))
        print(f"sent udp probe {seq}/{count} to {ip}:{port} token={token}-{seq}")
        time.sleep(0.25)
finally:
    sock.close()
PY

  cat > "$WORKDIR/extract-tailscale-target.py" <<'PY'
import json
import re
import sys

path = sys.argv[1]
peer_pattern = re.compile(sys.argv[2], re.IGNORECASE)
with open(path, "r", encoding="utf-8") as fh:
    data = json.load(fh)
peers = data.get("Peer") or {}
peer_iter = list(peers.values()) if isinstance(peers, dict) else peers
matches = []
for peer in peer_iter:
    hostname = str(peer.get("HostName") or "")
    dns_name = str(peer.get("DNSName") or "").rstrip(".")
    if peer_pattern.search(hostname) or peer_pattern.search(dns_name):
        ips = peer.get("TailscaleIPs") or []
        if ips:
            matches.append((dns_name or hostname, str(ips[0])))
if not matches:
    sys.exit(1)
print(sorted(matches)[0][1])
PY

  cat > "$WORKDIR/analyze-tailscale.py" <<'PY'
import json
import re
import sys

path = sys.argv[1]
scope = sys.argv[2]
peer_pattern = re.compile(sys.argv[3], re.IGNORECASE)

with open(path, "r", encoding="utf-8") as fh:
    data = json.load(fh)

peers = data.get("Peer") or {}
if isinstance(peers, dict):
    peer_iter = list(peers.values())
elif isinstance(peers, list):
    peer_iter = peers
else:
    peer_iter = []

rows = []
matches = []
for peer in peer_iter:
    hostname = str(peer.get("HostName") or "")
    dns_name = str(peer.get("DNSName") or "").rstrip(".")
    online = bool(peer.get("Online"))
    active = bool(peer.get("Active"))
    current = str(peer.get("CurAddr") or "")
    relay = str(peer.get("Relay") or "")
    if not online:
        state = "offline"
    elif current:
        state = "direct"
    elif active:
        state = "relay"
    else:
        state = "idle/no-direct"
    target = bool(peer_pattern.search(hostname) or peer_pattern.search(dns_name))
    row = {
        "host": hostname or "-",
        "dns": dns_name or "-",
        "state": state,
        "relay": relay or "-",
        "current": current or "-",
        "target": target,
    }
    rows.append(row)
    if target:
        matches.append(row)

print(f"tailscale path report scope={scope}")
print(f"{'PEER':34} {'STATE':15} {'RELAY':8} CURRENT-ENDPOINT")
for row in sorted(rows, key=lambda item: (not item["target"], item["dns"])):
    peer_name = row["dns"] if len(row["dns"]) <= 34 else row["dns"][:31] + "..."
    marker = "*" if row["target"] else " "
    print(f"{marker}{peer_name:33} {row['state']:15} {row['relay']:8} {row['current']}")

if not matches:
    print(f"target-result=no-matching-peer regex={sys.argv[3]!r}")
    sys.exit(1)

direct = [row for row in matches if row["state"] == "direct"]
for row in matches:
    print(f"target-peer={row['dns']} state={row['state']} current={row['current']} relay={row['relay']}")

if direct:
    print(f"target-result=direct matched={len(matches)} direct={len(direct)}")
    sys.exit(0)

print(f"target-result=no-direct-path matched={len(matches)}")
sys.exit(1)
PY
}

run_udp_probe() {
  local token capture_filter remote_cmd capture_pid rc observed_count

  info "UDP probe target: ${PUBLIC_IP}:${UDP_PORT}/udp; capture: ssh ${OCI_SSH_HOST} interface ${INTERFACE}"
  if ! ssh -o BatchMode=yes -o ConnectTimeout=8 "$OCI_SSH_HOST" \
      "command -v tcpdump >/dev/null 2>&1 && sudo -n true" >/dev/null 2>"$WORKDIR/ssh-precheck.err"; then
    error "ssh/tcpdump/sudo precheck failed for ${OCI_SSH_HOST}:"
    sed -n '1,12p' "$WORKDIR/ssh-precheck.err" >&2
    return 2
  fi

  token="OCIP-$(date +%s)-$$-${RANDOM}"
  # BPF matches the fixed ASCII prefix 'OCIP' at the start of the UDP payload,
  # so active WireGuard flows do not produce thousands of unrelated packets.
  capture_filter="udp port ${UDP_PORT} and udp[8:4] = 0x4f434950"
  remote_cmd="sudo -n timeout ${CAPTURE_SECONDS}s tcpdump -l -nn -i ${INTERFACE} -A '${capture_filter}'"

  : > "$WORKDIR/tcpdump.out"
  : > "$WORKDIR/tcpdump.err"
  ssh -o BatchMode=yes -o ConnectTimeout=8 "$OCI_SSH_HOST" "$remote_cmd" \
    > "$WORKDIR/tcpdump.out" 2> "$WORKDIR/tcpdump.err" &
  capture_pid=$!

  for _ in $(seq 1 "$STARTUP_TIMEOUT"); do
    if grep -q 'listening on' "$WORKDIR/tcpdump.err" 2>/dev/null; then
      break
    fi
    if ! kill -0 "$capture_pid" 2>/dev/null; then
      break
    fi
    sleep 1
  done

  if ! kill -0 "$capture_pid" 2>/dev/null; then
    wait "$capture_pid"
    rc=$?
    error "remote tcpdump exited before probing (rc=$rc):"
    sed -n '1,20p' "$WORKDIR/tcpdump.err" >&2
    return 2
  fi

  if ! grep -q 'listening on' "$WORKDIR/tcpdump.err" 2>/dev/null; then
    warn "tcpdump startup was not confirmed within ${STARTUP_TIMEOUT}s; probing anyway"
  fi

  info "sending ${PROBE_COUNT} marked UDP probes (token prefix ${token})"
  if [ -n "$PROBE_VIA" ]; then
    if ! ssh -o BatchMode=yes -o ConnectTimeout=8 "$PROBE_VIA" \
        python3 - "$PUBLIC_IP" "$UDP_PORT" "$token" "$PROBE_COUNT" \
        < "$WORKDIR/send-udp-probes.py" > "$WORKDIR/probe.out" 2> "$WORKDIR/probe.err"; then
      error "failed to send probes through ${PROBE_VIA}:"
      sed -n '1,12p' "$WORKDIR/probe.err" >&2
      kill "$capture_pid" 2>/dev/null
      wait "$capture_pid" 2>/dev/null
      return 2
    fi
  else
    if ! python3 "$WORKDIR/send-udp-probes.py" "$PUBLIC_IP" "$UDP_PORT" "$token" "$PROBE_COUNT" \
        > "$WORKDIR/probe.out" 2> "$WORKDIR/probe.err"; then
      error "failed to send local probes:"
      sed -n '1,12p' "$WORKDIR/probe.err" >&2
      kill "$capture_pid" 2>/dev/null
      wait "$capture_pid" 2>/dev/null
      return 2
    fi
  fi
  sed -n '1,8p' "$WORKDIR/probe.out"

  wait "$capture_pid"
  rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
    error "remote tcpdump/ssh failed with rc=$rc:"
    sed -n '1,20p' "$WORKDIR/tcpdump.err" >&2
    return 2
  fi

  observed_count=$(grep -o -F "$token" "$WORKDIR/tcpdump.out" 2>/dev/null | wc -l | tr -d ' ')
  capture_summary=$(sed -n '/packets captured/p;/packets received by filter/p;/packets dropped/p' "$WORKDIR/tcpdump.err" | tr '\n' '; ' | sed 's/; $//')
  if [ "${observed_count:-0}" -gt 0 ]; then
    pass "OCI observed ${observed_count} marked UDP probe packet(s) on ${INTERFACE} (${capture_summary:-capture summary unavailable})"
    return 0
  fi

  fail "no marked UDP probe arrived at OCI (${capture_summary:-capture summary unavailable})"
  return 1
}

collect_tailscale_local() {
  local ts_bin target_ip rc
  if ! ts_bin=$(find_tailscale); then
    error "tailscale CLI not found locally"
    return 2
  fi
  if ! "$ts_bin" status --json > "$WORKDIR/tailscale-local-before.json" 2> "$WORKDIR/tailscale-local.err"; then
    error "local tailscale status failed:"
    sed -n '1,10p' "$WORKDIR/tailscale-local.err" >&2
    return 2
  fi
  if ! target_ip=$(python3 "$WORKDIR/extract-tailscale-target.py" "$WORKDIR/tailscale-local-before.json" "$PEER_REGEX"); then
    fail "no local Tailscale peer matches regex: $PEER_REGEX"
    return 1
  fi
  info "warming local Tailscale path to $target_ip with $TAILSCALE_PINGS tailscale ping attempt(s)"
  "$ts_bin" ping -c "$TAILSCALE_PINGS" "$target_ip" > "$WORKDIR/tailscale-local-ping.out" 2>&1
  sed -n '1,12p' "$WORKDIR/tailscale-local-ping.out"
  sleep 1
  if ! "$ts_bin" status --json > "$WORKDIR/tailscale-local.json" 2> "$WORKDIR/tailscale-local.err"; then
    error "local tailscale status failed after ping:"
    sed -n '1,10p' "$WORKDIR/tailscale-local.err" >&2
    return 2
  fi
  python3 "$WORKDIR/analyze-tailscale.py" "$WORKDIR/tailscale-local.json" "local" "$PEER_REGEX"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    pass "local Tailscale target peer has a direct path"
  else
    fail "local Tailscale target peer does not have a direct path"
  fi
  return "$rc"
}

collect_tailscale_ssh() {
  local host="$1" out before pingout target_ip rc
  out="$WORKDIR/tailscale-ssh-${host//[^A-Za-z0-9_.-]/_}.json"
  before="$WORKDIR/tailscale-ssh-${host//[^A-Za-z0-9_.-]/_}-before.json"
  pingout="$WORKDIR/tailscale-ssh-${host//[^A-Za-z0-9_.-]/_}-ping.out"
  if ! ssh -o BatchMode=yes -o ConnectTimeout=8 "$host" tailscale status --json \
      > "$before" 2> "$WORKDIR/tailscale-ssh.err"; then
    error "initial tailscale status over ssh failed for ${host}:"
    sed -n '1,10p' "$WORKDIR/tailscale-ssh.err" >&2
    return 2
  fi
  if ! target_ip=$(python3 "$WORKDIR/extract-tailscale-target.py" "$before" "$PEER_REGEX"); then
    fail "no Tailscale peer on ${host} matches regex: $PEER_REGEX"
    return 1
  fi
  info "warming Tailscale path from ${host} to $target_ip with $TAILSCALE_PINGS tailscale ping attempt(s)"
  ssh -o BatchMode=yes -o ConnectTimeout=8 "$host" \
      tailscale ping -c "$TAILSCALE_PINGS" "$target_ip" > "$pingout" 2>&1
  sed -n '1,12p' "$pingout"
  sleep 1
  if ! ssh -o BatchMode=yes -o ConnectTimeout=8 "$host" tailscale status --json \
      > "$out" 2> "$WORKDIR/tailscale-ssh.err"; then
    error "tailscale status over ssh failed for ${host}:"
    sed -n '1,10p' "$WORKDIR/tailscale-ssh.err" >&2
    return 2
  fi
  python3 "$WORKDIR/analyze-tailscale.py" "$out" "ssh:${host}" "$PEER_REGEX"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    pass "Tailscale target peer is direct from ${host}"
  else
    fail "Tailscale target peer is not direct from ${host}"
  fi
  return "$rc"
}

validate_inputs || exit 2
if ! command -v python3 >/dev/null 2>&1; then
  error "python3 is required"
  exit 2
fi
if ! command -v ssh >/dev/null 2>&1; then
  error "ssh is required"
  exit 2
fi

WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/oci-tailscale-verify.XXXXXX") || exit 2
trap 'rm -rf "$WORKDIR"' EXIT HUP INT TERM
write_helper_scripts

overall_rc=0
probe_rc=0
tailscale_rc=0

if [ "$SKIP_PROBE" -eq 0 ]; then
  run_udp_probe
  probe_rc=$?
  if [ "$probe_rc" -eq 2 ]; then
    overall_rc=2
  elif [ "$probe_rc" -ne 0 ] && [ "$overall_rc" -eq 0 ]; then
    overall_rc=1
  fi
  printf '\n'
fi

if [ "$SKIP_TAILSCALE" -eq 0 ]; then
  collect_tailscale_local
  rc=$?
  if [ "$rc" -eq 2 ]; then
    tailscale_rc=2
  elif [ "$rc" -ne 0 ]; then
    tailscale_rc=1
  fi
  for host in "${PATH_SSH_HOSTS[@]}"; do
    printf '\n'
    collect_tailscale_ssh "$host"
    rc=$?
    if [ "$rc" -eq 2 ]; then
      tailscale_rc=2
    elif [ "$rc" -ne 0 ] && [ "$tailscale_rc" -eq 0 ]; then
      tailscale_rc=1
    fi
  done
  if [ "$tailscale_rc" -eq 2 ]; then
    overall_rc=2
  elif [ "$tailscale_rc" -ne 0 ] && [ "$overall_rc" -eq 0 ]; then
    overall_rc=1
  fi
  printf '\n'
fi

if [ "$overall_rc" -eq 0 ]; then
  pass "all enabled verification checks passed"
else
  fail "one or more verification checks failed"
fi
exit "$overall_rc"
