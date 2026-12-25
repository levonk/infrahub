#!/usr/bin/env bash
# Build and push all locally-built images to the local Docker registry.
#
# Uses `docker buildx` for native multi-arch builds (linux/amd64,linux/arm64)
# in a single command — no legacy `docker build --platform` deprecation warning,
# no manual `docker manifest` hack.
#
# Usage:
#   scripts/build-and-push-images.sh                  # build + push all (skips unchanged)
#   scripts/build-and-push-images.sh headroom          # build + push one image
#   scripts/build-and-push-images.sh --list            # list all images
#   scripts/build-and-push-images.sh --force           # force rebuild all (ignore cache)
#   scripts/build-and-push-images.sh --check headroom  # exit 0 if up-to-date, 1 if stale/missing
#   FORCE_REBUILD=1 scripts/build-and-push-images.sh headroom  # force rebuild one
#   PLATFORMS=linux/amd64 scripts/build-and-push-images.sh localnet-p2p-freenet  # override platforms
#   LAN_REGISTRY=100.81.103.34:5000 scripts/build-and-push-images.sh localnet-base-nix-sidecar
#       # also push the same build manifest to the LAN satellite registry (default)
#   MIRROR_REGISTRIES=off scripts/build-and-push-images.sh headroom  # disable mirror pushes
#   MIRROR_REQUIRED=1 scripts/build-and-push-images.sh headroom      # fail if a mirror is unreachable
#   scripts/build-and-push-images.sh --force --pull --no-cache --with-deps localnet-proxy-tor
#       # security refresh: pull fresh bases, disable buildx cache, build base images first
#
# Flags:
#   --force       Ignore the context-hash cache and rebuild requested images
#   --pull        Pass --pull to docker buildx so mutable base tags are refreshed
#   --no-cache    Pass --no-cache to docker buildx so package-install layers rerun
#   --with-deps   Build localnet-base-* dependencies before dependent images
#
# Mirror registries:
#   LAN_REGISTRY defaults to the levonk LAN satellite registry. MIRROR_REGISTRIES
#   may contain additional space- or comma-separated host:port endpoints. When a
#   mirror is reachable, the buildx invocation tags the same build for canonical
#   and mirror registries in one push operation, so both receive one identical
#   multi-arch manifest. Unreachable mirrors are skipped with a warning unless
#   MIRROR_REQUIRED=1. Set LAN_REGISTRY or MIRROR_REGISTRIES empty/off to disable.
#
# Per AGENTS.md Invariant #2: build on Mac → push to registry → pull on target.
# NEVER build on the target host.
#
# Host architecture map: levonk/active/02-config/ansible/infrastructure/hosts.yml
#   cno (oci-cloud-server, kckinai)  → arm64
#   nl  (dtop202311)                 → amd64
#   isolation-vm                     → amd64
# Default PLATFORMS builds BOTH so a single image serves every host.
set -euo pipefail

REGISTRY="${REGISTRY:-100.90.22.85:5000}"
LAN_REGISTRY="${LAN_REGISTRY-100.81.103.34:5000}"
MIRROR_REGISTRIES="${MIRROR_REGISTRIES-$LAN_REGISTRY}"
MIRROR_REQUIRED="${MIRROR_REQUIRED:-0}"
case "${MIRROR_REGISTRIES}" in
  off|OFF|none|NONE) MIRROR_REGISTRIES="" ;;
esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SERVICES="$ROOT/shared/active/03-container/services"
# Default: build both architectures so one :latest tag serves all hosts.
# Override per-invocation with PLATFORMS env var (e.g. for single-arch images).
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"

# Local ctxhash cache — records the context hash of the last successful push
# per image, so deploy recipes can detect staleness without inspecting the
# remote manifest (which is unreliable for multi-arch builds).
CACHE_DIR="$ROOT/.cache/scripts/build-and-push"
CTXHASH_CACHE="$CACHE_DIR/ctxhashes.json"

# Image name | Dockerfile (relative to context dir) | Context dir (relative to SERVICES) | Platforms (optional override)
# The 4th field is optional; empty means use $PLATFORMS.
IMAGES=(
  "localnet-agentmemory|docker/Dockerfile.agentmemory|agentmemory|"
  "localnet-dns-adguard|Dockerfile.adguard|dns/adguard|"
  "localnet-dns-blocklist-compiler|Dockerfile.blocklist-compiler|dns/dns-blocklists|"
  "localnet-dns-coredns|docker/Dockerfile.coredns|dns/coredns|"
  "localnet-dns-dnscrypt|docker/Dockerfile.dnscrypt-proxy|dns/dnscrypt|"
  "localnet-dns-dnscrypt-plaintext|docker/Dockerfile.dnscrypt-proxy|dns/dnscrypt|"
  "localnet-dns-dnsdist|docker/Dockerfile.dnsdist|dns/dnsdist|"
  "localnet-dns-unbound|docker/Dockerfile.unbound|dns/unbound|"
  "localnet-proxy-tor|docker/Dockerfile.tor|proxy/tor|"
  "localnet-proxy-gost|docker/Dockerfile.gost|proxy/gost|"
  "localnet-proxy-9router|Dockerfile|proxy/9router|"
  "localnet-proxy-proxyfarm|docker/Dockerfile.proxyfarm|proxy/proxyfarm|linux/amd64"
  "localnet-base-alpine|Dockerfile.base-alpine|base/base-alpine|"
  "localnet-base-debian|Dockerfile.base-debian|base/base-debian|"
  "localnet-volume-init|Dockerfile.volume-init|base/volume-init|"
  "isolation-vm-base-kali|Dockerfile.base-kali|base/base-kali|"
  "isolation-vm-base-kalinix|Dockerfile.base-kalinix|base/base-kalinix|"
  "isolation-vm-hermes-agent|Dockerfile.hermes-agent|base/hermes-agent|"
  "isolation-vm-nix-sidecar|Dockerfile.nix-sidecar|base/nix-sidecar|linux/amd64"
  "localnet-base-nix-sidecar|Dockerfile.nix-sidecar|base/nix-sidecar|linux/amd64"
  "localnet-ai-omniroute|docker/Dockerfile.omniroute|ai-services/omniroute|"
  "headroom|Dockerfile.headroom|ai-codeassist/headroom|"
  "localnet-ai-paperclip|Dockerfile|ai-codeassist/paperclip|"
  "localnet-ai-buzz-agent|docker/Dockerfile.buzz-agent|ai-codeassist/buzz-agent|"
  # treg — Tool Registry (OpenRouter for agent tools). Python package, no upstream image.
  "localnet-ai-treg|docker/Dockerfile.treg|ai-services/treg|"
  # gbrain — Markdown-native memory engine with remote MCP and PostgreSQL. Bun binary, no upstream image.
  "localnet-ai-gbrain|docker/Dockerfile.gbrain|ai-services/gbrain|"
  # Freenet peer node — linux/amd64 ONLY (target: Windows Docker Desktop, nl).
  "localnet-p2p-freenet|docker/Dockerfile.freenet|p2p/freenet|linux/amd64"
  # no-mistakes shared git gate — linux/amd64 ONLY (target: Windows Docker Desktop, nl).
  "localnet-devops-no-mistakes|docker/Dockerfile.no-mistakes|devops/no-mistakes|linux/amd64"
  # Local Watch Party — synchronized movie watching with friends (node:26-alpine + ffmpeg)
  "localnet-media-watch-party|docker/Dockerfile.watch-party|media/watch-party|"
  # WAN bonding endpoint — shadowsocks-libev + glorytun + mptcpize.
  # linux/arm64 ONLY (target: bonding-vm, arm64 guest on oci-cloud-server).
  "localnet-net-wanbonding|docker/Dockerfile.wanbonding|net/wanbonding|linux/arm64"
)

# NOTE: envoy, privoxy, squid use upstream Docker Hub images directly (no custom Dockerfile).
# See roles/forward-proxy/tasks/{envoy,privoxy,squid}.yml for the upstream image references.

# --- ctxhash cache helpers (JSON via jq) ---
ensure_cache() {
  mkdir -p "$CACHE_DIR"
  [ -f "$CTXHASH_CACHE" ] || echo '{}' > "$CTXHASH_CACHE"
}

cache_get() {  # <image-name> → hash or empty
  ensure_cache
  jq -r --arg name "$1" '.[$name] // empty' "$CTXHASH_CACHE" 2>/dev/null || true
}

cache_set() {  # <image-name> <hash>
  ensure_cache
  local tmp
  tmp="$(mktemp)"
  jq --arg name "$1" --arg hash "$2" '.[$name] = $hash' "$CTXHASH_CACHE" > "$tmp" && mv "$tmp" "$CTXHASH_CACHE"
}

compute_ctxhash() {  # <context-path> → hash
  # Sort the file list + hashes for deterministic output across runs.
  local find_bin=find
  if [ -x /usr/bin/find ]; then
    find_bin=/usr/bin/find
  elif [ -x /bin/find ]; then
    find_bin=/bin/find
  fi
  "$find_bin" "$1" -type f -exec sha256sum {} + 2>/dev/null | sort | sha256sum | cut -c1-12
}

MANIFEST_ACCEPT="application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.docker.distribution.manifest.v2+json"

registry_reachable() {  # <registry-host:port>
  curl -sf --max-time 3 -o /dev/null "http://$1/v2/" 2>/dev/null
}

manifest_digest() {  # <registry-host:port> <image-name> → digest or empty
  curl -fsSI --max-time 5 \
    -H "Accept: $MANIFEST_ACCEPT" \
    "http://$1/v2/$2/manifests/latest" 2>/dev/null \
    | awk 'tolower($1) == "docker-content-digest:" {gsub(/\r/, "", $2); print $2; exit}'
}

list_images() {
  for entry in "${IMAGES[@]}"; do
    IFS='|' read -r name dockerfile context platforms <<< "$entry"
    local plat="${platforms:-$PLATFORMS}"
    printf "  %-40s %-45s [platforms=%s]\n" "$name" "($dockerfile)" "$plat"
  done
}

# Returns 0 if up-to-date (cached hash matches AND manifest exists), 1 if stale/missing.
is_stale() {  # <name> <ctx-path>
  local name="$1" ctx_path="$2"
  if [ "${FORCE_REBUILD:-0}" = "1" ]; then
    return 0  # forced → treat as stale
  fi
  # Must exist in registry. Use curl (not `docker manifest inspect`) because
  # the local registry is HTTP-only and the Docker CLI forces HTTPS for manifest
  # inspection, returning false "no such manifest" errors.
  if ! curl -sf -o /dev/null \
       -H "Accept: application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.docker.distribution.manifest.v2+json" \
       "http://$REGISTRY/v2/$name/manifests/latest" 2>/dev/null; then
    return 0  # missing → stale
  fi
  # Context hash must match last successful build.
  local current_hash cached_hash
  current_hash="$(compute_ctxhash "$ctx_path")"
  cached_hash="$(cache_get "$name")"
  if [ "$current_hash" != "$cached_hash" ]; then
    return 0  # context changed → stale
  fi

  # A reachable mirror must contain the same manifest digest before the image
  # counts as fresh. Unreachable mirrors do not force a rebuild unless the
  # operator explicitly requires mirror synchronization.
  local canonical_digest mirror mirror_digest
  canonical_digest="$(manifest_digest "$REGISTRY" "$name")"
  for mirror in ${MIRROR_REGISTRIES//,/ }; do
    [ -n "$mirror" ] || continue
    [ "$mirror" != "$REGISTRY" ] || continue
    if ! registry_reachable "$mirror"; then
      if [ "$MIRROR_REQUIRED" = "1" ]; then
        return 0  # required mirror unavailable → stale
      fi
      continue
    fi
    mirror_digest="$(manifest_digest "$mirror" "$name")"
    if [ -z "$mirror_digest" ] || [ "$mirror_digest" != "$canonical_digest" ]; then
      return 0  # mirror missing or diverged → stale
    fi
  done
  return 1  # up-to-date
}

build_and_push() {  # <name> <dockerfile> <context> <platforms-override>
  local name="$1" dockerfile="$2" context="$3" platforms_override="$4"
  local platforms="${platforms_override:-$PLATFORMS}"
  local full_tag="$REGISTRY/$name:latest"
  local ctx_path="$SERVICES/$context"
  local df_path="$SERVICES/$context/$dockerfile"

  if [ ! -f "$df_path" ]; then
    echo "SKIP: $name — Dockerfile not found at $df_path" >&2
    return 0
  fi
  if [ ! -d "$ctx_path" ]; then
    echo "SKIP: $name — context dir not found at $ctx_path" >&2
    return 0
  fi

  local ctx_hash
  ctx_hash="$(compute_ctxhash "$ctx_path")"
  local label="ctxhash=$ctx_hash"

  # Resolve mirror registries before the freshness decision. A cached canonical
  # build is still rebuilt/pushed when a reachable mirror is missing the same
  # manifest digest; including every tag in one buildx invocation keeps the
  # canonical and mirror manifests identical.
  local reachable_mirrors=()
  local unreachable_mirrors=()
  local mirror
  for mirror in ${MIRROR_REGISTRIES//,/ }; do
    [ -n "$mirror" ] || continue
    [ "$mirror" != "$REGISTRY" ] || continue
    if registry_reachable "$mirror"; then
      reachable_mirrors+=("$mirror")
    else
      unreachable_mirrors+=("$mirror")
    fi
  done

  if [ "${#unreachable_mirrors[@]}" -gt 0 ]; then
    if [ "$MIRROR_REQUIRED" = "1" ]; then
      echo "ERROR: $name — mirror registry unreachable: ${unreachable_mirrors[*]}" >&2
      return 1
    fi
    echo "WARN: $name — mirror registry unreachable, pushing canonical only: ${unreachable_mirrors[*]}" >&2
  fi

  local canonical_digest=""
  canonical_digest="$(manifest_digest "$REGISTRY" "$name")"
  local mirror_sync_needed=0
  local mirror_digest=""
  for mirror in "${reachable_mirrors[@]+"${reachable_mirrors[@]}"}"; do
    mirror_digest="$(manifest_digest "$mirror" "$name")"
    if [ -z "$mirror_digest" ] || [ "$mirror_digest" != "$canonical_digest" ]; then
      mirror_sync_needed=1
      break
    fi
  done

  # Staleness check (skipped under FORCE_REBUILD).
  if [ "${FORCE_REBUILD:-0}" != "1" ]; then
    local cached_hash
    cached_hash="$(cache_get "$name")"
    if [ -n "$canonical_digest" ] && [ "$ctx_hash" = "$cached_hash" ] && [ "$mirror_sync_needed" = "0" ]; then
      echo "CACHED: $name — manifests synchronized and context hash unchanged ($ctx_hash), skipping"
      return 0
    fi
  fi

  local mirror_note=""
  if [ "${#reachable_mirrors[@]}" -gt 0 ]; then
    mirror_note=", mirrors=${reachable_mirrors[*]}"
  fi
  echo "BUILD: $name  ($df_path)  [platforms=$platforms, ctxhash=$ctx_hash$mirror_note]"
  # Auto-inject --build-context overrides for any localnet-base-* base images
  # referenced in the Dockerfile, so buildx's container driver resolves them
  # from the local registry instead of Docker Hub. No Dockerfile edits needed.
  local build_context_args=()
  local base_images
  base_images=$(grep -iE '^FROM[[:space:]]+localnet-base-[a-z]+' "$df_path" 2>/dev/null \
    | sed -E 's/^FROM[[:space:]]+([^[:space:]]+).*/\1/i' \
    | sort -u || true)
  if [ -n "$base_images" ]; then
    while IFS= read -r base; do
      build_context_args+=(--build-context "${base}=docker-image://${REGISTRY}/${base}")
    done <<< "$base_images"
  fi
  # buildx builds all platforms and pushes the multi-arch manifest in one command.
  # --push replaces the separate `docker push` step; no local image is loaded.
  # Security refreshes can opt into --pull/--no-cache so mutable distro package
  # contents are actually refreshed instead of reusing an old package-install layer.
  local buildx_cache_args=()
  if [ "${NO_CACHE:-0}" = "1" ]; then
    buildx_cache_args+=(--no-cache)
  fi
  if [ "${PULL_IMAGES:-0}" = "1" ]; then
    buildx_cache_args+=(--pull)
  fi

  local tag_args=(-t "$full_tag")
  for mirror in "${reachable_mirrors[@]+"${reachable_mirrors[@]}"}"; do
    tag_args+=(-t "$mirror/$name:latest")
  done

  if ! docker buildx build \
    --platform "$platforms" \
    --label "$label" \
    "${tag_args[@]}" \
    --push \
    "${build_context_args[@]+"${build_context_args[@]}"}" \
    "${buildx_cache_args[@]+"${buildx_cache_args[@]}"}" \
    -f "$df_path" \
    "$ctx_path"; then
    echo "ERROR: $name — docker buildx build/push failed" >&2
    return 1
  fi
  # Record the context hash of this successful push.
  cache_set "$name" "$ctx_hash"
  echo "DONE:  $name  (pushed $platforms → $full_tag$mirror_note)"
  echo
}

image_entry() {  # <image-name> → IMAGES entry
  local target="$1"
  local entry name dockerfile context platforms_override
  for entry in "${IMAGES[@]}"; do
    IFS='|' read -r name dockerfile context platforms_override <<< "$entry"
    if [ "$name" = "$target" ]; then
      printf '%s\n' "$entry"
      return 0
    fi
  done
  return 1
}

built_list_contains() {  # <image-name>
  case " ${BUILT_IMAGES:-} " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

build_with_deps() {  # <image-name> — build localnet-base-* dependencies first
  local target="$1"
  if built_list_contains "$target"; then
    return 0
  fi

  case " ${BUILDING_IMAGES:-} " in
    *" $target "*)
      echo "ERROR: Circular local image dependency involving '$target'" >&2
      return 1
      ;;
  esac
  BUILDING_IMAGES="${BUILDING_IMAGES:-} $target"

  local rc=0
  local entry
  if ! entry="$(image_entry "$target")"; then
    echo "ERROR: Unknown image '$target'. Use --list to see available images." >&2
    rc=1
  else
    local name dockerfile context platforms_override
    IFS='|' read -r name dockerfile context platforms_override <<< "$entry"
    local df_path="$SERVICES/$context/$dockerfile"
    local base_images=""
    if [ -f "$df_path" ]; then
      base_images=$(grep -iE '^FROM[[:space:]]+localnet-base-[a-z]+' "$df_path" 2>/dev/null \
        | sed -E 's/^FROM[[:space:]]+([^[:space:]]+).*/\1/i' \
        | sort -u || true)
    fi

    if [ -n "$base_images" ]; then
      local base base_name
      while IFS= read -r base; do
        base_name="${base%%:*}"
        if image_entry "$base_name" >/dev/null 2>&1; then
          if ! build_with_deps "$base_name"; then
            rc=1
            break
          fi
        fi
      done <<< "$base_images"
    fi

    if [ "$rc" -eq 0 ]; then
      if build_and_push "$name" "$dockerfile" "$context" "$platforms_override"; then
        BUILT_IMAGES="${BUILT_IMAGES:-} $target"
      else
        rc=1
      fi
    fi
  fi

  BUILDING_IMAGES="${BUILDING_IMAGES/ $target/}"
  return "$rc"
}

# --check mode: exit 0 if up-to-date, 1 if stale/missing. No build.
check_mode() {  # <image-name>
  local target="$1"
  local found=0
  for entry in "${IMAGES[@]}"; do
    IFS='|' read -r name dockerfile context platforms_override <<< "$entry"
    if [ "$name" = "$target" ]; then
      found=1
      local ctx_path="$SERVICES/$context"
      if [ ! -d "$ctx_path" ]; then
        echo "STALE: $target — context dir not found" >&2
        return 1
      fi
      if is_stale "$name" "$ctx_path"; then
        echo "STALE: $target — needs build"
        return 1
      else
        echo "FRESH: $target — up-to-date"
        return 0
      fi
    fi
  done
  if [ "$found" = "0" ]; then
    echo "ERROR: Unknown image '$target'. Use --list to see available images." >&2
    return 1
  fi
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --force)
        export FORCE_REBUILD=1
        shift
        ;;
      --pull)
        export PULL_IMAGES=1
        shift
        ;;
      --no-cache)
        export NO_CACHE=1
        shift
        ;;
      --with-deps)
        export WITH_DEPS=1
        shift
        ;;
      *)
        break
        ;;
    esac
  done

  if [ "${1:-}" = "--list" ]; then
    list_images
    return 0
  fi

  if [ "${1:-}" = "--check" ]; then
    shift
    [ $# -gt 0 ] || { echo "ERROR: --check requires an image name" >&2; return 2; }
    check_mode "$1"
    return $?
  fi

  if [ $# -gt 0 ] && [ "${1:-}" != "--all" ]; then
    # Build specific image(s)
    for target in "$@"; do
      if [ "${WITH_DEPS:-0}" = "1" ]; then
        build_with_deps "$target" || return 1
      else
        local entry
        if ! entry="$(image_entry "$target")"; then
          echo "ERROR: Unknown image '$target'. Use --list to see available images." >&2
          return 1
        fi
        local name dockerfile context platforms_override
        IFS='|' read -r name dockerfile context platforms_override <<< "$entry"
        build_and_push "$name" "$dockerfile" "$context" "$platforms_override" || return 1
      fi
    done
    return 0
  fi

  # Build all
  echo "Building and pushing ${#IMAGES[@]} images to $REGISTRY (platforms=$PLATFORMS)"
  echo
  local failed=0
  for entry in "${IMAGES[@]}"; do
    IFS='|' read -r name dockerfile context platforms_override <<< "$entry"
    if [ "${WITH_DEPS:-0}" = "1" ]; then
      if ! build_with_deps "$name"; then
        failed=$((failed + 1))
      fi
    elif ! build_and_push "$name" "$dockerfile" "$context" "$platforms_override"; then
      failed=$((failed + 1))
    fi
  done
  echo "Complete. Failed: $failed / ${#IMAGES[@]}"
  [ "$failed" -eq 0 ]
}

main "$@"
