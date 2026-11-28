#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PORT="${PIXELORAMA_AGENT_PORT:-18765}"
HOST="${PIXELORAMA_AGENT_HOST:-127.0.0.1}"
LOG_FILE="/tmp/pixelorama_local_test.log"

export PIXELORAMA_AGENT_HOST="$HOST"
export PIXELORAMA_AGENT_PORT="$PORT"
export PIXELORAMA_WS_URL="ws://${HOST}:${PORT}"

echo "==> [1/5] Syncing Python MCP environment..."
cd "$SCRIPT_DIR"
uv sync --quiet
uv run which pixelorama-mcp >/dev/null

echo "==> [2/5] Starting Pixelorama headless on ws://${HOST}:${PORT}..."
./start_pixelorama_agent.sh headless > "$LOG_FILE" 2>&1 &
PID=$!
cleanup() {
  kill "$PID" 2>/dev/null || true
}
trap cleanup EXIT

READY=0
for i in $(seq 1 30); do
  if (echo > "/dev/tcp/${HOST}/${PORT}") 2>/dev/null; then
    echo "    Bridge ready in ${i}s"
    READY=1
    break
  fi
  sleep 1
done

if [[ "$READY" -ne 1 ]]; then
  echo "ERROR: AgentBridge did not start on ${HOST}:${PORT}. Log:"
  cat "$LOG_FILE"
  exit 1
fi

echo "==> [3/5] Running Knight 32x32 4-frame E2E demo..."
uv run python demo_knight.py

echo "==> [4/5] Verifying MCP server tools & prompts..."
uv run python -c "
import asyncio, server
tools = asyncio.run(server.mcp.list_tools())
prompts = asyncio.run(server.mcp.list_prompts())
assert len(tools) >= 25, f'Expected >=25 tools, got {len(tools)}'
assert len(prompts) >= 1, f'Expected >=1 prompt, got {len(prompts)}'
print(f'    OK: {len(tools)} MCP tools, {len(prompts)} prompt(s)')
"

echo "==> [5/5] Checking generated outputs..."
for f in knight_preview_8x_grid.png knight_spritesheet_1x.png knight_spritesheet_4x.png knight_idle_32x32.pxo; do
  if [[ ! -s "$SCRIPT_DIR/output/$f" ]]; then
    echo "ERROR: Missing or empty output file: $SCRIPT_DIR/output/$f"
    exit 1
  fi
done
ls -lh "$SCRIPT_DIR/output/"

echo "==> ALL LOCAL TESTS PASSED!"
