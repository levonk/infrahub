#!/usr/bin/env bash
# Show that one store path without a deriver no longer drops its whole target.
# Uses stub nix/vulnix binaries so the test does not read the host NVD cache.
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
scanner="$root/assets/static/nix-sidecar/nix-vulnix-scan.sh"
patch_file="$root/assets/static/nix-sidecar/vulnix-missing-deriver.patch"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

bad_path="/nix/store/badbadbadbadbadbadbadbadbadbadba-nix-3.12.2"
good_path="/nix/store/goodgoodgoodgoodgoodgoodgoodgoo-sibling-1.0"
good_drv="$work/store/good.drv"
mkdir -p "$work/store" "$work/bin" "$work/bad-profile" "$work/state/reports" "$work/state/cache" "$work/state/logs"
: >"$good_drv"

cat >"$work/bad-profile/manifest.json" <<EOF
{"elements":{"nix":{"active":true,"storePaths":["$bad_path"]},"sibling":{"active":true,"storePaths":["$good_path"]}}}
EOF

cat >"$work/bin/nix-store" <<'EOF'
#!/bin/sh
if [ "$1" = "-qd" ]; then
    case "$2" in
        *badbadbadbadbadbadbadbadbadbadba*)
            printf '%s\n' unknown-deriver
            exit 0
            ;;
    esac
    printf '%s\n' "$NIX_VULNIX_TEST_GOOD_DRV"
    exit 0
fi
echo "unexpected nix-store args: $*" >&2
exit 1
EOF

cat >"$work/bin/nix" <<'EOF'
#!/bin/sh
if [ "$1" = "derivation" ] && [ "$2" = "show" ]; then
    case "$3" in
        *badbadbadbadbadbadbadbadbadbadba*)
            echo "error: '$3' does not have a known deriver" >&2
            exit 1
            ;;
    esac
    printf '%s\n' '{}'
    exit 0
fi
if [ "$1" = "--version" ]; then
    echo "nix (test)"
    exit 0
fi
echo "unexpected nix args: $*" >&2
exit 1
EOF

cat >"$work/bin/vulnix" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
    echo "vulnix 1.12.5-test"
    exit 0
fi
args="$*"
if printf '%s' "$args" | grep -q 'bad-profile'; then
    if [ "${NIX_VULNIX_TEST_VULNIX_MODE:-unpatched}" = "patched" ]; then
        echo "WARNING:vulnix.nix:vulnix-coverage-gap path=${NIX_VULNIX_TEST_BAD_PATH} reason=no-known-deriver root=true" >&2
        printf '%s\n' '[{"name":"sibling-1.0","affected_by":["CVE-TEST"]}]'
        exit 1
    fi
    echo "error: '${NIX_VULNIX_TEST_BAD_PATH}' does not have a known deriver" >&2
    exit 2
fi
if printf '%s' "$args" | grep -q 'goodgoodgoodgoodgoodgoodgoodgoo'; then
    printf '%s\n' '[{"name":"sibling-1.0","affected_by":["CVE-TEST"]}]'
    exit 1
fi
printf '%s\n' '[]'
exit 0
EOF
chmod 0755 "$work/bin/nix-store" "$work/bin/nix" "$work/bin/vulnix"

run_scan() {
    mode_name="$1"
    report_dir="$work/state/reports-$mode_name"
    mkdir -p "$report_dir" "$work/state/cache" "$work/state/logs"
    rm -f "$report_dir"/latest-active.* "$report_dir"/scan_*
    NIX_VULNIX_TEST_VULNIX_MODE="$mode_name" \
    NIX_VULNIX_TEST_BAD_PATH="$bad_path" \
    NIX_VULNIX_TEST_GOOD_DRV="$good_drv" \
    NIX_VULNIX_BIN="$work/bin/vulnix" \
    NIX_VULNIX_STATE_DIR="$work/state" \
    NIX_VULNIX_REPORT_DIR="$report_dir" \
    NIX_VULNIX_CACHE_DIR="$work/state/cache" \
    NIX_VULNIX_LOG_DIR="$work/state/logs" \
    NIX_VULNIX_WHITELIST="$work/empty-whitelist.toml" \
    NIX_VULNIX_HOSTNAME="fixture" \
    NIX_VULNIX_EXTRA_PROFILES="$work/bad-profile" \
    PATH="$work/bin:/usr/bin:/bin" \
        "$scanner" active >"$work/$mode_name.stdout"
    meta=$(readlink "$report_dir/latest-active.meta" || true)
    printf '%s\n' "$report_dir/$meta"
}

: >"$work/empty-whitelist.toml"

echo "=== unpatched vulnix: salvage the sibling path ==="
unpatched_meta=$(run_scan unpatched)
echo "metadata: $unpatched_meta"
grep -q '^scan_status=success$' "$unpatched_meta"
grep -q '^scan_targets_failed=0$' "$unpatched_meta"
grep -q 'partial_path_coverage_gaps=1' "$unpatched_meta"
grep -q "$bad_path" "$unpatched_meta"
unpatched_report_dir=$(dirname "$unpatched_meta")
grep -q 'sibling-1.0' "$unpatched_report_dir/$(basename "$(readlink "$unpatched_report_dir/latest-active.json")")"
grep -q "$bad_path" "$unpatched_report_dir/$(basename "$(readlink "$unpatched_report_dir/latest-active.coverage")")"
echo "unpatched salvage kept the sibling finding and recorded the bad path"

echo "=== patched vulnix: warning is coverage metadata, target stays whole ==="
patched_meta=$(run_scan patched)
echo "metadata: $patched_meta"
grep -q '^scan_status=success$' "$patched_meta"
grep -q '^scan_targets_failed=0$' "$patched_meta"
grep -q 'partial_path_coverage_gaps=1' "$patched_meta"
grep -q "$bad_path" "$patched_meta"
patched_report_dir=$(dirname "$patched_meta")
grep -q 'salvaged target' "$patched_report_dir/$(basename "$(readlink "$patched_report_dir/latest-active.log")")" && {
    echo "patched mode should not need per-path salvage" >&2
    exit 1
}
echo "patched scan recorded the coverage gap from vulnix-coverage-gap"

if command -v curl >/dev/null 2>&1 && command -v patch >/dev/null 2>&1; then
    echo "=== patch applies to vulnix 1.12.4 and 1.12.5 ==="
    for version in 1.12.4 1.12.5; do
        src_dir="$work/src-$version"
        mkdir -p "$src_dir/src/vulnix/tests"
        curl -fsSL "https://raw.githubusercontent.com/nix-community/vulnix/${version}/src/vulnix/nix.py" \
            -o "$src_dir/src/vulnix/nix.py"
        curl -fsSL "https://raw.githubusercontent.com/nix-community/vulnix/${version}/src/vulnix/tests/store_test.py" \
            -o "$src_dir/src/vulnix/tests/store_test.py"
        (
            cd "$src_dir"
            patch -p1 --forward --dry-run <"$patch_file" >/dev/null
        )
        echo "patch applies to vulnix $version"
    done
else
    echo "skip upstream patch apply check: curl or patch is missing"
fi

echo "coverage-gap test passed"
