#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MODE="${1:-gui}"

if [[ -z "${GODOT_BIN:-}" ]]; then
  if command -v godot >/dev/null 2>&1; then
    GODOT_BIN="$(command -v godot)"
  elif command -v godot4 >/dev/null 2>&1; then
    GODOT_BIN="$(command -v godot4)"
  elif [[ -x "$HOME/.local/bin/godot" ]]; then
    GODOT_BIN="$HOME/.local/bin/godot"
  else
    echo "Error: Godot 4.7+ binary not found. Set GODOT_BIN=/path/to/godot or add godot to PATH." >&2
    exit 1
  fi
fi

export PIXELORAMA_AGENT_HOST="${PIXELORAMA_AGENT_HOST:-127.0.0.1}"
export PIXELORAMA_AGENT_PORT="${PIXELORAMA_AGENT_PORT:-8765}"

if [[ "$MODE" == "headless" ]]; then
  exec "$GODOT_BIN" --headless --path "$PROJECT_DIR"
else
  exec "$GODOT_BIN" --path "$PROJECT_DIR"
fi
