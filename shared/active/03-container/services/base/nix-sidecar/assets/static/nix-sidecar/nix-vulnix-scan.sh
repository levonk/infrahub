#!/usr/bin/env bash
# Run one vulnix scan and write durable JSON/log/metadata artifacts.
# Modes:
#   active — active system closure + active Nix profiles
#   deep   — all live garbage-collection roots (includes dormant generations)
#
# Exit status is intentionally decoupled from vulnix's finding status:
#   0 — scan completed and produced parseable JSON (even when CVEs were found)
#   1 — scanner/runtime failure or invalid output

set -u
# macOS launchd resolves /usr/bin/env bash to bash 3.2. With set -u, that bash
# treats an empty array expansion as an unbound variable and aborts the scan.
# The ${name[@]+"${name[@]}"} form is a no-op when the array is empty and
# otherwise expands exactly like a quoted array.

mode="${1:-active}"
case "$mode" in
    active|deep) ;;
    *)
        echo "usage: $0 [active|deep]" >&2
        exit 2
        ;;
esac

state_dir="${NIX_VULNIX_STATE_DIR:-/var/lib/nix-vulnix}"
report_dir="${NIX_VULNIX_REPORT_DIR:-$state_dir/reports}"
cache_dir="${NIX_VULNIX_CACHE_DIR:-$state_dir/cache}"
log_dir="${NIX_VULNIX_LOG_DIR:-$state_dir/logs}"
whitelist_file="${NIX_VULNIX_WHITELIST:-$state_dir/whitelist.toml}"
retention_days="${NIX_VULNIX_RETENTION_DAYS:-30}"
metrics_dir="${NIX_VULNIX_TEXTFILE_DIR:-}"
pushgateway_url="${NIX_VULNIX_PUSHGATEWAY_URL:-}"
pushgateway_job="${NIX_VULNIX_PUSHGATEWAY_JOB:-nix-vulnix-scan}"
pushgateway_timeout="${NIX_VULNIX_PUSHGATEWAY_TIMEOUT:-10}"
use_closure="${NIX_VULNIX_CLOSURE:-1}"

case "$retention_days" in
    ''|*[!0-9]*) retention_days=30 ;;
esac
case "$pushgateway_timeout" in
    ''|*[!0-9]*) pushgateway_timeout=10 ;;
esac

# vulnix shells out to nix-store/nix. Scheduled launchd/systemd/cron contexts
# have sparse PATHs, so seed the standard multi-user Nix locations first.
export PATH="/nix/var/nix/profiles/default/bin:/nix/var/nix/profiles/per-user/root/profile/bin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"
if [ -n "${NIX_CONFIG:-}" ]; then
    export NIX_CONFIG="${NIX_CONFIG}
experimental-features = nix-command flakes"
else
    export NIX_CONFIG="experimental-features = nix-command flakes"
fi

scan_hostname="${NIX_VULNIX_HOSTNAME:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}"
scan_started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
start_epoch=$(date +%s)
stamp=$(date -u +%Y%m%dT%H%M%SZ)
artifact_base="scan_${stamp}_${mode}"
tmp_report="$report_dir/.${artifact_base}.json.tmp"
tmp_log="$report_dir/.${artifact_base}.log.tmp"
tmp_meta="$report_dir/.${artifact_base}.meta.tmp"
scan_error=""
scan_status=failed
scan_exit_code=127
scan_degraded=0
affected_count=0
affected_delta=0
scan_target_count=0
scan_targets_succeeded=0
scan_targets_failed=0
failed_target_specs=()
unscanned_store_paths=()
duration_seconds=0

push_scan_metrics() {
    # Pushgateway is the batch-job collection point in the existing Prometheus
    # stack. Metric delivery is deliberately best-effort: a monitoring outage
    # must not make the vulnerability scan itself fail. If pushes stop, the
    # timestamp metric goes stale and the dead-man alert fires.
    [ -n "$pushgateway_url" ] || return 0

    push_payload=$(cat <<METRICS
# HELP nix_vulnix_scan_expected Expected vulnix scan series for dead-man detection.
# TYPE nix_vulnix_scan_expected gauge
nix_vulnix_scan_expected 1
# HELP nix_vulnix_scan_success Whether the most recent vulnix scan completed and emitted valid JSON.
# TYPE nix_vulnix_scan_success gauge
nix_vulnix_scan_success $1
# HELP nix_vulnix_scan_degraded Whether the most recent scan had partial target failures or another non-fatal scan error.
# TYPE nix_vulnix_scan_degraded gauge
nix_vulnix_scan_degraded $2
# HELP nix_vulnix_scan_last_run_timestamp_seconds Unix timestamp of the most recent vulnix scan completion.
# TYPE nix_vulnix_scan_last_run_timestamp_seconds gauge
nix_vulnix_scan_last_run_timestamp_seconds $3
# HELP nix_vulnix_scan_duration_seconds Duration of the most recent vulnix scan.
# TYPE nix_vulnix_scan_duration_seconds gauge
nix_vulnix_scan_duration_seconds $4
# HELP nix_vulnix_scan_affected_derivations Number of affected derivations in the most recent vulnix report.
# TYPE nix_vulnix_scan_affected_derivations gauge
nix_vulnix_scan_affected_derivations $5
# HELP nix_vulnix_scan_affected_derivations_delta Signed change in affected derivations since the previous scan in this mode.
# TYPE nix_vulnix_scan_affected_derivations_delta gauge
nix_vulnix_scan_affected_derivations_delta $8
# HELP nix_vulnix_scan_targets Number of scan targets discovered for the most recent scan.
# TYPE nix_vulnix_scan_targets gauge
nix_vulnix_scan_targets $6
# HELP nix_vulnix_scan_target_failures Number of scan targets that failed after per-target fallback.
# TYPE nix_vulnix_scan_target_failures gauge
nix_vulnix_scan_target_failures $7
# HELP nix_vulnix_scan_unscanned_paths Closure paths skipped because derivation metadata could not be resolved.
# TYPE nix_vulnix_scan_unscanned_paths gauge
nix_vulnix_scan_unscanned_paths ${9:-0}
METRICS
)
    # The text exposition format requires a trailing line feed. Command
    # substitution strips it, so append it explicitly for both curl and wget.
    push_payload="$push_payload
"
    push_target="${pushgateway_url%/}/metrics/job/${pushgateway_job}/instance/${scan_hostname}/mode/${mode}"

    if command -v curl >/dev/null 2>&1; then
        if ! printf '%s' "$push_payload" | curl -fsS -m "$pushgateway_timeout" \
            -H 'Content-Type: text/plain; version=0.0.4; charset=utf-8' \
            --data-binary @- "$push_target" >/dev/null 2>&1; then
            echo "nix-vulnix: warning: pushgateway metric push failed for $mode scan" >&2
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -q -T "$pushgateway_timeout" -O /dev/null --post-data "$push_payload" "$push_target" 2>/dev/null; then
            echo "nix-vulnix: warning: pushgateway metric push failed for $mode scan" >&2
        fi
    elif [ -x /bin/busybox ]; then
        if ! /bin/busybox wget -q -T "$pushgateway_timeout" -O /dev/null --post-data "$push_payload" "$push_target" 2>/dev/null; then
            echo "nix-vulnix: warning: pushgateway metric push failed for $mode scan" >&2
        fi
    else
        echo "nix-vulnix: warning: neither curl nor wget is available for pushgateway metric push" >&2
    fi
}

if ! mkdir -p "$report_dir" "$cache_dir" "$log_dir" 2>/dev/null; then
    scan_error="cannot create state directories under $state_dir"
    scan_finished_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    end_epoch=$(date +%s)
    duration_seconds=$((end_epoch - start_epoch))
    push_scan_metrics 0 "$scan_degraded" "$end_epoch" "$duration_seconds" "$affected_count" "$scan_target_count" "$scan_targets_failed" "$affected_delta"
    echo "nix-vulnix: $scan_error" >&2
    exit 1
fi

vulnix_bin="${NIX_VULNIX_BIN:-}"
if [ -z "$vulnix_bin" ]; then
    if [ -x /nix/var/nix/profiles/vulnix/bin/vulnix ]; then
        vulnix_bin=/nix/var/nix/profiles/vulnix/bin/vulnix
    elif [ -x /nix-sidecar/vulnix/bin/vulnix ]; then
        vulnix_bin=/nix-sidecar/vulnix/bin/vulnix
    elif command -v vulnix >/dev/null 2>&1; then
        vulnix_bin=$(command -v vulnix)
    else
        # The sidecar image bakes vulnix into its bootstrap /nix archive. When
        # the stable symlink is unavailable (or a runtime store was restored
        # without it), fall back to the package output inside the store.
        for candidate in /nix/store/*-vulnix-*/bin/vulnix; do
            if [ -x "$candidate" ]; then
                vulnix_bin="$candidate"
                break
            fi
        done
    fi
fi

scan_args=()
closure_args=()
profile_count=0
system_target_count=0
target_specs=()
profile_resolved_paths=()
deep_root_paths=()

resolve_symlink_path() {
    resolved_path="$1"
    while [ -L "$resolved_path" ]; do
        link_target=$(readlink "$resolved_path" 2>/dev/null) || break
        case "$link_target" in
            /*) resolved_path="$link_target" ;;
            *) resolved_path="$(dirname "$resolved_path")/$link_target" ;;
        esac
    done
    printf '%s\n' "$resolved_path"
}

add_profile() {
    profile_path="$1"
    if [ -e "$profile_path" ] || [ -L "$profile_path" ]; then
        # ~/.nix-profile normally points at the modern per-user state profile,
        # and both paths otherwise match the glob patterns below. Resolve the
        # chain so aliases are scanned once rather than double-counted.
        resolved_profile_path=$(resolve_symlink_path "$profile_path")
        if [ ! -e "$resolved_profile_path" ]; then
            return 0
        fi
        for existing_profile_path in ${profile_resolved_paths[@]+"${profile_resolved_paths[@]}"}; do
            if [ "$existing_profile_path" = "$resolved_profile_path" ]; then
                return 0
            fi
        done
        profile_resolved_paths+=("$resolved_profile_path")
        scan_args+=(--profile "$profile_path")
        target_specs+=("profile:$profile_path")
        profile_count=$((profile_count + 1))
    fi
}

add_deep_root() {
    deep_root_path="$1"
    case "$deep_root_path" in
        /nix/store/*) ;;
        *) return 0 ;;
    esac
    for existing_deep_root in ${deep_root_paths[@]+"${deep_root_paths[@]}"}; do
        if [ "$existing_deep_root" = "$deep_root_path" ]; then
            return 0
        fi
    done
    deep_root_paths+=("$deep_root_path")
    scan_args+=("$deep_root_path")
    target_specs+=("gcroot:$deep_root_path")
}

if [ "$mode" = "deep" ]; then
    # vulnix --gc-roots expands to every live store path. Scanning the actual
    # root outputs with --closure covers the same dormant generations without
    # repeatedly walking thousands of shared closure members. This also makes
    # targeted fallback practical when a copied/binary-cache path has no
    # resolvable deriver metadata.
    if command -v nix-store >/dev/null 2>&1; then
        while IFS= read -r gc_root_line; do
            case "$gc_root_line" in
                *" -> "*)
                    add_deep_root "${gc_root_line##* -> }"
                    ;;
            esac
        done < <(nix-store --gc --print-roots 2>/dev/null)
    fi
    if [ "${#target_specs[@]}" -eq 0 ]; then
        scan_args+=(--gc-roots)
    fi
else
    # --system resolves through /nix/var/nix/gcroots/current-system. It is
    # present on NixOS/nix-darwin but intentionally absent in the container
    # sidecar, where active profiles are the meaningful scan targets.
    if [ -e /nix/var/nix/gcroots/current-system ] || [ -e /run/current-system ]; then
        scan_args+=(--system)
        target_specs+=("system")
        system_target_count=1
    fi

    add_profile /nix/var/nix/profiles/default
    add_profile /nix/var/nix/profiles/vulnix
    for profile_path in /nix/var/nix/profiles/per-user/*/profile; do
        add_profile "$profile_path"
    done

    # Modern nix profiles commonly live in per-user state directories;
    # older/installer-managed profiles are often linked from ~/.nix-profile.
    # Scan both forms. Duplicate symlink targets are harmless because vulnix
    # accumulates derivations in a set.
    for profile_path in \
        /Users/*/.local/state/nix/profiles/profile \
        /Users/*/.nix-profile \
        /home/*/.local/state/nix/profiles/profile \
        /home/*/.nix-profile \
        /root/.nix-profile \
        /var/root/.nix-profile; do
        add_profile "$profile_path"
    done

    # Colon-separated extra profiles. Used by the coverage-gap test and by an
    # operator who needs to scan a profile outside the standard locations.
    if [ -n "${NIX_VULNIX_EXTRA_PROFILES:-}" ]; then
        extra_profiles_ifs=$IFS
        IFS=':'
        for extra_profile_path in $NIX_VULNIX_EXTRA_PROFILES; do
            IFS=$extra_profiles_ifs
            [ -n "$extra_profile_path" ] || continue
            add_profile "$extra_profile_path"
        done
        IFS=$extra_profiles_ifs
    fi
fi

if [ "$use_closure" = "1" ]; then
    # Runtime closure scanning avoids noisy build-time-only dependencies.
    scan_args+=(--closure)
    closure_args+=(--closure)
fi

# vulnix ignores a nonexistent whitelist path. Operators can drop TOML rules
# at this stable location without changing the scanner script.
scan_args+=(--whitelist "$whitelist_file")


valid_scan_json() {
    candidate_file="$1"
    candidate_rc="$2"
    first_char=$(head -c 1 "$candidate_file" 2>/dev/null || echo "")
    [ "$first_char" = "[" ] && { [ "$candidate_rc" -eq 0 ] || [ "$candidate_rc" -eq 1 ] || [ "$candidate_rc" -eq 2 ]; }
}

strip_json_array_items() {
    # vulnix emits a JSON array. Remove only the outer brackets; the remaining
    # text is a valid comma-free sequence of zero or more array items.
    sed '1s/^[[:space:]]*\[//; $s/\][[:space:]]*$//' "$1" >"$2"
}

append_target_args() {
    append_spec="$1"
    case "$append_spec" in
        system)
            target_args+=(--system)
            ;;
        profile:*)
            target_args+=(--profile "${append_spec#profile:}")
            ;;
        gcroot:*)
            target_args+=("${append_spec#gcroot:}")
            ;;
        gcroots)
            target_args+=(--gc-roots)
            ;;
        *)
            return 3
            ;;
    esac
}

add_failed_scan_target() {
    failed_target_candidate="$1"
    for existing_failed_target in ${failed_target_specs[@]+"${failed_target_specs[@]}"}; do
        if [ "$existing_failed_target" = "$failed_target_candidate" ]; then
            return 0
        fi
    done
    failed_target_specs+=("$failed_target_candidate")
}

record_unscanned_path() {
    unscanned_candidate="$1"
    case "$unscanned_candidate" in
        /nix/store/*) ;;
        *) return 0 ;;
    esac
    for existing_unscanned_path in ${unscanned_store_paths[@]+"${unscanned_store_paths[@]}"}; do
        if [ "$existing_unscanned_path" = "$unscanned_candidate" ]; then
            return 0
        fi
    done
    unscanned_store_paths+=("$unscanned_candidate")
}

deriver_error_log() {
    grep -E -q 'does not have a known deriver|Cannot determine deriver|DeriverLookupError|vulnix-coverage-gap' "$1" 2>/dev/null
}

path_has_loadable_deriver() {
    # Mirror vulnix: QueryPathInfo first, then nix derivation show. A deriver
    # path that is recorded but not present on disk can still be resolved by
    # derivation show, so a missing .drv file alone is not a coverage gap.
    deriver_store_path="$1"
    query_deriver=$(nix-store -qd "$deriver_store_path" 2>/dev/null || true)
    if [ -n "$query_deriver" ] && [ "$query_deriver" != "unknown-deriver" ] && [ -e "$query_deriver" ]; then
        return 0
    fi
    if command -v nix >/dev/null 2>&1 && nix derivation show "$deriver_store_path" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

list_profile_store_paths() {
    profile_source="$1"
    resolved_profile_source=$(resolve_symlink_path "$profile_source")
    profile_manifest="$resolved_profile_source/manifest.json"
    if [ -f "$profile_manifest" ]; then
        if command -v python3 >/dev/null 2>&1; then
            python3 - "$profile_manifest" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
elements = data.get("elements", [])
items = elements.values() if isinstance(elements, dict) else elements
for element in items:
    if isinstance(element, dict) and not element.get("active", True):
        continue
    for store_path in element.get("storePaths", []):
        print(store_path)
PY
            return 0
        fi
        grep -o '/nix/store/[0-9a-df-np-z]\{32\}-[^"]*' "$profile_manifest" 2>/dev/null || true
        return 0
    fi
    if command -v nix-env >/dev/null 2>&1; then
        nix-env -q --out-path --profile "$resolved_profile_source" 2>/dev/null | awk '{ print $NF }'
    fi
}

# Unpatched vulnix aborts a whole target when one root path has no deriver.
# Split that target into its direct store paths, record the unresolvable ones,
# and scan the rest in one invocation. This is the backstop for a vulnix build
# that does not yet include vulnix-missing-deriver.patch. The patch itself is
# what keeps the closure of a bad root path; this function keeps sibling paths.
salvage_failed_target() {
    salvage_spec="$1"
    salvage_out="$2"
    salvage_log="$3"
    salvage_list="$4"
    : >"$salvage_list"
    case "$salvage_spec" in
        profile:*)
            list_profile_store_paths "${salvage_spec#profile:}" >"$salvage_list" || true
            ;;
        gcroot:*)
            printf '%s\n' "${salvage_spec#gcroot:}" >"$salvage_list"
            ;;
        system)
            if [ -e /run/current-system ]; then
                resolve_symlink_path /run/current-system >"$salvage_list"
            elif [ -e /nix/var/nix/gcroots/current-system ]; then
                resolve_symlink_path /nix/var/nix/gcroots/current-system >"$salvage_list"
            fi
            ;;
        *)
            return 1
            ;;
    esac

    # Prefer the path vulnix named in the failure. That stays correct even when
    # a later nix-store query would disagree, and it avoids probing the store
    # for every element when the error is already specific.
    named_bad_paths=()
    if [ -s "$salvage_log" ]; then
        while IFS= read -r named_bad_path; do
            [ -n "$named_bad_path" ] || continue
            named_bad_paths+=("$named_bad_path")
        done <<EOF
$(grep -o '/nix/store/[^[:space:]'\'']*' "$salvage_log" 2>/dev/null || true)
EOF
    fi

    resolvable_paths=()
    while IFS= read -r salvage_path; do
        [ -n "$salvage_path" ] || continue
        case "$salvage_path" in
            /nix/store/*) ;;
            *) continue ;;
        esac
        path_named_bad=0
        if [ "${#named_bad_paths[@]}" -gt 0 ]; then
            for named_bad_path in ${named_bad_paths[@]+"${named_bad_paths[@]}"}; do
                if [ "$named_bad_path" = "$salvage_path" ]; then
                    path_named_bad=1
                    break
                fi
            done
        fi
        if [ "$path_named_bad" -eq 1 ]; then
            record_unscanned_path "$salvage_path"
        elif [ "${#named_bad_paths[@]}" -gt 0 ] || path_has_loadable_deriver "$salvage_path"; then
            resolvable_paths+=("$salvage_path")
        else
            record_unscanned_path "$salvage_path"
        fi
    done <"$salvage_list"

    if [ "${#resolvable_paths[@]}" -eq 0 ]; then
        printf '[]\n' >"$salvage_out"
        printf 'coverage salvage: no resolvable store paths in %s\n' "$salvage_spec" >"$salvage_log"
        return 0
    fi

    "$vulnix_bin" --json --cache-dir "$cache_dir" \
        ${closure_args[@]+"${closure_args[@]}"} --whitelist "$whitelist_file" \
        ${resolvable_paths[@]+"${resolvable_paths[@]}"} >"$salvage_out" 2>"$salvage_log"
    salvage_rc=$?
    if valid_scan_json "$salvage_out" "$salvage_rc"; then
        return 0
    fi
    if ! deriver_error_log "$salvage_log"; then
        return 1
    fi

    # One remaining bad path can still abort the combined invocation. Retry
    # each direct path once. Do not expand those paths into full closures:
    # that is the patched vulnix behavior, and doing it here would start one
    # NVD-backed process per store path.
    salvage_max_paths="${NIX_VULNIX_SALVAGE_MAX_PATHS:-40}"
    case "$salvage_max_paths" in
        ''|*[!0-9]*) salvage_max_paths=40 ;;
    esac
    if [ "${#resolvable_paths[@]}" -gt "$salvage_max_paths" ]; then
        printf 'coverage salvage: %s resolvable paths exceeds cap %s\n' \
            "${#resolvable_paths[@]}" "$salvage_max_paths" >>"$salvage_log"
        return 1
    fi

    salvage_parts=()
    salvage_index=0
    for salvage_one_path in ${resolvable_paths[@]+"${resolvable_paths[@]}"}; do
        salvage_index=$((salvage_index + 1))
        salvage_one_out="${salvage_out}.part-${salvage_index}"
        salvage_one_log="${salvage_log}.part-${salvage_index}"
        "$vulnix_bin" --json --cache-dir "$cache_dir" \
            ${closure_args[@]+"${closure_args[@]}"} --whitelist "$whitelist_file" \
            "$salvage_one_path" >"$salvage_one_out" 2>"$salvage_one_log"
        salvage_one_rc=$?
        printf '\n--- salvage path %s (exit %s) ---\n' "$salvage_one_path" "$salvage_one_rc" >>"$salvage_log"
        cat "$salvage_one_log" >>"$salvage_log" 2>/dev/null || true
        if valid_scan_json "$salvage_one_out" "$salvage_one_rc"; then
            salvage_parts+=("$salvage_one_out")
        elif deriver_error_log "$salvage_one_log"; then
            record_unscanned_path "$salvage_one_path"
        else
            return 1
        fi
    done

    if [ "${#salvage_parts[@]}" -eq 0 ]; then
        printf '[]\n' >"$salvage_out"
        return 0
    fi
    salvage_python=$(find_scan_python 2>/dev/null || true)
    if [ -n "$salvage_python" ]; then
        "$salvage_python" - "$salvage_out" ${salvage_parts[@]+"${salvage_parts[@]}"} <<'PY'
import json
import sys

output_path = sys.argv[1]
merged = []
seen = set()
for input_path in sys.argv[2:]:
    with open(input_path, encoding="utf-8") as handle:
        data = json.load(handle)
    if not isinstance(data, list):
        continue
    for item in data:
        if isinstance(item, dict):
            key = item.get("derivation") or json.dumps(item, sort_keys=True)
        else:
            key = json.dumps(item, sort_keys=True)
        if key in seen:
            continue
        seen.add(key)
        merged.append(item)
with open(output_path, "w", encoding="utf-8") as handle:
    json.dump(merged, handle, indent=1)
    handle.write("\n")
PY
        return 0
    fi
    printf '[\n' >"$salvage_out"
    salvage_wrote=0
    for salvage_part in ${salvage_parts[@]+"${salvage_parts[@]}"}; do
        salvage_items="${salvage_part}.items"
        strip_json_array_items "$salvage_part" "$salvage_items"
        if grep -q '[^[:space:]]' "$salvage_items" 2>/dev/null; then
            if [ "$salvage_wrote" -eq 1 ]; then
                printf ',\n' >>"$salvage_out"
            fi
            cat "$salvage_items" >>"$salvage_out"
            salvage_wrote=1
        fi
    done
    printf ']\n' >>"$salvage_out"
    return 0
}

run_scan_targets() {
    scan_out_file="$1"
    scan_log_file="$2"
    shift 2
    target_args=()
    invalid_target_spec=""

    for scan_target_spec in "$@"; do
        if ! append_target_args "$scan_target_spec"; then
            invalid_target_spec="$scan_target_spec"
            break
        fi
    done
    if [ -n "$invalid_target_spec" ]; then
        echo "unknown scan target spec: $invalid_target_spec" >"$scan_log_file"
        return 3
    fi

    "$vulnix_bin" --json --cache-dir "$cache_dir" \
        ${closure_args[@]+"${closure_args[@]}"} --whitelist "$whitelist_file" \
        ${target_args[@]+"${target_args[@]}"} >"$scan_out_file" 2>"$scan_log_file"
}

find_scan_python() {
    # Prefer the Python interpreter already present in vulnix's runtime closure.
    # That keeps JSON merging independent of a host Python installation, which
    # matters for minimal Linux hosts and the distroless-style sidecar image.
    python_bindir=$(grep "^PATH='/nix/store/[^']*-python3-[^']*/bin'" "$vulnix_bin" 2>/dev/null | tail -n 1 | sed "s|^PATH='\(/nix/store/[^']*-python3-[^']*/bin\)'\$PATH.*|\1|")
    if [ -n "$python_bindir" ] && [ -x "$python_bindir/python3" ]; then
        printf '%s\n' "$python_bindir/python3"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1 && python3 -c 'pass' >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    return 1
}

if [ -z "$vulnix_bin" ] || [ ! -x "$vulnix_bin" ]; then
    scan_error="vulnix binary not found or not executable"
    printf '%s\n' "$scan_error" >"$tmp_log"
    printf '[]\n' >"$tmp_report"
elif [ "$mode" = "active" ] && [ "$profile_count" -eq 0 ] && [ "$system_target_count" -eq 0 ]; then
    scan_error="no active system closure or Nix profiles found"
    printf '%s\n' "$scan_error" >"$tmp_log"
    printf '[]\n' >"$tmp_report"
    scan_exit_code=3
else
    vulnix_version=$($vulnix_bin --version 2>/dev/null | head -n 1)
    [ -n "$vulnix_version" ] || vulnix_version="vulnix unknown"

    "$vulnix_bin" --json --cache-dir "$cache_dir" ${scan_args[@]+"${scan_args[@]}"} >"$tmp_report" 2>"$tmp_log"
    scan_exit_code=$?

    if valid_scan_json "$tmp_report" "$scan_exit_code"; then
        scan_status=success
        scan_target_count=${#target_specs[@]}
        if [ "$mode" = "deep" ] && [ "$scan_target_count" -eq 0 ]; then
            scan_target_count=1
        fi
        scan_targets_succeeded=$scan_target_count
    else
        # A single legacy profile or copied store path can lack deriver metadata.
        # That must not discard every other scan target. Retry target-by-target
        # and merge the valid per-target JSON arrays; only a total failure is a
        # scanner failure. Per-target failures remain visible in metadata and
        # metrics as coverage degradation.
        batch_log="$report_dir/.${artifact_base}.batch.log.tmp"
        cp "$tmp_log" "$batch_log" 2>/dev/null || printf 'batch log unavailable\n' >"$batch_log"
        fallback_specs=()

        if [ "$mode" = "deep" ] && [ "${#target_specs[@]}" -eq 0 ]; then
            fallback_specs=("gcroots")
        else
            fallback_specs=(${target_specs[@]+"${target_specs[@]}"})
        fi

        scan_target_count=${#fallback_specs[@]}
        if [ "$scan_target_count" -eq 0 ]; then
            scan_error="batch scan failed and no individual scan targets were discovered"
            mv "$batch_log" "$tmp_log" 2>/dev/null || true
            printf '[]\n' >"$tmp_report"
        else
            work_dir=$(mktemp -d "$report_dir/.${artifact_base}.work.XXXXXX" 2>/dev/null || echo "")
            if [ -z "$work_dir" ]; then
                scan_error="batch scan failed and temporary per-target workspace could not be created"
                mv "$batch_log" "$tmp_log" 2>/dev/null || true
                printf '[]\n' >"$tmp_report"
            else
                merged_report="$work_dir/merged.json"
                printf '[\n' >"$merged_report"
                wrote_items=0
                target_index=0
                successful_target_files=()
                printf 'batch scan failed; falling back to per-target scans\n\n' >"$tmp_log"
                cat "$batch_log" >>"$tmp_log" 2>/dev/null || true

                fallback_batch_size="${NIX_VULNIX_FALLBACK_BATCH_SIZE:-10}"
                case "$fallback_batch_size" in
                    ''|*[!0-9]*) fallback_batch_size=10 ;;
                esac
                if [ "$fallback_batch_size" -lt 1 ]; then
                    fallback_batch_size=1
                fi

                spec_index=0
                while [ "$spec_index" -lt "${#fallback_specs[@]}" ]; do
                    chunk_specs=()
                    chunk_count=0
                    while [ "$spec_index" -lt "${#fallback_specs[@]}" ] && [ "$chunk_count" -lt "$fallback_batch_size" ]; do
                        chunk_specs+=("${fallback_specs[$spec_index]}")
                        spec_index=$((spec_index + 1))
                        chunk_count=$((chunk_count + 1))
                    done

                    target_index=$((target_index + 1))
                    target_out="$work_dir/target-$target_index.json"
                    target_log="$work_dir/target-$target_index.log"
                    run_scan_targets "$target_out" "$target_log" ${chunk_specs[@]+"${chunk_specs[@]}"}
                    target_rc=$?
                    printf '\n--- fallback target group %s: count=%s (exit %s) ---\n' "$target_index" "$chunk_count" "$target_rc" >>"$tmp_log"
                    cat "$target_log" >>"$tmp_log" 2>/dev/null || true

                    if valid_scan_json "$target_out" "$target_rc"; then
                        scan_targets_succeeded=$((scan_targets_succeeded + chunk_count))
                        successful_target_files+=("$target_out")
                    elif [ "$chunk_count" -eq 1 ] && deriver_error_log "$target_log" && \
                        salvage_failed_target "${chunk_specs[0]}" "$target_out" "$target_log" "$work_dir/salvage-$target_index.paths"; then
                        printf 'salvaged target %s after missing-deriver failure\n' "${chunk_specs[0]}" >>"$tmp_log"
                        cat "$target_log" >>"$tmp_log" 2>/dev/null || true
                        scan_targets_succeeded=$((scan_targets_succeeded + 1))
                        successful_target_files+=("$target_out")
                    elif [ "$chunk_count" -eq 1 ]; then
                        scan_targets_failed=$((scan_targets_failed + 1))
                        add_failed_scan_target "${chunk_specs[0]}"
                    else
                        printf 'target group failed; retrying its targets individually\n' >>"$tmp_log"
                        for individual_target_spec in ${chunk_specs[@]+"${chunk_specs[@]}"}; do
                            target_index=$((target_index + 1))
                            individual_out="$work_dir/target-$target_index.json"
                            individual_log="$work_dir/target-$target_index.log"
                            run_scan_targets "$individual_out" "$individual_log" "$individual_target_spec"
                            individual_rc=$?
                            printf '\n--- target %s: %s (exit %s) ---\n' "$target_index" "$individual_target_spec" "$individual_rc" >>"$tmp_log"
                            cat "$individual_log" >>"$tmp_log" 2>/dev/null || true
                            if valid_scan_json "$individual_out" "$individual_rc"; then
                                scan_targets_succeeded=$((scan_targets_succeeded + 1))
                                successful_target_files+=("$individual_out")
                            elif deriver_error_log "$individual_log" && \
                                salvage_failed_target "$individual_target_spec" "$individual_out" "$individual_log" "$work_dir/salvage-$target_index.paths"; then
                                printf 'salvaged target %s after missing-deriver failure\n' "$individual_target_spec" >>"$tmp_log"
                                cat "$individual_log" >>"$tmp_log" 2>/dev/null || true
                                scan_targets_succeeded=$((scan_targets_succeeded + 1))
                                successful_target_files+=("$individual_out")
                            else
                                scan_targets_failed=$((scan_targets_failed + 1))
                                add_failed_scan_target "$individual_target_spec"
                            fi
                        done
                    fi
                done

                scan_python=$(find_scan_python 2>/dev/null || echo "")
                if [ -n "$scan_python" ]; then
                    cat >"$work_dir/merge-reports.py" <<'PYMERGE'
import json
import sys

output_path = sys.argv[1]
input_paths = sys.argv[2:]
merged = []
seen = set()

for input_path in input_paths:
    with open(input_path, encoding="utf-8") as handle:
        data = json.load(handle)
    if not isinstance(data, list):
        continue
    for item in data:
        if isinstance(item, dict):
            # The derivation is the host-level unique object being assessed.
            # Fall back to the complete object if an unexpected schema appears.
            key = item.get("derivation") or json.dumps(item, sort_keys=True)
        else:
            key = json.dumps(item, sort_keys=True)
        if key in seen:
            continue
        seen.add(key)
        merged.append(item)

with open(output_path, "w", encoding="utf-8") as handle:
    json.dump(merged, handle, indent=1)
    handle.write("\n")
PYMERGE
                    if [ "${#successful_target_files[@]}" -gt 0 ]; then
                        "$scan_python" "$work_dir/merge-reports.py" "$merged_report" ${successful_target_files[@]+"${successful_target_files[@]}"} 2>>"$tmp_log" || cp "$merged_report" "$tmp_report"
                    else
                        printf '[]
' >"$merged_report"
                    fi
                else
                    # Last-resort textual merge for an unexpected vulnix package
                    # whose embedded Python path cannot be discovered. This preserves
                    # scan results but cannot deduplicate objects across targets.
                    for target_out in ${successful_target_files[@]+"${successful_target_files[@]}"}; do
                        target_items="$work_dir/items-$wrote_items.json"
                        strip_json_array_items "$target_out" "$target_items"
                        if grep -q '[^[:space:]]' "$target_items" 2>/dev/null; then
                            if [ "$wrote_items" -eq 1 ]; then
                                printf ',
' >>"$merged_report"
                            fi
                            cat "$target_items" >>"$merged_report"
                            printf '
' >>"$merged_report"
                            wrote_items=$((wrote_items + 1))
                        fi
                    done
                    printf ']
' >>"$merged_report"
                fi
                cp "$merged_report" "$tmp_report"
                rm -rf "$work_dir" 2>/dev/null || true

                if [ "$scan_targets_succeeded" -gt 0 ]; then
                    scan_status=success
                    if [ "$scan_targets_failed" -gt 0 ]; then
                        scan_error="partial_target_failures=$scan_targets_failed/$scan_target_count"
                    fi
                else
                    scan_error="all individual scan targets failed after batch scan failure"
                fi
            fi
        fi
    fi

    if [ "$scan_status" = "success" ]; then
        # vulnix JSON is a list of affected derivations. Each object has one
        # affected_by key, so this is a stable count without requiring jq.
        affected_count=$(grep -o '"affected_by"' "$tmp_report" 2>/dev/null | wc -l | tr -d ' ')
        case "$affected_count" in
            ''|*[!0-9]*) affected_count=0 ;;
        esac
    fi
fi

scan_finished_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
end_epoch=$(date +%s)
duration_seconds=$((end_epoch - start_epoch))

coverage_file_name="${artifact_base}.coverage"
final_coverage="$report_dir/$coverage_file_name"
tmp_coverage="$report_dir/.${artifact_base}.coverage.tmp"
: >"$tmp_coverage"
if [ -f "$tmp_log" ]; then
    awk '
        /vulnix-coverage-gap/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^path=\/nix\/store\//) {
                    print "unscanned_path\t" substr($i, 6)
                }
            }
        }
    ' "$tmp_log" >>"$tmp_coverage" 2>/dev/null || true
fi
for recorded_unscanned_path in ${unscanned_store_paths[@]+"${unscanned_store_paths[@]}"}; do
    printf 'unscanned_path\t%s\n' "$recorded_unscanned_path" >>"$tmp_coverage"
done
for failed_scan_target in ${failed_target_specs[@]+"${failed_target_specs[@]}"}; do
    printf 'failed_target\t%s\n' "$failed_scan_target" >>"$tmp_coverage"
done
if [ -s "$tmp_coverage" ]; then
    sort -u "$tmp_coverage" -o "$tmp_coverage" 2>/dev/null || true
fi
scan_unscanned_path_count=$(awk -F '\t' '$1 == "unscanned_path" { count++ } END { print count + 0 }' "$tmp_coverage" 2>/dev/null || echo 0)
scan_failed_targets=$(awk -F '\t' '$1 == "failed_target" { printf "%s%s", sep, $2; sep="," }' "$tmp_coverage" 2>/dev/null || echo "")
scan_unscanned_paths=$(awk -F '\t' '$1 == "unscanned_path" { printf "%s%s", sep, $2; sep="," }' "$tmp_coverage" 2>/dev/null || echo "")
case "$scan_unscanned_path_count" in
    ''|*[!0-9]*) scan_unscanned_path_count=0 ;;
esac
if [ "$scan_status" = "success" ] && [ "$scan_unscanned_path_count" -gt 0 ]; then
    if [ -n "$scan_error" ]; then
        scan_error="${scan_error};partial_path_coverage_gaps=$scan_unscanned_path_count"
    else
        scan_error="partial_path_coverage_gaps=$scan_unscanned_path_count"
    fi
fi

if [ "$scan_status" = "success" ] && { [ -n "$scan_error" ] || [ "$scan_targets_failed" -gt 0 ] || [ "$scan_unscanned_path_count" -gt 0 ]; }; then
    scan_degraded=1
fi

# Compare against the report that is still linked as latest-* before the
# symlink is advanced below. This produces a scan-to-scan delta instead of a
# wall-clock gauge delta, which is the meaningful vulnerability jump signal.
if [ "$scan_status" = "success" ] && [ -r "$report_dir/latest-${mode}.json" ]; then
    previous_affected_count=$(grep -o '"affected_by"' "$report_dir/latest-${mode}.json" 2>/dev/null | wc -l | tr -d ' ')
    case "$previous_affected_count" in
        ''|*[!0-9]*) previous_affected_count="" ;;
    esac
    if [ -n "$previous_affected_count" ]; then
        affected_delta=$((affected_count - previous_affected_count))
    fi
fi

final_report="$report_dir/${artifact_base}.json"
final_log="$report_dir/${artifact_base}.log"
final_meta="$report_dir/${artifact_base}.meta"

mv "$tmp_report" "$final_report"
mv "$tmp_log" "$final_log"
mv "$tmp_coverage" "$final_coverage"
chmod 0644 "$final_report" "$final_log" "$final_coverage" 2>/dev/null || true

cat >"$tmp_meta" <<META
schema_version=1
scan_mode=$mode
hostname=$scan_hostname
scan_started_at=$scan_started_at
scan_finished_at=$scan_finished_at
scan_duration_seconds=$duration_seconds
scan_exit_code=$scan_exit_code
scan_status=$scan_status
scan_error=$scan_error
affected_derivations=$affected_count
scan_targets=$scan_target_count
scan_targets_succeeded=$scan_targets_succeeded
scan_targets_failed=$scan_targets_failed
scan_failed_targets=$scan_failed_targets
scan_unscanned_paths_count=$scan_unscanned_path_count
scan_unscanned_paths=$scan_unscanned_paths
vulnix_version=${vulnix_version:-vulnix unknown}
report_file=${artifact_base}.json
log_file=${artifact_base}.log
coverage_file=$coverage_file_name
META
mv "$tmp_meta" "$final_meta"
chmod 0644 "$final_meta" 2>/dev/null || true

ln -sfn "${artifact_base}.json" "$report_dir/latest-${mode}.json" 2>/dev/null || true
ln -sfn "${artifact_base}.log" "$report_dir/latest-${mode}.log" 2>/dev/null || true
ln -sfn "${artifact_base}.meta" "$report_dir/latest-${mode}.meta" 2>/dev/null || true
ln -sfn "${artifact_base}.coverage" "$report_dir/latest-${mode}.coverage" 2>/dev/null || true

if [ -n "$metrics_dir" ] && [ -d "$metrics_dir" ]; then
    metrics_tmp="$metrics_dir/.nix-vulnix-${mode}.prom.tmp"
    cat >"$metrics_tmp" <<METRICS
# HELP nix_vulnix_scan_success Whether the most recent vulnix scan completed and emitted valid JSON.
# TYPE nix_vulnix_scan_success gauge
nix_vulnix_scan_success{mode="$mode"} $([ "$scan_status" = "success" ] && echo 1 || echo 0)
# HELP nix_vulnix_scan_degraded Whether the most recent scan had partial target failures, unscanned paths, or another non-fatal scan error.
# TYPE nix_vulnix_scan_degraded gauge
nix_vulnix_scan_degraded{mode="$mode"} $scan_degraded
# HELP nix_vulnix_scan_last_run_timestamp_seconds Unix timestamp of the most recent vulnix scan completion.
# TYPE nix_vulnix_scan_last_run_timestamp_seconds gauge
nix_vulnix_scan_last_run_timestamp_seconds{mode="$mode"} $end_epoch
# HELP nix_vulnix_scan_duration_seconds Duration of the most recent vulnix scan.
# TYPE nix_vulnix_scan_duration_seconds gauge
nix_vulnix_scan_duration_seconds{mode="$mode"} $duration_seconds
# HELP nix_vulnix_scan_affected_derivations Number of affected derivations in the most recent vulnix report.
# TYPE nix_vulnix_scan_affected_derivations gauge
nix_vulnix_scan_affected_derivations{mode="$mode"} $affected_count
# HELP nix_vulnix_scan_affected_derivations_delta Signed change in affected derivations since the previous scan in this mode.
# TYPE nix_vulnix_scan_affected_derivations_delta gauge
nix_vulnix_scan_affected_derivations_delta{mode="$mode"} $affected_delta
# HELP nix_vulnix_scan_targets Number of scan targets discovered for the most recent scan.
# TYPE nix_vulnix_scan_targets gauge
nix_vulnix_scan_targets{mode="$mode"} $scan_target_count
# HELP nix_vulnix_scan_target_failures Number of scan targets that failed after per-target fallback.
# TYPE nix_vulnix_scan_target_failures gauge
nix_vulnix_scan_target_failures{mode="$mode"} $scan_targets_failed
# HELP nix_vulnix_scan_unscanned_paths Closure paths skipped because derivation metadata could not be resolved.
# TYPE nix_vulnix_scan_unscanned_paths gauge
nix_vulnix_scan_unscanned_paths{mode="$mode"} $scan_unscanned_path_count
METRICS
    mv "$metrics_tmp" "$metrics_dir/nix-vulnix-${mode}.prom" 2>/dev/null || rm -f "$metrics_tmp"
fi

push_scan_metrics \
    "$([ "$scan_status" = "success" ] && echo 1 || echo 0)" \
    "$scan_degraded" \
    "$end_epoch" \
    "$duration_seconds" \
    "$affected_count" \
    "$scan_target_count" \
    "$scan_targets_failed" \
    "$affected_delta" \
    "$scan_unscanned_path_count"

# Prune scan artifacts without following latest-* symlinks. Failure to prune
# must not convert an otherwise successful scan into a failed scan.
find "$report_dir" -type f -name 'scan_*' -mtime "+$retention_days" -print 2>/dev/null |
    while IFS= read -r old_file; do
        rm -f "$old_file" 2>/dev/null || true
    done

printf 'nix-vulnix %s: status=%s exit=%s affected_derivations=%s report=%s\n' \
    "$mode" "$scan_status" "$scan_exit_code" "$affected_count" "$final_report"

if [ "$scan_status" = "success" ]; then
    exit 0
fi
exit 1
