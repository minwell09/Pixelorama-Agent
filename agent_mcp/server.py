"""Pixelorama MCP Server (Phase 4).

Exposes Pixelorama's AgentBridge WebSocket JSON-RPC API as MCP tools and prompts,
including Vision Feedback PNG previews with coordinate grids.
"""

from __future__ import annotations

import base64
from typing import Any

from mcp.server.mcpserver import Image, MCPServer

from bridge_client import PixeloramaBridgeClient
from prompts import PIXEL_ART_SYSTEM_PROMPT

mcp = MCPServer("pixelorama-agent")
bridge = PixeloramaBridgeClient()


# ---------------------------------------------------------------------------
# Phase 1: Bridge & Project Lifecycle
# ---------------------------------------------------------------------------


@mcp.tool()
async def ping() -> dict[str, Any]:
    """Check connection to Pixelorama AgentBridge and return version info."""
    return await bridge.call("ping")


@mcp.tool()
async def get_project_info() -> dict[str, Any]:
    """Get active Pixelorama project metadata (dimensions, frames, layers, tags, fps)."""
    return await bridge.call("get_project_info")


@mcp.tool()
async def create_project(
    name: str = "agent_sprite",
    width: int = 32,
    height: int = 32,
    fill_color: str = "#00000000",
    fps: float = 8.0,
) -> dict[str, Any]:
    """Create and switch to a new Pixelorama project."""
    return await bridge.call(
        "create_project",
        {
            "name": name,
            "width": width,
            "height": height,
            "fill_color": fill_color,
            "fps": fps,
        },
    )


@mcp.tool()
async def undo() -> dict[str, Any]:
    """Undo the last action on the active Pixelorama project."""
    return await bridge.call("undo")


@mcp.tool()
async def redo() -> dict[str, Any]:
    """Redo the last undone action on the active Pixelorama project."""
    return await bridge.call("redo")


# ---------------------------------------------------------------------------
# Phase 2: Drawing & Animation Primitives
# ---------------------------------------------------------------------------


@mcp.tool()
async def draw_pixels(
    pixels: list[dict[str, Any] | list[Any]],
    color: str = "#FFFFFFFF",
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Draw an array of pixels safely with UndoRedo.

    Each item in `pixels` may be `{"x": 10, "y": 5, "color": "#FF0000FF"}`
    or `[10, 5, "#FF0000FF"]` (color optional; falls back to `color`).
    Use `#00000000` to erase pixels.
    """
    params: dict[str, Any] = {"pixels": pixels, "color": color}
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("draw_pixels", params)


@mcp.tool()
async def draw_ascii_art(
    palette: dict[str, str],
    rows: list[str],
    x_offset: int = 0,
    y_offset: int = 0,
    transparent_char: str = ".",
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Draw a pixel-art sprite from an ASCII character matrix (token-efficient & UndoRedo-safe).

    Example:
        palette={"#": "#141013FF", "R": "#D93B48FF", "W": "#FFFFFFFF"}
        rows=[
            "..###..",
            ".#RRR#.",
            ".#RWR#.",
            "..###..",
        ]
    Characters equal to `transparent_char` (default '.') or space ' ' are skipped unless present in `palette`.
    """
    params: dict[str, Any] = {
        "palette": palette,
        "rows": rows,
        "x_offset": x_offset,
        "y_offset": y_offset,
        "transparent_char": transparent_char,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("draw_ascii_art", params)


@mcp.tool()
async def execute_batch(
    operations: list[dict[str, Any]],
    frame: int | None = None,
    layer: int | None = None,
    action_name: str = "Agent Batch",
) -> dict[str, Any]:
    """Execute multiple drawing/editing operations in a single round-trip.

    When all operations are drawing ops on the same cel (`draw_pixels`, `draw_ascii_art`,
    `draw_rect`, `draw_line`, `draw_ellipse`, `flood_fill`, `clear_cel`, `shift_cel`,
    `auto_outline`, `auto_shading`), they are coalesced into ONE single UndoRedo action.

    Example `operations`:
        [
            {"method": "draw_rect", "params": {"x": 8, "y": 8, "width": 16, "height": 16, "color": "#4E89AEFF"}},
            {"method": "auto_shading", "params": {"light_dir": "top_left"}},
            {"method": "auto_outline", "params": {"color": "#141013FF"}},
        ]
    """
    params: dict[str, Any] = {"operations": operations, "action_name": action_name}
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("execute_batch", params)


@mcp.tool()
async def draw_rect(
    x: int,
    y: int,
    width: int,
    height: int,
    color: str = "#FFFFFFFF",
    filled: bool = True,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Draw a filled or outlined rectangle on a cel (UndoRedo-safe)."""
    params: dict[str, Any] = {
        "x": x,
        "y": y,
        "width": width,
        "height": height,
        "color": color,
        "filled": filled,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("draw_rect", params)


@mcp.tool()
async def draw_line(
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    color: str = "#FFFFFFFF",
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Draw a pixel-perfect Bresenham line between (x0, y0) and (x1, y1)."""
    params: dict[str, Any] = {
        "x0": x0,
        "y0": y0,
        "x1": x1,
        "y1": y1,
        "color": color,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("draw_line", params)


@mcp.tool()
async def draw_ellipse(
    cx: float,
    cy: float,
    rx: float,
    ry: float,
    color: str = "#FFFFFFFF",
    filled: bool = True,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Draw a filled or outlined ellipse centered at (cx, cy) with radii (rx, ry)."""
    params: dict[str, Any] = {
        "cx": cx,
        "cy": cy,
        "rx": rx,
        "ry": ry,
        "color": color,
        "filled": filled,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("draw_ellipse", params)


@mcp.tool()
async def flood_fill(
    x: int,
    y: int,
    color: str,
    tolerance: float = 0.01,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Flood-fill a contiguous region starting at (x, y) with `color`."""
    params: dict[str, Any] = {"x": x, "y": y, "color": color, "tolerance": tolerance}
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("flood_fill", params)


@mcp.tool()
async def clear_cel(frame: int | None = None, layer: int | None = None) -> dict[str, Any]:
    """Clear all pixels on a cel to transparent (UndoRedo-safe)."""
    params: dict[str, Any] = {}
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("clear_cel", params)


@mcp.tool()
async def shift_cel(
    dx: int,
    dy: int,
    wrap: bool = False,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Shift all pixels on a cel by (dx, dy) pixels."""
    params: dict[str, Any] = {"dx": dx, "dy": dy, "wrap": wrap}
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("shift_cel", params)


@mcp.tool()
async def auto_outline(
    color: str = "#141013FF",
    thickness: int = 1,
    diagonal: bool = False,
    inside: bool = False,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Generate a crisp pixel-art outline around opaque pixels on a cel."""
    params: dict[str, Any] = {
        "color": color,
        "thickness": thickness,
        "diagonal": diagonal,
        "inside": inside,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("auto_outline", params)


@mcp.tool()
async def auto_shading(
    light_dir: str = "top_left",
    highlight_strength: float = 0.22,
    shadow_strength: float = 0.28,
    hue_shift: bool = True,
    frame: int | None = None,
    layer: int | None = None,
) -> dict[str, Any]:
    """Apply directional pixel-art shading with optional hue shifting."""
    params: dict[str, Any] = {
        "light_dir": light_dir,
        "highlight_strength": highlight_strength,
        "shadow_strength": shadow_strength,
        "hue_shift": hue_shift,
    }
    if frame is not None:
        params["frame"] = frame
    if layer is not None:
        params["layer"] = layer
    return await bridge.call("auto_shading", params)


@mcp.tool()
async def add_layer(name: str, above_layer: int | None = None) -> dict[str, Any]:
    """Add a new pixel layer and select it."""
    params: dict[str, Any] = {"name": name}
    if above_layer is not None:
        params["above_layer"] = above_layer
    return await bridge.call("add_layer", params)


@mcp.tool()
async def set_layer_visibility(layer: int, visible: bool) -> dict[str, Any]:
    """Show or hide a layer by index."""
    return await bridge.call("set_layer_visibility", {"layer": layer, "visible": visible})


@mcp.tool()
async def select_cel(frame: int, layer: int) -> dict[str, Any]:
    """Select active frame and layer."""
    return await bridge.call("select_cel", {"frame": frame, "layer": layer})


@mcp.tool()
async def add_frame(after_frame: int | None = None, duration: float = 1.0) -> dict[str, Any]:
    """Add a new empty animation frame."""
    params: dict[str, Any] = {"duration": duration}
    if after_frame is not None:
        params["after_frame"] = after_frame
    return await bridge.call("add_frame", params)


@mcp.tool()
async def duplicate_frame(
    source_frame: int | None = None,
    insert_after: int | None = None,
) -> dict[str, Any]:
    """Duplicate an existing frame (all layers) for animation authoring."""
    params: dict[str, Any] = {}
    if source_frame is not None:
        params["source_frame"] = source_frame
    if insert_after is not None:
        params["insert_after"] = insert_after
    return await bridge.call("duplicate_frame", params)


@mcp.tool()
async def set_fps(fps: float) -> dict[str, Any]:
    """Set animation playback FPS."""
    return await bridge.call("set_fps", {"fps": fps})


@mcp.tool()
async def add_animation_tag(
    name: str,
    from_frame: int,
    to_frame: int,
    color: str = "#4CAF50FF",
) -> dict[str, Any]:
    """Add an animation tag spanning 1-based frames [from_frame..to_frame]."""
    return await bridge.call(
        "add_animation_tag",
        {
            "name": name,
            "from_frame": from_frame,
            "to_frame": to_frame,
            "color": color,
        },
    )


# ---------------------------------------------------------------------------
# Phase 3: Vision Feedback Loop & Export
# ---------------------------------------------------------------------------


@mcp.tool()
async def render_canvas_preview(
    frame: int | None = None,
    scale: int = 4,
    show_grid: bool = True,
    show_coords: bool = True,
    grid_step: int = 4,
    checkerboard: bool = True,
    output_path: str = "",
) -> Image:
    """Render an upscaled PNG preview with pixel grid and (x, y) coordinate labels for Vision Feedback.

    Defaults to `scale=4` for fast VLM iteration; pass `scale=8` for final high-detail inspection.
    """
    params: dict[str, Any] = {
        "scale": scale,
        "show_grid": show_grid,
        "show_coords": show_coords,
        "grid_step": grid_step,
        "checkerboard": checkerboard,
        "output_path": output_path,
    }
    if frame is not None:
        params["frame"] = frame
    res = await bridge.call("render_canvas_preview", params)
    png_bytes = base64.b64decode(res["image_base64"])
    return Image(data=png_bytes, format="png")


@mcp.tool()
async def export_frame_png(
    output_path: str,
    frame: int | None = None,
    scale: int = 1,
) -> dict[str, Any]:
    """Export a single blended frame to a PNG file."""
    params: dict[str, Any] = {"output_path": output_path, "scale": scale}
    if frame is not None:
        params["frame"] = frame
    return await bridge.call("export_frame_png", params)


@mcp.tool()
async def export_spritesheet(
    output_path: str,
    orientation: str = "rows",
    columns: int = 0,
    scale: int = 1,
) -> dict[str, Any]:
    """Export all frames of the current project as a sprite sheet PNG."""
    return await bridge.call(
        "export_spritesheet",
        {
            "output_path": output_path,
            "orientation": orientation,
            "columns": columns,
            "scale": scale,
        },
    )


@mcp.tool()
async def save_pxo(output_path: str) -> dict[str, Any]:
    """Save the active project as a native Pixelorama .pxo file."""
    return await bridge.call("save_pxo", {"output_path": output_path})


# ---------------------------------------------------------------------------
# Phase 4: Workflow Prompts
# ---------------------------------------------------------------------------


@mcp.prompt()
def pixel_art_workflow(request: str) -> str:
    """Generate a guided Vision Feedback Loop prompt for a pixel art request."""
    return f"{PIXEL_ART_SYSTEM_PROMPT}\n\nUser request:\n{request}"


def main() -> None:
    mcp.run()


if __name__ == "__main__":
    main()
