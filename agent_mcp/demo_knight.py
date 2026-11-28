"""End-to-end verification & sample pipeline:
Creates a 32x32 pixel-art Knight with a 4-frame idle breathing animation,
renders an 8x gridded Vision Feedback PNG, and exports a sprite sheet + .pxo file.
"""

from __future__ import annotations

import asyncio
import base64
from pathlib import Path

from bridge_client import PixeloramaBridgeClient


async def build_knight_demo(out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    client = PixeloramaBridgeClient()

    # Phase 1: Ping & Create Project
    pong = await client.call("ping")
    print("[Phase 1] Ping:", pong)

    proj = await client.call(
        "create_project",
        {"name": "knight_idle_32x32", "width": 32, "height": 32, "fps": 6.0},
    )
    print(f"[Phase 1] Project created: {proj['name']} ({proj['width']}x{proj['height']})")

    # Layers: 0 = legs (base), 1 = torso_head, 2 = plume_weapon
    await client.call("add_layer", {"name": "torso_head"})
    await client.call("add_layer", {"name": "plume_weapon"})

    # Phase 2: Draw Frame 0
    # Layer 0: Boots / Legs (stationary during breathing)
    await client.call("draw_rect", {"x": 12, "y": 23, "width": 3, "height": 5, "color": "#4E5869FF", "frame": 0, "layer": 0})
    await client.call("draw_rect", {"x": 17, "y": 23, "width": 3, "height": 5, "color": "#4E5869FF", "frame": 0, "layer": 0})
    await client.call("draw_rect", {"x": 11, "y": 27, "width": 4, "height": 2, "color": "#2E3440FF", "frame": 0, "layer": 0})
    await client.call("draw_rect", {"x": 17, "y": 27, "width": 4, "height": 2, "color": "#2E3440FF", "frame": 0, "layer": 0})

    # Layer 1: Armor torso + Helmet + Shield
    # Torso breastplate
    await client.call("draw_rect", {"x": 11, "y": 15, "width": 10, "height": 8, "color": "#9AA5B8FF", "frame": 0, "layer": 1})
    # Belt
    await client.call("draw_rect", {"x": 11, "y": 21, "width": 10, "height": 2, "color": "#7C4D2BFF", "frame": 0, "layer": 1})
    await client.call("draw_rect", {"x": 15, "y": 21, "width": 2, "height": 2, "color": "#EBCB6BFF", "frame": 0, "layer": 1})
    # Helmet
    await client.call("draw_rect", {"x": 12, "y": 7, "width": 8, "height": 8, "color": "#B8C4D8FF", "frame": 0, "layer": 1})
    # Visor slit
    await client.call("draw_rect", {"x": 13, "y": 10, "width": 6, "height": 2, "color": "#1A1E28FF", "frame": 0, "layer": 1})
    # Glowing eyes inside visor
    await client.call("draw_pixels", {"pixels": [[14, 10, "#7FE8FFFF"], [17, 10, "#7FE8FFFF"]], "frame": 0, "layer": 1})
    # Shield on left side
    await client.call("draw_rect", {"x": 7, "y": 16, "width": 4, "height": 7, "color": "#3B6EB5FF", "frame": 0, "layer": 1})
    await client.call("draw_rect", {"x": 8, "y": 17, "width": 2, "height": 5, "color": "#EBCB6BFF", "frame": 0, "layer": 1})

    # Layer 2: Red plume + Sword on right side
    await client.call("draw_rect", {"x": 14, "y": 4, "width": 4, "height": 3, "color": "#D93B48FF", "frame": 0, "layer": 2})
    await client.call("draw_pixels", {"pixels": [[13, 5, "#B82838FF"], [18, 5, "#FF6B74FF"]], "frame": 0, "layer": 2})
    # Sword blade + hilt
    await client.call("draw_line", {"x0": 22, "y0": 10, "x1": 22, "y1": 19, "color": "#DCE6F5FF", "frame": 0, "layer": 2})
    await client.call("draw_line", {"x0": 23, "y0": 10, "x1": 23, "y1": 19, "color": "#9AA5B8FF", "frame": 0, "layer": 2})
    await client.call("draw_rect", {"x": 21, "y": 19, "width": 4, "height": 1, "color": "#EBCB6BFF", "frame": 0, "layer": 2})
    await client.call("draw_rect", {"x": 22, "y": 20, "width": 2, "height": 3, "color": "#7C4D2BFF", "frame": 0, "layer": 2})

    # Test Undo / Redo safety
    await client.call("draw_pixels", {"pixels": [[0, 0, "#FF00FFFF"]], "frame": 0, "layer": 2})
    undo_res = await client.call("undo")
    assert undo_res["ok"], "Undo failed!"

    # Auto shading & outline on all 3 layers of Frame 0
    for layer_idx in (0, 1, 2):
        await client.call("auto_shading", {"light_dir": "top_left", "hue_shift": True, "frame": 0, "layer": layer_idx})
        await client.call("auto_outline", {"color": "#141013FF", "thickness": 1, "frame": 0, "layer": layer_idx})

    # Phase 2: Build 4-frame idle breathing animation
    # Frame 1: subtle inhale (torso + plume down 1px? actually exhale down 1px)
    await client.call("duplicate_frame", {"source_frame": 0, "insert_after": 0})
    await client.call("shift_cel", {"dx": 0, "dy": 1, "frame": 1, "layer": 1})
    await client.call("shift_cel", {"dx": 0, "dy": 1, "frame": 1, "layer": 2})

    # Frame 2: deeper exhale (plume trails 1px right)
    await client.call("duplicate_frame", {"source_frame": 1, "insert_after": 1})
    await client.call("shift_cel", {"dx": 1, "dy": 0, "frame": 2, "layer": 2})

    # Frame 3: return transition
    await client.call("duplicate_frame", {"source_frame": 0, "insert_after": 2})
    await client.call("shift_cel", {"dx": 0, "dy": 1, "frame": 3, "layer": 2})

    await client.call("add_animation_tag", {"name": "idle", "from_frame": 1, "to_frame": 4})
    info = await client.call("get_project_info")
    print(f"[Phase 2] Built animation: {info['frame_count']} frames, {info['layer_count']} layers, tags={len(info['tags'])}")

    # Phase 3: Vision Feedback Loop preview (8x + coordinate grid)
    preview_path = out_dir / "knight_preview_8x_grid.png"
    preview = await client.call(
        "render_canvas_preview",
        {
            "frame": 0,
            "scale": 8,
            "show_grid": True,
            "show_coords": True,
            "grid_step": 4,
            "output_path": str(preview_path),
        },
    )
    decoded = base64.b64decode(preview["image_base64"])
    assert decoded[:8] == b"\x89PNG\r\n\x1a\n", "Preview is not valid PNG!"
    print(
        f"[Phase 3] Vision preview: {preview['image_width']}x{preview['image_height']} "
        f"({len(decoded)} bytes) -> {preview_path}"
    )

    # Export spritesheet (1x and 4x) + native .pxo
    sheet_1x = out_dir / "knight_spritesheet_1x.png"
    sheet_4x = out_dir / "knight_spritesheet_4x.png"
    pxo_path = out_dir / "knight_idle_32x32.pxo"

    s1 = await client.call("export_spritesheet", {"output_path": str(sheet_1x), "orientation": "rows", "scale": 1})
    s4 = await client.call("export_spritesheet", {"output_path": str(sheet_4x), "orientation": "rows", "scale": 4})
    pxo = await client.call("save_pxo", {"output_path": str(pxo_path)})
    print(f"[Phase 3] Spritesheet 1x: {s1['sheet_width']}x{s1['sheet_height']} -> {sheet_1x}")
    print(f"[Phase 3] Spritesheet 4x: {s4['sheet_width']}x{s4['sheet_height']} -> {sheet_4x}")
    print(f"[Phase 3] Saved .pxo: {pxo}")


if __name__ == "__main__":
    asyncio.run(build_knight_demo(Path(__file__).resolve().parent / "output"))
