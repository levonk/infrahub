#!/bin/sh
# Install context-mode once per user and attach it to each AI coding client
# available in the devbox environment. Every step is non-fatal: base-dev must
# still start when a client or network registry is unavailable.
set -u

log() {
    echo "🤖 Dev Base: $*"
}

warn() {
    echo "⚠️ Dev Base: $*"
}

if ! command -v pnpm >/dev/null 2>&1; then
    warn "pnpm not available, skipping context-mode setup"
    exit 0
fi

PNPM_HOME="${PNPM_HOME:-$HOME/.local/share/pnpm}"
export PNPM_HOME
PATH="$PNPM_HOME/bin:$PNPM_HOME:$PATH"
export PATH

if ! command -v context-mode >/dev/null 2>&1; then
    log "Installing context-mode via pnpm..."
    if ! pnpm install -g context-mode; then
        warn "context-mode install failed"
        exit 0
    fi
fi

if ! command -v context-mode >/dev/null 2>&1; then
    warn "context-mode command is unavailable after install"
    exit 0
fi

setup_agent() {
    agent_id="$1"
    client_bin="$2"

    if ! command -v "$client_bin" >/dev/null 2>&1; then
        log "Skipping context-mode for $agent_id ($client_bin not available)"
        return 0
    fi

    if context-mode setup --yes --agents "$agent_id" >"/tmp/context-mode-$agent_id.log" 2>&1; then
        log "✅ context-mode configured for $agent_id"
    else
        warn "context-mode setup failed for $agent_id — see /tmp/context-mode-$agent_id.log"
    fi
}

setup_agent opencode opencode
setup_agent gemini gemini
setup_agent qwen qwen
setup_agent copilot-cli copilot
setup_agent claude-code claude
