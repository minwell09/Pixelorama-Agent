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
    echo "Error: Godot 4.7.1+ binary not found. Set GODOT_BIN=/path/to/godot or add godot to PATH." >&2
    exit 1
  fi
fi

export PIXELORAMA_AGENT_HOST="${PIXELORAMA_AGENT_HOST:-127.0.0.1}"
export PIXELORAMA_AGENT_PORT="${PIXELORAMA_AGENT_PORT:-18765}"
export PIXELORAMA_WS_URL="${PIXELORAMA_WS_URL:-ws://${PIXELORAMA_AGENT_HOST}:${PIXELORAMA_AGENT_PORT}}"
export PIXELORAMA_AGENT_SKIP_RESTORE="${PIXELORAMA_AGENT_SKIP_RESTORE:-1}"

if [[ ! -d "$PROJECT_DIR/.godot" ]]; then
  echo "[Pixelorama-Agent] First run detected, importing project resources..."
  "$GODOT_BIN" --headless --path "$PROJECT_DIR" --editor --quit || \
    "$GODOT_BIN" --headless --path "$PROJECT_DIR" --import
fi

if [[ "$MODE" == "headless" ]]; then
  exec "$GODOT_BIN" --headless --path "$PROJECT_DIR"
else
  exec "$GODOT_BIN" --path "$PROJECT_DIR"
fi
