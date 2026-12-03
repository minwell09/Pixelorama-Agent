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

echo "==> [3/5] Running Knight 32x32 4-frame E2E demo + Senior Godot Pipeline tests..."
uv run python demo_knight.py
uv run python -c "
import asyncio, json, pathlib
from bridge_client import PixeloramaBridgeClient

async def verify_senior_tools():
    c = PixeloramaBridgeClient()
    out_dir = pathlib.Path('output/godot_export_test').resolve()

    # 1. Batch + ASCII + Dither + Transforms + Color tools
    await c.call('create_project', {'name': 'senior_godot_test', 'width': 32, 'height': 32, 'fps': 10.0})
    res_batch = await c.call('execute_batch', {
        'action_name': 'Senior Batch',
        'operations': [
            {
                'method': 'dither_rect',
                'params': {'x': 0, 'y': 0, 'width': 16, 'height': 16, 'color_a': '#3A506BFF', 'color_b': '#1C2541FF', 'pattern': 'bayer2'},
            },
            {
                'method': 'draw_ascii_art',
                'params': {
                    'x_offset': 4,
                    'y_offset': 4,
                    'palette': {'R': '#E03C4BFF', 'H': '#FF9AA2FF'},
                    'rows': [
                        '.RR..RR.',
                        'RHRRRHRR',
                        'RRRRRRRR',
                        '.RRRRRR.',
                        '..RRRR..',
                        '...RR...',
                    ],
                },
            },
            {'method': 'auto_shading', 'params': {'light_dir': 'top_left'}},
            {'method': 'auto_outline', 'params': {'color': '#141013FF'}},
        ],
    })
    assert res_batch.get('ok') and res_batch.get('single_undo') is True and res_batch.get('count') == 4, res_batch

    # 2. Pixel & Palette Inspection
    pix = await c.call('get_cel_pixels', {'x': 0, 'y': 0, 'width': 16, 'height': 16})
    assert pix.get('ok') and pix['pixel_count'] > 0 and pix['bounding_box'], pix
    pal = await c.call('get_project_palette', {})
    assert pal.get('ok') and pal['unique_color_count'] >= 3, pal

    # 3. Transforms & Color Grading
    assert (await c.call('flip_cel', {'horizontal': True})).get('ok')
    assert (await c.call('rotate_cel', {'angle': 90})).get('ok')
    rep = await c.call('replace_color', {'from_color': '#141013FF', 'to_color': '#1F1B2EFF'})
    assert rep.get('ok') and rep.get('replaced_pixels', 0) > 0, rep
    hsv = await c.call('adjust_cel_hsv', {'hue_shift': 15.0, 'saturation_delta': 0.05})
    assert hsv.get('ok') and hsv.get('adjusted_pixels', 0) > 0, hsv

    # 4. Advanced Layer & Frame Management
    l1 = await c.call('add_layer', {'name': 'fx_glow'})
    assert l1.get('ok')
    upd = await c.call('update_layer', {'layer': 1, 'opacity': 0.65, 'blend_mode': 'add', 'name': 'fx_add'})
    assert upd.get('ok') and upd['blend_mode'] == 'add' and abs(upd['opacity'] - 0.65) < 0.01, upd
    assert (await c.call('copy_cel', {'src_frame': 0, 'src_layer': 0, 'dst_frame': 0, 'dst_layer': 1})).get('ok')
    assert (await c.call('move_layer', {'layer': 1, 'direction': 'down'})).get('ok')
    l2 = await c.call('add_layer', {'name': 'temp_layer'})
    assert l2.get('ok')
    assert (await c.call('delete_layer', {'layer': l2['layer_index']})).get('ok')
    assert (await c.call('merge_layers', {'layers': [0, 1], 'name': 'merged_body'})).get('ok')

    # Frames & Timing
    assert (await c.call('duplicate_frame', {'source_frame': 0})).get('ok')
    assert (await c.call('duplicate_frame', {'source_frame': 1})).get('ok')
    dur = await c.call('set_frame_duration', {'frame': 1, 'duration': 1.5})
    assert dur.get('ok') and abs(dur['duration'] - 1.5) < 0.01, dur
    assert (await c.call('delete_frame', {'frame': 2})).get('ok')
    assert (await c.call('add_animation_tag', {'name': 'idle', 'from_frame': 1, 'to_frame': 2})).get('ok')

    # 5. Godot 4 Direct Export (SpriteFrames .tres + JSON + PNG) & TileSet Metadata
    sf = await c.call('export_godot_spriteframes', {
        'output_dir': str(out_dir),
        'resource_name': 'hero_test',
        'res_path_prefix': 'res://assets/sprites',
    })
    assert sf.get('ok') and pathlib.Path(sf['tres_path']).exists(), sf
    tres_text = pathlib.Path(sf['tres_path']).read_text(encoding='utf-8')
    assert '[gd_resource type=\"SpriteFrames\"' in tres_text and '&\"idle\"' in tres_text and '1.500' in tres_text, tres_text
    meta = json.loads(pathlib.Path(sf['json_path']).read_text(encoding='utf-8'))
    assert meta['frame_count'] == 2 and len(meta['animations']) == 1, meta

    ts = await c.call('export_tileset_metadata', {
        'output_dir': str(out_dir),
        'tile_width': 16,
        'tile_height': 16,
        'resource_name': 'hero_tiles',
    })
    assert ts.get('ok') and ts['occupied_tile_count'] >= 1 and pathlib.Path(ts['json_path']).exists(), ts

    # 6. Open existing .pxo & import external PNG onto cel
    pxo_path = str(pathlib.Path('output/knight_idle_32x32.pxo').resolve())
    opened = await c.call('open_pxo', {'path': pxo_path})
    assert opened.get('ok') and opened['frame_count'] == 4, opened
    imp = await c.call('import_image_to_cel', {'path': sf['spritesheet_path'], 'frame': 0, 'layer': 0})
    assert imp.get('ok') and imp['imported_pixels'] > 0, imp

    prev = await c.call('render_canvas_preview', {})
    assert prev.get('scale') == 4, f'Expected default scale=4, got {prev.get(\"scale\")}'
    print(f'    OK: Senior Godot pipeline verified (18 new tools, .tres SpriteFrames, tileset JSON, open_pxo, import PNG)')

asyncio.run(verify_senior_tools())
"

echo "==> [4/5] Verifying MCP server tools & prompts..."
uv run python -c "
import asyncio, server
tools = asyncio.run(server.mcp.list_tools())
prompts = asyncio.run(server.mcp.list_prompts())
names = [t.name for t in tools]
assert len(tools) >= 45, f'Expected >=45 tools, got {len(tools)}'
for req in ('open_pxo', 'import_image_to_cel', 'get_cel_pixels', 'get_project_palette', 'update_layer', 'export_godot_spriteframes', 'export_tileset_metadata'):
    assert req in names, f'Missing MCP tool: {req}'
assert len(prompts) >= 2, f'Expected >=2 prompts, got {len(prompts)}'
print(f'    OK: {len(tools)} MCP tools, {len(prompts)} prompts')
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
