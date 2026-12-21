#!/usr/bin/env bash
# Edit (or view/create/rekey) an Ansible vault file inside a container.
#
# Wraps the `docker run ... ansible-vault edit` pattern documented in
# AGENTS.md ("Vault Edits (Agent → User Handoff)"):
#   - vault password file mounted read-only
#   - vault DIRECTORY mounted (not the file) so ansible-vault's atomic
#     temp-file + rename replace works inside the container
#   - VAULT_EDITOR used inside the container (must exist in the image —
#     alpine/ansible ships busybox vi only, so host $EDITOR is NOT passed
#     through: host editors like nano/code/emacs aren't installed there)
#
# Usage:
#   scripts/edit-vault.sh                       # edit the default levonk vault
#   scripts/edit-vault.sh edit [vault-file]     # edit (default action)
#   scripts/edit-vault.sh view [vault-file]     # view decrypted contents
#   scripts/edit-vault.sh create <vault-file>   # create a new vault file
#   scripts/edit-vault.sh rekey [vault-file]    # change vault password
#
# Environment overrides:
#   CONTAINER_RUNTIME     (default: first of docker, podman, container in PATH;
#                          OrbStack/Docker Desktop/colima expose the `docker`
#                          CLI, so they need no special-casing)
#   VAULT_PASSWORD_FILE   (default: ~/.ansible/vault_password)
#   ANSIBLE_IMAGE         (default: alpine/ansible:latest)
#   VAULT_EDITOR          (default: vi; editor inside the container — the
#                          alpine/ansible image only has busybox vi)
#   APPLE_CONTAINER_PODMAN_FALLBACK
#                          (default: 1; retry Apple container runtime/mount
#                          failures with podman when podman is available)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_VAULT="$REPO_ROOT/levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml"
VAULT_PASSWORD_FILE="${VAULT_PASSWORD_FILE:-$HOME/.ansible/vault_password}"
ANSIBLE_IMAGE="${ANSIBLE_IMAGE:-alpine/ansible:latest}"
CONTAINER_EDITOR="${VAULT_EDITOR:-vi}"
RUNTIME_SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/edit-vault.XXXXXX")"
trap 'rm -rf "$RUNTIME_SCRATCH"' EXIT
RUNTIME_FAILURE_KIND=""
RUNTIME_STDERR_FILE=""
RUNTIME_EXIT_STATUS=0
RUNTIME_ATTEMPT=0
MOUNT_ARGS=()
VAULT_PW_CONTAINER=""

usage() {
    sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

runtime_name() {
    printf '%s\n' "${1##*/}"
}

podman_machine_state() {
    "$1" machine inspect --format '{{.State}}' 2>/dev/null || true
}

podman_usable_or_startable() {
    if "$1" info >/dev/null 2>&1; then
        return 0
    fi
    [ "$(podman_machine_state "$1")" = "stopped" ]
}

ensure_podman_ready() {
    local rt="$1"
    local state

    if "$rt" info >/dev/null 2>&1; then
        return 0
    fi

    state="$(podman_machine_state "$rt")"
    if [ "$state" != "stopped" ]; then
        echo "ERROR: Podman is unavailable and the default machine is not stopped (state: '${state:-unknown}')." >&2
        echo "       Check 'podman machine list' and 'podman system connection list'." >&2
        echo "       If the machine is running but its SSH connection is stale, restart it with" >&2
        echo "       'podman machine stop && podman machine start'." >&2
        return 1
    fi

    echo "Starting existing Podman machine..." >&2
    if ! "$rt" machine start >&2; then
        echo "ERROR: failed to start the Podman machine." >&2
        return 1
    fi
    if ! "$rt" info >/dev/null 2>&1; then
        echo "ERROR: Podman is still unavailable after starting its machine. Check 'podman system connection list'." >&2
        return 1
    fi
}

prepare_runtime() {
    local rt="$1"

    case "$(runtime_name "$rt")" in
        podman)
            ensure_podman_ready "$rt"
            ;;
        container)
            if ! "$rt" system status >/dev/null 2>&1; then
                echo "Starting Apple container service..." >&2
                if ! "$rt" system start --enable-kernel-install >&2; then
                    echo "ERROR: failed to start the Apple container service." >&2
                    return 1
                fi
            fi
            ;;
    esac
}

qualified_ansible_image() {
    local rt="$1"
    local image="$ANSIBLE_IMAGE"

    # podman and Apple container don't assume docker.io for unqualified image
    # names (podman may prompt interactively for a registry) — qualify explicitly.
    case "$(runtime_name "$rt")" in
        podman|container)
            case "${image%%/*}" in
                *.*|*:*|localhost) ;;
                *) image="docker.io/$image" ;;
            esac
            ;;
    esac
    printf '%s\n' "$image"
}

configure_mounts() {
    local rt="$1"

    # Per-runtime run arguments. Apple container needs --mount syntax (its -v
    # read-only suffix isn't documented) and can only bind-mount directories.
    case "$(runtime_name "$rt")" in
        container)
            local pw_dir
            pw_dir="$(cd "$(dirname "$VAULT_PASSWORD_FILE")" && pwd)"
            if [ "$pw_dir" = "$VAULT_DIR" ]; then
                MOUNT_ARGS=(--mount "type=bind,source=$VAULT_DIR,target=/vault-dir")
                VAULT_PW_CONTAINER="/vault-dir/$(basename "$VAULT_PASSWORD_FILE")"
            else
                MOUNT_ARGS=(
                    --mount "type=bind,source=$pw_dir,target=/vault-pw-dir,readonly"
                    --mount "type=bind,source=$VAULT_DIR,target=/vault-dir"
                )
                VAULT_PW_CONTAINER="/vault-pw-dir/$(basename "$VAULT_PASSWORD_FILE")"
            fi
            ;;
        *)
            MOUNT_ARGS=(
                -v "$VAULT_PASSWORD_FILE:/vault_password:ro"
                -v "$VAULT_DIR:/vault-dir"
            )
            VAULT_PW_CONTAINER="/vault_password"
            ;;
    esac
}

apple_container_runtime_error() {
    [ -f "$1" ] || return 1
    grep -Eq '^Error:|VZErrorDomain|NSPOSIXErrorDomain|directory sharing device configuration' "$1"
}

show_runtime_stderr() {
    if [ -n "$1" ] && [ -s "$1" ]; then
        cat "$1" >&2
    fi
}

run_vault_container() {
    local rt="$1"
    local image status
    shift

    RUNTIME_FAILURE_KIND=""
    RUNTIME_EXIT_STATUS=125
    RUNTIME_ATTEMPT=$((RUNTIME_ATTEMPT + 1))
    RUNTIME_STDERR_FILE="$RUNTIME_SCRATCH/runtime-$RUNTIME_ATTEMPT.stderr"

    if ! prepare_runtime "$rt"; then
        RUNTIME_FAILURE_KIND="runtime"
        return 125
    fi
    if ! configure_mounts "$rt"; then
        RUNTIME_FAILURE_KIND="runtime"
        return 125
    fi

    image="$(qualified_ansible_image "$rt")"

    # Capture stderr so an Apple container runtime/mount failure can be
    # recognized without forcing the user to read its Virtualization.framework
    # dump before the podman fallback is tried. Stdout and stdin stay attached
    # to the terminal for view output and interactive editing.
    set +e
    # shellcheck disable=SC2086
    "$rt" run --rm $TTY_FLAGS \
        "${MOUNT_ARGS[@]}" \
        -e "EDITOR=$CONTAINER_EDITOR" \
        "$image" \
        ansible-vault "$ACTION" "/vault-dir/$VAULT_NAME" --vault-password-file "$VAULT_PW_CONTAINER" \
        "$@" \
        2>"$RUNTIME_STDERR_FILE"
    status=$?
    set -e
    RUNTIME_EXIT_STATUS="$status"

    if [ "$status" -ne 0 ]; then
        if [ "$(runtime_name "$rt")" = "container" ] && apple_container_runtime_error "$RUNTIME_STDERR_FILE"; then
            RUNTIME_FAILURE_KIND="runtime"
            return 125
        fi
        RUNTIME_FAILURE_KIND="command"
    fi
    return "$status"
}

ACTION="${1:-edit}"
case "$ACTION" in
    -h|--help|help) usage; exit 0 ;;
    edit|view|create|rekey) ;;
    *)
        # No action given — treat first arg as a vault file path.
        if [ -f "$ACTION" ] || [ "$ACTION" != "${ACTION#*/}" ]; then
            set -- edit "$@"
            ACTION="edit"
        else
            echo "ERROR: unknown action '$ACTION' (expected: edit|view|create|rekey)" >&2
            usage >&2
            exit 1
        fi
        ;;
esac

VAULT_FILE="${2:-$DEFAULT_VAULT}"

# Vault files live inside git submodules (e.g. `levonk`), which Orca
# worktrees and fresh clones may not have checked out (`git submodule
# status` shows `-`). Auto-init the owning submodule when the target path
# is inside the repo — BEFORE path resolution below, since the vault dir
# doesn't exist until the submodule is populated.
VAULT_ABS="$VAULT_FILE"
case "$VAULT_ABS" in
    /*) ;;
    *)  VAULT_ABS="$PWD/$VAULT_FILE" ;;
esac
if [ "$ACTION" != "create" ] && [ ! -f "$VAULT_ABS" ]; then
    case "$VAULT_ABS" in
        "$REPO_ROOT"/*)
            rel="${VAULT_ABS#"$REPO_ROOT"/}"
            top="$(printf '%s' "$rel" | cut -d/ -f1)"
            sub_path="$(git -C "$REPO_ROOT" config -f .gitmodules --get "submodule.$top.path" 2>/dev/null || true)"
            if [ -n "$sub_path" ]; then
                case "$VAULT_ABS" in
                    "$REPO_ROOT/$sub_path"/*|"$REPO_ROOT/$sub_path")
                        echo "Vault file missing — initializing submodule '$top'..." >&2
                        git -C "$REPO_ROOT" submodule update --init "$top"
                        ;;
                esac
            fi
            ;;
    esac
fi

# Resolve to a physical absolute path (portable; no realpath/readlink -f on
# macOS). This matters on macOS because /var is a symlink to /private/var:
# git reports physical worktree paths, and mixing logical and physical paths
# breaks the vault-file relative-path calculation below.
VAULT_FILE="$(cd "$(dirname "$VAULT_FILE")" && pwd -P)/$(basename "$VAULT_FILE")"

# Pick a container runtime: explicit override, else docker → podman →
# Apple `container`.
CONTAINER_RUNTIME="${CONTAINER_RUNTIME:-}"
if [ -n "$CONTAINER_RUNTIME" ]; then
    if ! command -v "$CONTAINER_RUNTIME" >/dev/null 2>&1; then
        echo "ERROR: CONTAINER_RUNTIME='$CONTAINER_RUNTIME' not found in PATH" >&2
        exit 1
    fi
else
    for rt in docker podman container; do
        if command -v "$rt" >/dev/null 2>&1; then
            case "$rt" in
                container) container system status >/dev/null 2>&1 || continue ;;
                podman) podman_usable_or_startable "$rt" || continue ;;
                *) "$rt" info >/dev/null 2>&1 || continue ;;
            esac
            CONTAINER_RUNTIME="$rt"
            break
        fi
    done
    if [ -z "$CONTAINER_RUNTIME" ]; then
        for rt in container podman; do
            if command -v "$rt" >/dev/null 2>&1; then
                CONTAINER_RUNTIME="$rt"
                break
            fi
        done
    fi
    if [ -z "$CONTAINER_RUNTIME" ]; then
        echo "ERROR: no usable container runtime found (tried: docker, podman, container)" >&2
        echo "       install one, or set CONTAINER_RUNTIME to a runtime binary" >&2
        exit 1
    fi
fi

if [ ! -f "$VAULT_PASSWORD_FILE" ]; then
    echo "ERROR: vault password file not found: $VAULT_PASSWORD_FILE" >&2
    exit 1
fi

if [ "$ACTION" != "create" ] && [ ! -f "$VAULT_FILE" ]; then
    echo "ERROR: vault file not found: $VAULT_FILE" >&2
    exit 1
fi

if [ "$ACTION" = "create" ] && [ -f "$VAULT_FILE" ]; then
    echo "ERROR: vault file already exists: $VAULT_FILE (use 'edit')" >&2
    exit 1
fi

VAULT_DIR="$(dirname "$VAULT_FILE")"
VAULT_NAME="$(basename "$VAULT_FILE")"

# Staleness check — the vault is a single encrypted blob that git cannot
# merge, so editing a copy that is BEHIND the canonical remote branch silently
# reverts keys other work streams added (this actually happened: PR #19
# clobbered 9 keys). Compare blob hashes and branch ancestry. A topic branch
# that is ahead of the canonical branch with committed vault changes is fresh;
# only copies behind it or genuinely divergent copies are dangerous. Content
# equality is the common case since every edit rewrites the blob anyway. Skip
# gracefully when offline or the file is untracked/outside git.
if [ "$ACTION" != "create" ] && [ -f "$VAULT_FILE" ]; then
    VAULT_REPO="$(git -C "$VAULT_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -n "$VAULT_REPO" ]; then
        VAULT_REL="$(python3 -c "import os,sys;print(os.path.relpath(sys.argv[1],sys.argv[2]))" "$VAULT_FILE" "$VAULT_REPO" 2>/dev/null || true)"
        ORIGIN_HEAD="$(git -C "$VAULT_REPO" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
        DEFAULT_BRANCH="${ORIGIN_HEAD#origin/}"
        DEFAULT_BRANCH="${DEFAULT_BRANCH:-master}"
        REMOTE_REF="origin/$DEFAULT_BRANCH"
        git -C "$VAULT_REPO" fetch origin "$DEFAULT_BRANCH" --quiet 2>/dev/null || true
        LOCAL_HASH="$(git -C "$VAULT_REPO" hash-object "$VAULT_FILE" 2>/dev/null || true)"
        HEAD_HASH="$(git -C "$VAULT_REPO" rev-parse "HEAD:$VAULT_REL" 2>/dev/null || true)"
        REMOTE_HASH="$(git -C "$VAULT_REPO" rev-parse "$REMOTE_REF:$VAULT_REL" 2>/dev/null || true)"
        STALE_STATE=""
        if [ -n "$REMOTE_HASH" ] && [ -n "$LOCAL_HASH" ]; then
            REV_COUNTS="$(git -C "$VAULT_REPO" rev-list --left-right --count "HEAD...$REMOTE_REF" 2>/dev/null || true)"
            AHEAD_COUNT="$(printf '%s' "$REV_COUNTS" | awk '{print $1}')"
            BEHIND_COUNT="$(printf '%s' "$REV_COUNTS" | awk '{print $2}')"
            AHEAD_COUNT="${AHEAD_COUNT:-0}"
            BEHIND_COUNT="${BEHIND_COUNT:-0}"
            if [ "$LOCAL_HASH" = "$REMOTE_HASH" ]; then
                STALE_STATE="fresh"
            elif [ "$LOCAL_HASH" != "$HEAD_HASH" ]; then
                STALE_STATE="diverged"
            elif [ "$BEHIND_COUNT" -gt 0 ] && [ "$AHEAD_COUNT" -eq 0 ]; then
                STALE_STATE="behind"
            elif [ "$BEHIND_COUNT" -gt 0 ]; then
                STALE_STATE="diverged"
            elif [ "$AHEAD_COUNT" -gt 0 ]; then
                STALE_STATE="ahead"
            else
                STALE_STATE="diverged"
            fi
        fi
        case "$STALE_STATE" in
            behind)
                echo "" >&2
                echo "WARNING: this vault is BEHIND $REMOTE_REF." >&2
                echo "The copy on $REMOTE_REF has changes this file does not." >&2
                echo "Editing and committing from this copy will silently REVERT those" >&2
                echo "changes (the vault is one encrypted blob — git cannot merge it)." >&2
                echo "" >&2
                echo "Safer: cd $VAULT_REPO && git pull --ff-only origin $DEFAULT_BRANCH" >&2
                echo "       (or git submodule update from the parent repo), then re-run." >&2
                echo "" >&2
                if [ "$ACTION" = "edit" ] || [ "$ACTION" = "rekey" ]; then
                    if [ -t 0 ]; then
                        printf "Edit this STALE copy anyway? [y/N] " >&2
                        read -r answer
                        case "$answer" in
                            y|Y|yes) echo "Proceeding with stale copy — you were warned." >&2 ;;
                            *) echo "Aborted." >&2; exit 1 ;;
                        esac
                    else
                        echo "ERROR: refusing to edit a stale vault non-interactively." >&2
                        exit 1
                    fi
                fi
                ;;
            diverged)
                echo "" >&2
                echo "NOTE: this vault differs from BOTH local HEAD and origin/master" >&2
                echo "(uncommitted changes or divergent copy). If those changes are not" >&2
                echo "yours, verify before editing — vault blobs cannot be git-merged." >&2
                echo "" >&2
                ;;
        esac
    fi
fi

# -i -t only when attached to a terminal (edit/rekey need a TTY; view
# doesn't). Separate flags — all three runtimes accept them, and Apple
# container's parser doesn't combine shorts.
TTY_FLAGS=""
if [ -t 0 ]; then
    TTY_FLAGS="-i -t"
fi

# Hash before editing — compared afterwards so a quit-without-save or a
# no-change save produces no commit.
PRE_HASH=""
if [ -f "$VAULT_FILE" ]; then
    PRE_HASH="$(git hash-object "$VAULT_FILE" 2>/dev/null || shasum "$VAULT_FILE" 2>/dev/null || true)"
fi

RUN_STATUS=0
PRIMARY_FAILURE_KIND=""
PRIMARY_STDERR_FILE=""

if run_vault_container "$CONTAINER_RUNTIME" "${@:3}"; then
    show_runtime_stderr "$RUNTIME_STDERR_FILE"
else
    RUN_STATUS="$RUNTIME_EXIT_STATUS"
    PRIMARY_FAILURE_KIND="$RUNTIME_FAILURE_KIND"
    PRIMARY_STDERR_FILE="$RUNTIME_STDERR_FILE"

    if [ "$(runtime_name "$CONTAINER_RUNTIME")" = "container" ] && \
       [ "$PRIMARY_FAILURE_KIND" = "runtime" ] && \
       [ "${APPLE_CONTAINER_PODMAN_FALLBACK:-1}" != "0" ]; then
        if command -v podman >/dev/null 2>&1; then
            echo "Apple container failed to start; retrying with podman..." >&2
            if run_vault_container podman "${@:3}"; then
                RUN_STATUS=0
                show_runtime_stderr "$RUNTIME_STDERR_FILE"
            else
                RUN_STATUS=$?
                echo "ERROR: podman fallback also failed." >&2
                if [ -s "$PRIMARY_STDERR_FILE" ]; then
                    echo "--- Apple container error ---" >&2
                    cat "$PRIMARY_STDERR_FILE" >&2
                fi
                if [ -n "$RUNTIME_STDERR_FILE" ] && [ -s "$RUNTIME_STDERR_FILE" ]; then
                    echo "--- podman error ---" >&2
                    cat "$RUNTIME_STDERR_FILE" >&2
                fi
            fi
        else
            echo "ERROR: Apple container failed to start, and podman is not available for fallback." >&2
            show_runtime_stderr "$PRIMARY_STDERR_FILE"
        fi
    else
        show_runtime_stderr "$PRIMARY_STDERR_FILE"
    fi
fi

# Auto-commit after a successful mutating action — an uncommitted vault edit
# can be destroyed by any later git operation in the submodule (demonstrated
# 2026-11-29: a reset --hard wiped a key addition). Commit ONLY the vault
# file by explicit pathspec so foreign staged content can never ride along.
# Never pushes — push/PR remains the operator's call.
case "$ACTION" in
    edit|rekey|create)
        if [ "$RUN_STATUS" -eq 0 ] && [ -f "$VAULT_FILE" ]; then
            POST_HASH="$(git hash-object "$VAULT_FILE" 2>/dev/null || shasum "$VAULT_FILE" 2>/dev/null || true)"
            if [ -n "$POST_HASH" ] && [ "$POST_HASH" != "$PRE_HASH" ]; then
                # Recompute repo context if the staleness-check block didn't
                # run (e.g. create action) so the commit still lands.
                if [ -z "${VAULT_REPO:-}" ]; then
                    VAULT_REPO="$(git -C "$VAULT_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
                    VAULT_REL="$(python3 -c "import os,sys;print(os.path.relpath(sys.argv[1],sys.argv[2]))" "$VAULT_FILE" "$VAULT_REPO" 2>/dev/null || true)"
                fi
                if [ -n "$VAULT_REPO" ]; then
                    if git -C "$VAULT_REPO" add -- "$VAULT_REL" 2>/dev/null && \
                       git -C "$VAULT_REPO" commit -q -m "chore(vault): update $VAULT_NAME via edit-vault.sh" -- "$VAULT_REL" 2>/dev/null; then
                        echo "Vault change committed locally (pathspec-limited). Push/PR is your call." >&2
                    else
                        echo "WARNING: vault changed but auto-commit failed — commit it manually NOW." >&2
                    fi
                else
                    echo "WARNING: vault changed but is not inside a git repo — no auto-commit possible." >&2
                fi
            fi
        fi
        ;;
esac
exit "$RUN_STATUS"
