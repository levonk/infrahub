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

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_VAULT="$REPO_ROOT/levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml"
VAULT_PASSWORD_FILE="${VAULT_PASSWORD_FILE:-$HOME/.ansible/vault_password}"
ANSIBLE_IMAGE="${ANSIBLE_IMAGE:-alpine/ansible:latest}"
CONTAINER_EDITOR="${VAULT_EDITOR:-vi}"

usage() {
    sed -n '2,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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

# Resolve to an absolute path (portable; no realpath/readlink -f on macOS).
case "$VAULT_FILE" in
    /*) ;;
    *)  VAULT_FILE="$(cd "$(dirname "$VAULT_FILE")" && pwd)/$(basename "$VAULT_FILE")" ;;
esac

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

if [ "${CONTAINER_RUNTIME##*/}" = "podman" ] && ! "$CONTAINER_RUNTIME" info >/dev/null 2>&1; then
    PODMAN_STATE="$("$CONTAINER_RUNTIME" machine inspect --format '{{.State}}' 2>/dev/null || true)"
    if [ "$PODMAN_STATE" != "stopped" ]; then
        echo "ERROR: Podman is unavailable and no stopped default machine was found. Check 'podman machine list' and 'podman system connection list'." >&2
        exit 1
    fi
    echo "Starting existing Podman machine..." >&2
    "$CONTAINER_RUNTIME" machine start >&2
    if ! "$CONTAINER_RUNTIME" info >/dev/null 2>&1; then
        echo "ERROR: Podman is still unavailable after starting its machine. Check 'podman system connection list'." >&2
        exit 1
    fi
fi

VAULT_DIR="$(dirname "$VAULT_FILE")"
VAULT_NAME="$(basename "$VAULT_FILE")"

# Staleness check — the vault is a single encrypted blob that git cannot
# merge, so editing a copy that is BEHIND origin/master silently reverts
# keys other work streams added (this actually happened: PR #19 clobbered
# 9 keys). Compare blob hashes; content equality is the common case since
# every edit rewrites the blob anyway. Skip gracefully when offline or
# the file is untracked/outside git.
if [ "$ACTION" != "create" ] && [ -f "$VAULT_FILE" ]; then
    VAULT_REPO="$(git -C "$VAULT_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -n "$VAULT_REPO" ]; then
        VAULT_REL="$(python3 -c "import os,sys;print(os.path.relpath(sys.argv[1],sys.argv[2]))" "$VAULT_FILE" "$VAULT_REPO" 2>/dev/null || true)"
        git -C "$VAULT_REPO" fetch origin master --quiet 2>/dev/null || true
        LOCAL_HASH="$(git -C "$VAULT_REPO" hash-object "$VAULT_FILE" 2>/dev/null || true)"
        HEAD_HASH="$(git -C "$VAULT_REPO" rev-parse "HEAD:$VAULT_REL" 2>/dev/null || true)"
        REMOTE_HASH="$(git -C "$VAULT_REPO" rev-parse "origin/master:$VAULT_REL" 2>/dev/null || true)"
        STALE_STATE=""
        if [ -n "$REMOTE_HASH" ] && [ -n "$LOCAL_HASH" ]; then
            if [ "$LOCAL_HASH" = "$REMOTE_HASH" ]; then
                STALE_STATE="fresh"
            elif [ "$LOCAL_HASH" = "$HEAD_HASH" ] && [ "$HEAD_HASH" != "$REMOTE_HASH" ]; then
                STALE_STATE="behind"
            else
                STALE_STATE="diverged"
            fi
        fi
        case "$STALE_STATE" in
            behind)
                echo "" >&2
                echo "WARNING: this vault is BEHIND origin/master." >&2
                echo "The copy on origin/master has changes this file does not." >&2
                echo "Editing and committing from this copy will silently REVERT those" >&2
                echo "changes (the vault is one encrypted blob — git cannot merge it)." >&2
                echo "" >&2
                echo "Safer: cd $VAULT_REPO && git pull --ff-only origin master" >&2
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

# podman and Apple container don't assume docker.io for unqualified image
# names (podman may prompt interactively for a registry) — qualify explicitly.
case "$CONTAINER_RUNTIME" in
    podman|container)
        case "${ANSIBLE_IMAGE%%/*}" in
            *.*|*:*|localhost) ;;
            *) ANSIBLE_IMAGE="docker.io/$ANSIBLE_IMAGE" ;;
        esac
        ;;
esac

# Per-runtime run arguments. Apple container needs its helper service running
# and uses --mount syntax (its -v read-only suffix isn't documented).
case "$CONTAINER_RUNTIME" in
    container)
        if ! container system status >/dev/null 2>&1; then
            echo "Starting Apple container service..." >&2
            container system start --enable-kernel-install
        fi
        # Apple container can only bind-mount directories — mount the
        # password file's parent dir instead of the file itself.
        PW_DIR="$(cd "$(dirname "$VAULT_PASSWORD_FILE")" && pwd)"
        if [ "$PW_DIR" = "$VAULT_DIR" ]; then
            MOUNT_ARGS=(--mount "type=bind,source=$VAULT_DIR,target=/vault-dir")
            VAULT_PW_CONTAINER="/vault-dir/$(basename "$VAULT_PASSWORD_FILE")"
        else
            MOUNT_ARGS=(
                --mount "type=bind,source=$PW_DIR,target=/vault-pw-dir,readonly"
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

# shellcheck disable=SC2086
"$CONTAINER_RUNTIME" run --rm $TTY_FLAGS \
    "${MOUNT_ARGS[@]}" \
    -e "EDITOR=$CONTAINER_EDITOR" \
    "$ANSIBLE_IMAGE" \
    ansible-vault "$ACTION" "/vault-dir/$VAULT_NAME" --vault-password-file "$VAULT_PW_CONTAINER" \
    "${@:3}"
RUN_STATUS=$?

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
