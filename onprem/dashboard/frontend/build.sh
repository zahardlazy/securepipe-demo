#!/usr/bin/env bash
# Build the Flow Monitor UI into frontend/dist (served by the collector at /).
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")"
command -v node >/dev/null || { echo "ERROR: node not found in ~/.local/bin" >&2; exit 1; }
npm ci --no-audit --no-fund --loglevel=error </dev/null
npm run build </dev/null
