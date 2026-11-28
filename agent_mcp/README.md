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

## Available MCP Tools (27 Tools + 1 Prompt)

### Phase 1 — Bridge & Project Lifecycle
| Tool | Description |
|---|---|
| `ping` | Verify connection to `AgentBridge` and return Pixelorama/Godot version info |
| `get_project_info` | Inspect canvas dimensions, FPS, layers, frames, and animation tags |
| `create_project` | Create and switch to a new Pixelorama project (`name`, `width`, `height`, `fill_color`, `fps`) |
| `undo` / `redo` | Step backward/forward in Pixelorama's native `UndoRedo` stack |

### Phase 2 — Drawing & Animation Primitives (UndoRedo-safe)
| Tool | Description |
|---|---|
| `draw_pixels` | Batch-draw pixels (`[{"x": 10, "y": 5, "color": "#FF0000FF"}]` or `[[10, 5, "#FF0000FF"]]`) |
| `draw_ascii_art` | Draw a sprite from an ASCII character matrix (`palette` + `rows`) — token-efficient & alignment-safe |
| `execute_batch` | Run multiple drawing/editing operations in one round-trip, coalesced into a single `UndoRedo` step |
| `draw_rect` | Draw filled or outlined rectangle |
| `draw_line` | Draw pixel-perfect Bresenham line |
| `draw_ellipse` | Draw filled or outlined ellipse |
| `flood_fill` | 4-connected BFS flood fill with color tolerance |
| `clear_cel` | Clear a cel to transparent |
| `shift_cel` | Shift pixels by `(dx, dy)` with optional wraparound |
| `auto_outline` | Add crisp pixel-art outline (`color`, `thickness`, `diagonal`, `inside`) |
| `auto_shading` | Directional pixel-art shading (`light_dir`, `highlight_strength`, `shadow_strength`, `hue_shift`) |
| `add_layer` / `set_layer_visibility` | Add pixel layers and toggle visibility |
| `select_cel` | Switch active `(frame, layer)` |
| `add_frame` / `duplicate_frame` | Add empty frames or clone existing frames for animation |
| `set_fps` / `add_animation_tag` | Configure playback FPS and animation tags |

### Phase 3 — Vision Feedback & Export
| Tool | Description |
|---|---|
| `render_canvas_preview` | Return an upscaled PNG (default `scale=4` for fast VLM loops; use `scale=8` for final polish) with checkerboard, pixel grid, and `(x, y)` coordinate labels |
| `export_frame_png` | Export a single blended frame as PNG |
| `export_spritesheet` | Export all frames as a horizontal, vertical, or grid sprite sheet PNG |
| `save_pxo` | Save the active project as a native `.pxo` file |

### Phase 4 — Workflow Prompt
- `pixel_art_workflow(request)` — Built-in MCP prompt guiding the LLM through the iterative **Plan → Block Out → Vision Inspect → Refine → Shade & Outline → Animate → Export** loop.

## Environment Variables

| Variable | Default | Where | Description |
|---|---|---|---|
| `PIXELORAMA_AGENT_HOST` | `127.0.0.1` | Pixelorama | WebSocket bind address |
| `PIXELORAMA_AGENT_PORT` | `18765` | Pixelorama | WebSocket listen port |
| `PIXELORAMA_AGENT_DISABLE` | `0` | Pixelorama | Set to `1` to disable `AgentBridge` on startup |
| `PIXELORAMA_WS_URL` | `ws://127.0.0.1:18765` | Python MCP | WebSocket URL used by `server.py` and `demo_knight.py` |
| `GODOT_BIN` | auto-detected | Launcher script | Custom path to Godot 4.7+ binary |
