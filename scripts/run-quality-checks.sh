#!/usr/bin/env bash
# Shared quality gate: runs the repo's full lint + test pipeline.
# Entry point for CI, hooks, and manual runs — delegates to `just quality`
# (which runs ansible-lint, powershell lint, magic-number lint, and tests).
set -euo pipefail

cd "$(dirname "$0")/.."

# Ensure nix/devbox are on PATH before invoking just.
if [ -f scripts/ensure-env.sh ]; then
  # shellcheck source=scripts/ensure-env.sh
  source scripts/ensure-env.sh
fi

exec just quality
