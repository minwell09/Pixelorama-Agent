# Pixelorama AI Agent Bridge & MCP Server

Control **Pixelorama** programmatically from any LLM / VLM agent using **JSON-RPC 2.0 over WebSocket** and the **Model Context Protocol (MCP)**, complete with an automated **Vision Feedback Loop** (upscaled PNG previews with pixel grid & `(x, y)` coordinate axes).

## Architecture Overview

```text
[AI Agent / LLM / VLM (Claude, Gemini, Cursor, etc.)]
        │  MCP (stdio)
        ▼
[Python MCP Server (agent_mcp/server.py)]
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:18765)
        ▼
[AgentBridge.gd (Godot Autoload inside Pixelorama)]
        │  UndoRedo-safe Core API
        ▼
[Pixelorama Core (Global.current_project -> Frame -> PixelCel -> Image)]
        │  Real-time canvas updates + 8x Gridded Base64 PNG Preview
        ▼
[Vision Feedback Loop] ──► Agent inspects sprite & refines pixels
```

## Prerequisites

1. **Godot Engine 4.7.1+** (Standard / GDScript edition — **strictly required**)
   - Pixelorama relies on `FoldableContainer` (introduced in Godot 4.5+) and Godot 4.7 project features; older Godot versions (e.g., 4.3/4.4) will fail with parse errors.
   - Download from [Godot Engine Releases](https://github.com/godotengine/godot-builds/releases/tag/4.7.1-stable) and ensure `godot` is in your `PATH` (or set `GODOT_BIN`).
2. **Python 3.10+** and **[uv](https://docs.astral.sh/uv/)** (recommended) or `pip`.

## Quick Start

### 1. Clone the Repository

```bash
git clone https://github.com/minwell09/Pixelorama-Agent.git
cd Pixelorama-Agent
```

### 2. Import Resources & Launch Pixelorama

On first run, import Godot resources once (optional if opening in the Godot editor):

```bash
godot --headless --import --quit-after 5
```

Then start Pixelorama with the `AgentBridge` WebSocket server enabled:

- **GUI mode** (recommended on your personal machine so you can watch the AI draw live!):
  ```bash
  # Linux / macOS
  ./agent_mcp/start_pixelorama_agent.sh gui

  # Or directly on any OS (Windows / macOS / Linux):
  godot --path .
  ```
- **Headless mode** (for servers / CI / automated batch generation):
  ```bash
  ./agent_mcp/start_pixelorama_agent.sh headless
  # Or:
  godot --headless --path .
  ```

When ready, Pixelorama prints:
```text
[AgentBridge] Listening on ws://127.0.0.1:18765
```

### Built-in Interactive Terminal (`Agent Terminal`)

In GUI mode, Pixelorama automatically mounts a **real interactive PTY terminal** (`Agent Terminal` dockable panel, also accessible via **Window → Panels → Agent Terminal**, with a **Pop Out** button to open a `900×540` floating window):

- **Full Interactive PTY + VT100 Emulation:** Powered by `agent_mcp/pty_bridge.py` (`pty` + `pyte`), supporting interactive CLI/TUI apps such as **`agy`**, `claude`, `bash`, `zsh`, `vim`, `htop`, etc.
- **Full Keyboard & Resize Support:** Click the terminal to type directly (Pixelorama canvas hotkeys are automatically paused while focused). Supports arrow keys, Tab, Backspace, Ctrl+C/D/Z/L, Ctrl+Shift+V (paste), Ctrl+Shift+C (copy), and automatic `TIOCSWINSZ` resizing.
- **Quick Actions:** One-click **Run agy**, **Knight Demo**, **Restart**, and **Pop Out / Dock Back** buttons in the toolbar.

### 3. Install Python MCP Server Dependencies

```bash
cd agent_mcp
uv sync
```

### 4. Run the End-to-End Demo (32×32 Animated Knight)

With Pixelorama running in another terminal, run:

```bash
cd agent_mcp
uv run python demo_knight.py
```

This creates a `32x32` Knight project with 3 layers, applies hue-shifted shading and pixel-art outlines, builds a 4-frame breathing idle animation, verifies Undo/Redo, and writes outputs to `agent_mcp/output/`:
- `knight_preview_8x_grid.png` — 8× upscaled Vision Feedback preview with coordinate grid
- `knight_spritesheet_1x.png` & `knight_spritesheet_4x.png` — 4-frame horizontal sprite sheets
- `knight_idle_32x32.pxo` — native Pixelorama project file

## Connecting an MCP Client (Claude Desktop, Cursor, Antigravity, etc.)

Add the following entry to your MCP client configuration (replace `/ABSOLUTE/PATH/TO/Pixelorama-Agent` with your local path):

```json
{
  "mcpServers": {
    "pixelorama-agent": {
      "command": "uv",
      "args": [
        "--directory",
        "/ABSOLUTE/PATH/TO/Pixelorama-Agent/agent_mcp",
        "run",
        "python",
        "server.py"
      ],
      "env": {
        "PIXELORAMA_WS_URL": "ws://127.0.0.1:18765"
      }
    }
  }
}
```

Start Pixelorama first (GUI or headless), then prompt your AI assistant, for example:
> *"Use Pixelorama to create a 32x32 knight character with a 4-frame breathing idle animation. Inspect your work with `render_canvas_preview` after blocking out the silhouette, fix any flaws, apply shading and outline, and export a sprite sheet."*

## Available MCP Tools (45 Tools + 2 Prompts)

### Phase 1 — Bridge, Project I/O & Inspection
| Tool | Description |
|---|---|
| `ping` | Verify connection to `AgentBridge` and return Pixelorama/Godot version info |
| `get_project_info` | Inspect canvas dimensions, FPS, layers (incl. opacity, blend mode, lock, clipping mask), frames, and animation tags |
| `create_project` | Create and switch to a new Pixelorama project (`name`, `width`, `height`, `fill_color`, `fps`) |
| `open_pxo` | Open an existing native `.pxo` project file and switch to it |
| `import_image_to_cel` | Load an external PNG/JPG/WebP image onto a cel (optionally resizing canvas) |
| `get_cel_pixels` | Read exact pixel coordinates/hex colors, bounding box, and color counts of a cel or region |
| `get_project_palette` | Extract unique palette colors and pixel frequencies from a blended frame |
| `undo` / `redo` | Step backward/forward in Pixelorama's native `UndoRedo` stack |

### Phase 2 — Drawing, Transforms, Color & Animation (UndoRedo-safe)
| Tool | Description |
|---|---|
| `draw_pixels` | Batch-draw pixels (`[{"x": 10, "y": 5, "color": "#FF0000FF"}]` or `[[10, 5, "#FF0000FF"]]`) |
| `draw_ascii_art` | Draw a sprite from an ASCII character matrix (`palette` + `rows`) — token-efficient & alignment-safe |
| `execute_batch` | Run multiple drawing/transform operations in one round-trip, coalesced into a single `UndoRedo` step |
| `draw_rect` / `draw_line` / `draw_ellipse` | Geometric pixel-art primitives |
| `dither_rect` | Pixel-art dithering (`checker`, `bayer2`, `bayer4`, `horizontal`, `vertical`) |
| `flood_fill` | 4-connected BFS flood fill with color tolerance |
| `clear_cel` / `copy_cel` | Clear a cel or copy/alpha-blend pixels between any two `(frame, layer)` cels |
| `shift_cel` / `flip_cel` / `rotate_cel` | Shift `(dx, dy)`, mirror horizontally/vertically, or lossless 90°/180°/270° rotate |
| `replace_color` / `adjust_cel_hsv` | Palette swap (single cel or all frames) and HSV color grading |
| `auto_outline` / `auto_shading` | Crisp pixel-art outline and directional hue-shifted shading |
| `add_layer` / `update_layer` / `set_layer_visibility` | Add layers and control name, visibility, opacity, blend mode (`multiply`, `add`, `screen`, etc.), lock, clipping mask |
| `move_layer` / `merge_layers` / `delete_layer` | Reorder, flatten/merge, and delete layers |
| `select_cel` | Switch active `(frame, layer)` |
| `add_frame` / `duplicate_frame` / `delete_frame` | Full timeline frame lifecycle |
| `set_fps` / `set_frame_duration` / `add_animation_tag` | Configure FPS, per-frame hold/smear duration multipliers, and named animation tags |

### Phase 3 — Vision Feedback & Godot 4 Export Pipeline
| Tool | Description |
|---|---|
| `render_canvas_preview` | Return an upscaled PNG (default `scale=4` for fast VLM loops; `scale=8` for final polish) with checkerboard, pixel grid, and `(x, y)` coordinate labels |
| `export_frame_png` | Export a single blended frame as PNG |
| `export_spritesheet` | Export all frames as a horizontal, vertical, or grid sprite sheet PNG |
| `export_godot_spriteframes` | Export spritesheet PNG + JSON atlas metadata + ready-to-use Godot 4 `SpriteFrames` `.tres` resource |
| `export_tileset_metadata` | Export a tileset PNG + JSON occupied-tile atlas coordinates for Godot 4 `TileMapLayer` |
| `save_pxo` | Save the active project as a native `.pxo` file |

### Phase 4 — Workflow Prompts
- `pixel_art_workflow(request)` — Senior Pixel Artist iterative **Plan → Block Out → Vision Inspect → Refine → Shade/Dither/Outline → Animate → Export** loop.
- `godot_asset_workflow(request)` — Production **Godot 4 2D Asset Pipeline** prompt (tile alignment, foot anchors, animation state tags, `.tres` `SpriteFrames` / TileSet deliverables).

## Environment Variables

| Variable | Default | Where | Description |
|---|---|---|---|
| `PIXELORAMA_AGENT_HOST` | `127.0.0.1` | Pixelorama | WebSocket bind address |
| `PIXELORAMA_AGENT_PORT` | `18765` | Pixelorama | WebSocket listen port |
| `PIXELORAMA_AGENT_DISABLE` | `0` | Pixelorama | Set to `1` to disable `AgentBridge` on startup |
| `PIXELORAMA_WS_URL` | `ws://127.0.0.1:18765` | Python MCP | WebSocket URL used by `server.py` and `demo_knight.py` |
| `GODOT_BIN` | auto-detected | Launcher script | Custom path to Godot 4.7+ binary |
