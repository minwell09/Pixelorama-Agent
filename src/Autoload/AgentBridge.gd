extends Node

## AgentBridge Autoload for Pixelorama
## Exposes a JSON-RPC 2.0 WebSocket server (default ws://127.0.0.1:18765)
## enabling AI Agents / MCP servers to control Pixelorama safely with UndoRedo,
## drawing & animation primitives, vision feedback previews, and sprite sheet export.

signal rpc_logged(direction: String, summary: String)
signal peer_count_changed(count: int)

const DEFAULT_HOST := "127.0.0.1"
const DEFAULT_PORT := 18765
const TERMINAL_PANEL_SCRIPT := preload("res://src/UI/AgentTerminal/AgentTerminalPanel.gd")

# 3x5 bitmap font glyphs for coordinate labels (0-9)
const FONT_3X5 := {
	"0": [0b111, 0b101, 0b101, 0b101, 0b111],
	"1": [0b010, 0b110, 0b010, 0b010, 0b111],
	"2": [0b111, 0b001, 0b111, 0b100, 0b111],
	"3": [0b111, 0b001, 0b111, 0b001, 0b111],
	"4": [0b101, 0b101, 0b111, 0b001, 0b001],
	"5": [0b111, 0b100, 0b111, 0b001, 0b111],
	"6": [0b111, 0b100, 0b111, 0b101, 0b111],
	"7": [0b111, 0b001, 0b001, 0b010, 0b010],
	"8": [0b111, 0b101, 0b111, 0b101, 0b111],
	"9": [0b111, 0b101, 0b111, 0b001, 0b111],
}

var _tcp_server := TCPServer.new()
var _peers: Array[WebSocketPeer] = []
var _host := DEFAULT_HOST
var _port := DEFAULT_PORT
var _listening := false


func _ready() -> void:
	if OS.has_environment("PIXELORAMA_AGENT_DISABLE"):
		if OS.get_environment("PIXELORAMA_AGENT_DISABLE") == "1":
			return
	if OS.has_environment("PIXELORAMA_AGENT_HOST"):
		var env_host := OS.get_environment("PIXELORAMA_AGENT_HOST").strip_edges()
		if not env_host.is_empty():
			_host = env_host
	if OS.has_environment("PIXELORAMA_AGENT_PORT"):
		var env_port := OS.get_environment("PIXELORAMA_AGENT_PORT").to_int()
		if env_port > 0 and env_port < 65536:
			_port = env_port

	var err := _tcp_server.listen(_port, _host)
	if err == OK:
		_listening = true
		print("[AgentBridge] Listening on ws://%s:%d" % [_host, _port])
	else:
		push_error("[AgentBridge] Failed to listen on %s:%d (err=%d)" % [_host, _port, err])

	if DisplayServer.get_name() != "headless":
		Global.pixelorama_opened.connect(_mount_terminal_panel, CONNECT_ONE_SHOT)


func _mount_terminal_panel() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if not is_instance_valid(Global.control):
		return
	var panel: Control = TERMINAL_PANEL_SCRIPT.new()
	ExtensionsApi.panel.add_node_as_tab(panel)


func is_listening() -> bool:
	return _listening


func get_host() -> String:
	return _host


func get_port() -> int:
	return _port


func get_peer_count() -> int:
	return _peers.size()


func execute_local_rpc(method: String, params: Dictionary) -> Dictionary:
	return _dispatch(method, params)


func _exit_tree() -> void:
	for peer in _peers:
		peer.close()
	_peers.clear()
	if _listening:
		_tcp_server.stop()
		_listening = false


func _process(_delta: float) -> void:
	if not _listening:
		return

	while _tcp_server.is_connection_available():
		var conn := _tcp_server.take_connection()
		if conn != null:
			var ws := WebSocketPeer.new()
			ws.outbound_buffer_size = 16 * 1024 * 1024
			ws.inbound_buffer_size = 16 * 1024 * 1024
			var err := ws.accept_stream(conn)
			if err == OK:
				_peers.append(ws)
				peer_count_changed.emit(_peers.size())
			else:
				push_error("[AgentBridge] WebSocket accept_stream failed: %d" % err)

	var i := _peers.size() - 1
	while i >= 0:
		var peer := _peers[i]
		peer.poll()
		var state := peer.get_ready_state()
		if state == WebSocketPeer.STATE_OPEN:
			while peer.get_available_packet_count() > 0:
				var raw := peer.get_packet().get_string_from_utf8()
				_handle_message(peer, raw)
		elif state == WebSocketPeer.STATE_CLOSED:
			_peers.remove_at(i)
			peer_count_changed.emit(_peers.size())
		i -= 1


func _handle_message(peer: WebSocketPeer, raw_text: String) -> void:
	var parsed: Variant = JSON.parse_string(raw_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		_send_error(peer, null, -32700, "Parse error: expected JSON object")
		return

	var req: Dictionary = parsed
	var req_id: Variant = req.get("id", null)
	var method: String = str(req.get("method", ""))
	var params: Dictionary = {}
	if req.has("params") and typeof(req["params"]) == TYPE_DICTIONARY:
		params = req["params"]

	if method.is_empty():
		_send_error(peer, req_id, -32600, "Invalid Request: missing method")
		return

	rpc_logged.emit("IN", "%s(%s)" % [method, JSON.stringify(params)])
	var response := _dispatch(method, params)
	if response.has("_error"):
		var err_msg := str(response["_error"])
		rpc_logged.emit("ERR", "%s -> %s" % [method, err_msg])
		_send_error(peer, req_id, int(response.get("_code", -32000)), err_msg)
	else:
		var log_res := response.duplicate()
		if log_res.has("image_base64"):
			log_res["image_base64"] = "<%d chars>" % str(log_res["image_base64"]).length()
		rpc_logged.emit("OUT", "%s -> %s" % [method, JSON.stringify(log_res)])
		_send_result(peer, req_id, response)


func _send_result(peer: WebSocketPeer, req_id: Variant, result: Variant) -> void:
	var payload := {
		"jsonrpc": "2.0",
		"id": req_id,
		"result": result,
	}
	peer.send_text(JSON.stringify(payload))


func _send_error(peer: WebSocketPeer, req_id: Variant, code: int, message: String) -> void:
	var payload := {
		"jsonrpc": "2.0",
		"id": req_id,
		"error": {
			"code": code,
			"message": message,
		},
	}
	peer.send_text(JSON.stringify(payload))


func _err(message: String, code := -32000) -> Dictionary:
	return {"_error": message, "_code": code}


func _dispatch(method: String, params: Dictionary) -> Dictionary:
	match method:
		# Phase 1: Bridge & Project lifecycle
		"ping":
			return _cmd_ping()
		"get_project_info":
			return _cmd_get_project_info()
		"create_project":
			return _cmd_create_project(params)
		"open_pxo":
			return _cmd_open_pxo(params)
		"import_image_to_cel":
			return _cmd_import_image_to_cel(params)
		"get_cel_pixels":
			return _cmd_get_cel_pixels(params)
		"get_project_palette":
			return _cmd_get_project_palette(params)
		"undo":
			return _cmd_undo()
		"redo":
			return _cmd_redo()

		# Phase 2: Drawing, Transform & Animation primitives
		"draw_pixels":
			return _cmd_draw_pixels(params)
		"draw_ascii_art":
			return _cmd_draw_ascii_art(params)
		"draw_rect":
			return _cmd_draw_rect(params)
		"draw_line":
			return _cmd_draw_line(params)
		"draw_ellipse":
			return _cmd_draw_ellipse(params)
		"flood_fill":
			return _cmd_flood_fill(params)
		"clear_cel":
			return _cmd_clear_cel(params)
		"shift_cel":
			return _cmd_shift_cel(params)
		"flip_cel":
			return _cmd_flip_cel(params)
		"rotate_cel":
			return _cmd_rotate_cel(params)
		"replace_color":
			return _cmd_replace_color(params)
		"adjust_cel_hsv":
			return _cmd_adjust_cel_hsv(params)
		"dither_rect":
			return _cmd_dither_rect(params)
		"copy_cel":
			return _cmd_copy_cel(params)
		"auto_outline":
			return _cmd_auto_outline(params)
		"auto_shading":
			return _cmd_auto_shading(params)
		"execute_batch":
			return _cmd_execute_batch(params)
		"add_layer":
			return _cmd_add_layer(params)
		"update_layer":
			return _cmd_update_layer(params)
		"delete_layer":
			return _cmd_delete_layer(params)
		"move_layer":
			return _cmd_move_layer(params)
		"merge_layers":
			return _cmd_merge_layers(params)
		"set_layer_visibility":
			return _cmd_set_layer_visibility(params)
		"select_cel":
			return _cmd_select_cel(params)
		"add_frame":
			return _cmd_add_frame(params)
		"delete_frame":
			return _cmd_delete_frame(params)
		"set_frame_duration":
			return _cmd_set_frame_duration(params)
		"duplicate_frame":
			return _cmd_duplicate_frame(params)
		"set_fps":
			return _cmd_set_fps(params)
		"add_animation_tag":
			return _cmd_add_animation_tag(params)

		# Phase 3: Vision Feedback & Godot Export Pipeline
		"render_canvas_preview":
			return _cmd_render_canvas_preview(params)
		"export_frame_png":
			return _cmd_export_frame_png(params)
		"export_spritesheet":
			return _cmd_export_spritesheet(params)
		"export_godot_spriteframes":
			return _cmd_export_godot_spriteframes(params)
		"export_tileset_metadata":
			return _cmd_export_tileset_metadata(params)
		"save_pxo":
			return _cmd_save_pxo(params)
		_:
			return _err("Method not found: %s" % method, -32601)


# ============================================================================
# Helpers
# ============================================================================

func _parse_color(value: Variant, default_color := Color.BLACK) -> Color:
	if typeof(value) == TYPE_STRING:
		return Color.from_string(value, default_color)
	if typeof(value) == TYPE_ARRAY and value.size() >= 3:
		var r := float(value[0])
		var g := float(value[1])
		var b := float(value[2])
		var a := float(value[3]) if value.size() >= 4 else 1.0
		if r > 1.0 or g > 1.0 or b > 1.0 or a > 1.0:
			return Color(r / 255.0, g / 255.0, b / 255.0, a / 255.0)
		return Color(r, g, b, a)
	if typeof(value) == TYPE_DICTIONARY:
		var r := float(value.get("r", 0.0))
		var g := float(value.get("g", 0.0))
		var b := float(value.get("b", 0.0))
		var a := float(value.get("a", 1.0))
		if r > 1.0 or g > 1.0 or b > 1.0 or a > 1.0:
			return Color(r / 255.0, g / 255.0, b / 255.0, a / 255.0)
		return Color(r, g, b, a)
	return default_color


func _resolve_cel(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := int(params.get("frame", project.current_frame))
	var layer_idx := int(params.get("layer", project.current_layer))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d (0..%d)" % [frame_idx, project.frames.size() - 1])
	if layer_idx < 0 or layer_idx >= project.layers.size():
		return _err("Layer index out of range: %d (0..%d)" % [layer_idx, project.layers.size() - 1])
	var cel := project.frames[frame_idx].cels[layer_idx]
	if cel is not PixelCel:
		return _err("Cel at frame=%d layer=%d is not a PixelCel" % [frame_idx, layer_idx])
	return {
		"project": project,
		"frame_idx": frame_idx,
		"layer_idx": layer_idx,
		"cel": cel as PixelCel,
	}


func _edit_cel_with_undo(
	ctx: Dictionary, action_name: String, mutator: Callable
) -> Dictionary:
	var project: Project = ctx["project"]
	var frame_idx: int = ctx["frame_idx"]
	var layer_idx: int = ctx["layer_idx"]
	var cel: PixelCel = ctx["cel"]

	var cels: Array[BaseCel] = [cel]
	var undo_data := {}
	project.serialize_cel_undo_data(cels, undo_data)

	var canvas_img := project.crop_image_to_project_size(cel.image, cel.offset)
	var extra_result: Variant = mutator.call(canvas_img, project.size)
	if typeof(extra_result) == TYPE_DICTIONARY and extra_result.has("_error"):
		return extra_result

	cel.image.copy_from_custom(canvas_img)
	cel.change_offset(Vector2i.ZERO)
	cel.shrink_to_content()
	cel.image.convert_rgb_to_indexed()
	if is_instance_valid(cel.image_texture):
		cel.image_texture.set_image(cel.image)

	var redo_data := {}
	project.serialize_cel_undo_data(cels, redo_data)

	project.undo_redo.create_action(action_name)
	project.deserialize_cel_undo_data(redo_data, undo_data)
	project.undo_redo.add_do_method(Global.undo_or_redo.bind(false, frame_idx, layer_idx))
	project.undo_redo.add_undo_method(Global.undo_or_redo.bind(true, frame_idx, layer_idx))
	project.undo_redo.commit_action()

	var result := {
		"ok": true,
		"action": action_name,
		"frame": frame_idx,
		"layer": layer_idx,
	}
	if typeof(extra_result) == TYPE_DICTIONARY:
		result.merge(extra_result, true)
	return result


func _blend_frame(project: Project, frame_idx: int) -> Image:
	var img := Image.create_empty(project.size.x, project.size.y, false, Image.FORMAT_RGBA8)
	DrawingAlgos.blend_layers(img, project.frames[frame_idx], Vector2i.ZERO, project)
	return img


# ============================================================================
# Phase 1: Bridge & Project Lifecycle
# ============================================================================

func _cmd_ping() -> Dictionary:
	return {
		"status": "pong",
		"pixelorama_version": str(ProjectSettings.get_setting("application/config/version", "")),
		"godot_version": Engine.get_version_info().get("string", ""),
		"headless": DisplayServer.get_name() == "headless",
		"host": _host,
		"port": _port,
	}


func _cmd_get_project_info() -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")

	var layers_info := []
	for i in project.layers.size():
		var layer := project.layers[i]
		layers_info.append({
			"index": i,
			"name": layer.name,
			"visible": layer.visible,
			"opacity": layer.opacity,
			"locked": layer.locked,
			"clipping_mask": layer.clipping_mask,
			"blend_mode": _blend_mode_to_name(layer.blend_mode),
			"type": layer.get_layer_type(),
		})

	var frames_info := []
	for i in project.frames.size():
		frames_info.append({
			"index": i,
			"duration": project.frames[i].duration,
		})

	var tags_info := []
	for tag in project.animation_tags:
		tags_info.append({
			"name": tag.name,
			"from": tag.from,
			"to": tag.to,
			"color": tag.color.to_html(true),
		})

	return {
		"name": project.name,
		"width": project.size.x,
		"height": project.size.y,
		"fps": project.fps,
		"current_frame": project.current_frame,
		"current_layer": project.current_layer,
		"frame_count": project.frames.size(),
		"layer_count": project.layers.size(),
		"layers": layers_info,
		"frames": frames_info,
		"tags": tags_info,
	}


func _cmd_create_project(params: Dictionary) -> Dictionary:
	var proj_name := str(params.get("name", "agent_project"))
	var width := clampi(int(params.get("width", 32)), 1, 2048)
	var height := clampi(int(params.get("height", 32)), 1, 2048)
	var fill_color := _parse_color(params.get("fill_color", "#00000000"), Color.TRANSPARENT)
	var fps := float(params.get("fps", 8.0))

	var proj := ExtensionsApi.project.new_project([], proj_name, Vector2(width, height), fill_color)
	proj.fps = maxf(fps, 0.1)
	var idx := Global.projects.find(proj)
	if idx >= 0 and is_instance_valid(Global.tabs):
		Global.tabs.current_tab = idx
	Global.current_project = proj
	return _cmd_get_project_info()


func _cmd_undo() -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var did_undo := project.undo_redo.undo()
	return {"ok": did_undo}


func _cmd_redo() -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var did_redo := project.undo_redo.redo()
	return {"ok": did_redo}


# ============================================================================
# Phase 2: Drawing & Animation Primitives
# ============================================================================

func _cmd_draw_pixels(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var pixels: Variant = params.get("pixels", [])
	if typeof(pixels) != TYPE_ARRAY:
		return _err("Parameter 'pixels' must be an Array")

	var default_color := _parse_color(params.get("color", "#FFFFFFFF"), Color.WHITE)
	return _edit_cel_with_undo(ctx, "Agent Draw Pixels", func(img: Image, size: Vector2i) -> Dictionary:
		var drawn := 0
		for item in pixels:
			var x := -1
			var y := -1
			var col := default_color
			if typeof(item) == TYPE_DICTIONARY:
				x = int(item.get("x", -1))
				y = int(item.get("y", -1))
				if item.has("color"):
					col = _parse_color(item["color"], default_color)
			elif typeof(item) == TYPE_ARRAY and item.size() >= 2:
				x = int(item[0])
				y = int(item[1])
				if item.size() >= 3:
					col = _parse_color(item[2], default_color)
			if x >= 0 and x < size.x and y >= 0 and y < size.y:
				img.set_pixel(x, y, col)
				drawn += 1
		return {"drawn_count": drawn}
	)


func _cmd_draw_rect(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var rx := int(params.get("x", 0))
	var ry := int(params.get("y", 0))
	var rw := int(params.get("width", 1))
	var rh := int(params.get("height", 1))
	var filled := bool(params.get("filled", true))
	var col := _parse_color(params.get("color", "#FFFFFFFF"), Color.WHITE)

	return _edit_cel_with_undo(ctx, "Agent Draw Rect", func(img: Image, size: Vector2i) -> Dictionary:
		var drawn := 0
		for y in range(ry, ry + rh):
			for x in range(rx, rx + rw):
				if x < 0 or x >= size.x or y < 0 or y >= size.y:
					continue
				if filled or x == rx or x == rx + rw - 1 or y == ry or y == ry + rh - 1:
					img.set_pixel(x, y, col)
					drawn += 1
		return {"drawn_count": drawn}
	)


func _cmd_draw_line(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var x0 := int(params.get("x0", 0))
	var y0 := int(params.get("y0", 0))
	var x1 := int(params.get("x1", 0))
	var y1 := int(params.get("y1", 0))
	var col := _parse_color(params.get("color", "#FFFFFFFF"), Color.WHITE)

	return _edit_cel_with_undo(ctx, "Agent Draw Line", func(img: Image, size: Vector2i) -> Dictionary:
		var drawn := 0
		var dx := absi(x1 - x0)
		var sx := 1 if x0 < x1 else -1
		var dy := -absi(y1 - y0)
		var sy := 1 if y0 < y1 else -1
		var err := dx + dy
		var cx := x0
		var cy := y0
		while true:
			if cx >= 0 and cx < size.x and cy >= 0 and cy < size.y:
				img.set_pixel(cx, cy, col)
				drawn += 1
			if cx == x1 and cy == y1:
				break
			var e2 := 2 * err
			if e2 >= dy:
				err += dy
				cx += sx
			if e2 <= dx:
				err += dx
				cy += sy
		return {"drawn_count": drawn}
	)


func _cmd_draw_ellipse(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var cx := float(params.get("cx", 0.0))
	var cy := float(params.get("cy", 0.0))
	var rx := maxf(float(params.get("rx", 1.0)), 0.5)
	var ry := maxf(float(params.get("ry", 1.0)), 0.5)
	var filled := bool(params.get("filled", true))
	var col := _parse_color(params.get("color", "#FFFFFFFF"), Color.WHITE)

	return _edit_cel_with_undo(ctx, "Agent Draw Ellipse", func(img: Image, size: Vector2i) -> Dictionary:
		var drawn := 0
		var min_x := maxi(0, int(floor(cx - rx - 1.0)))
		var max_x := mini(size.x - 1, int(ceil(cx + rx + 1.0)))
		var min_y := maxi(0, int(floor(cy - ry - 1.0)))
		var max_y := mini(size.y - 1, int(ceil(cy + ry + 1.0)))
		for y in range(min_y, max_y + 1):
			for x in range(min_x, max_x + 1):
				var nx := (float(x) - cx) / rx
				var ny := (float(y) - cy) / ry
				var dist := nx * nx + ny * ny
				if filled:
					if dist <= 1.0:
						img.set_pixel(x, y, col)
						drawn += 1
				else:
					var inner_rx := maxf(rx - 1.0, 0.0)
					var inner_ry := maxf(ry - 1.0, 0.0)
					var in_inner := false
					if inner_rx > 0.0 and inner_ry > 0.0:
						var inx := (float(x) - cx) / inner_rx
						var iny := (float(y) - cy) / inner_ry
						in_inner = (inx * inx + iny * iny) < 1.0
					if dist <= 1.0 and not in_inner:
						img.set_pixel(x, y, col)
						drawn += 1
		return {"drawn_count": drawn}
	)


func _colors_match(a: Color, b: Color, tol: float) -> bool:
	return (
		absf(a.r - b.r) <= tol
		and absf(a.g - b.g) <= tol
		and absf(a.b - b.b) <= tol
		and absf(a.a - b.a) <= tol
	)


func _cmd_flood_fill(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var sx := int(params.get("x", 0))
	var sy := int(params.get("y", 0))
	var fill_col := _parse_color(params.get("color", "#FFFFFFFF"), Color.WHITE)
	var tolerance := clampf(float(params.get("tolerance", 0.01)), 0.0, 1.0)

	return _edit_cel_with_undo(ctx, "Agent Flood Fill", func(img: Image, size: Vector2i) -> Dictionary:
		if sx < 0 or sx >= size.x or sy < 0 or sy >= size.y:
			return _err("Seed point out of bounds")
		var target := img.get_pixel(sx, sy)
		if _colors_match(target, fill_col, 0.001):
			return {"filled_count": 0}

		var visited := PackedByteArray()
		visited.resize(size.x * size.y)
		var queue: Array[Vector2i] = [Vector2i(sx, sy)]
		visited[sy * size.x + sx] = 1
		var head := 0
		var count := 0

		while head < queue.size():
			var p := queue[head]
			head += 1
			img.set_pixel(p.x, p.y, fill_col)
			count += 1
			for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				var n: Vector2i = p + dir
				if n.x < 0 or n.x >= size.x or n.y < 0 or n.y >= size.y:
					continue
				var idx := n.y * size.x + n.x
				if visited[idx] == 1:
					continue
				if _colors_match(img.get_pixel(n.x, n.y), target, tolerance):
					visited[idx] = 1
					queue.append(n)

		return {"filled_count": count}
	)


func _cmd_clear_cel(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Clear Cel", func(img: Image, _size: Vector2i) -> Dictionary:
		img.fill(Color.TRANSPARENT)
		return {}
	)


func _cmd_shift_cel(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var dx := int(params.get("dx", 0))
	var dy := int(params.get("dy", 0))
	var wrap := bool(params.get("wrap", false))

	return _edit_cel_with_undo(ctx, "Agent Shift Cel", func(img: Image, size: Vector2i) -> Dictionary:
		var src := img.duplicate() as Image
		img.fill(Color.TRANSPARENT)
		for y in size.y:
			for x in size.x:
				var c := src.get_pixel(x, y)
				if c.a <= 0.0:
					continue
				var nx := x + dx
				var ny := y + dy
				if wrap:
					nx = posmod(nx, size.x)
					ny = posmod(ny, size.y)
				if nx >= 0 and nx < size.x and ny >= 0 and ny < size.y:
					img.set_pixel(nx, ny, c)
		return {"dx": dx, "dy": dy, "wrap": wrap}
	)


func _cmd_auto_outline(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var outline_col := _parse_color(params.get("color", "#141013FF"), Color(0.08, 0.06, 0.08, 1.0))
	var thickness := clampi(int(params.get("thickness", 1)), 1, 4)
	var diagonal := bool(params.get("diagonal", false))
	var inside := bool(params.get("inside", false))

	return _edit_cel_with_undo(ctx, "Agent Auto Outline", func(img: Image, size: Vector2i) -> Dictionary:
		var dirs: Array[Vector2i] = [
			Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)
		]
		if diagonal:
			dirs.append_array([
				Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)
			])
		var total_added := 0
		for _step in thickness:
			var src := img.duplicate() as Image
			for y in size.y:
				for x in size.x:
					var cur := src.get_pixel(x, y)
					if inside:
						if cur.a > 0.05:
							var touches_empty := false
							for d in dirs:
								var nx := x + d.x
								var ny := y + d.y
								if nx < 0 or nx >= size.x or ny < 0 or ny >= size.y:
									touches_empty = true
									break
								if src.get_pixel(nx, ny).a <= 0.05:
									touches_empty = true
									break
							if touches_empty:
								img.set_pixel(x, y, outline_col)
								total_added += 1
					else:
						if cur.a <= 0.05:
							var touches_solid := false
							for d in dirs:
								var nx := x + d.x
								var ny := y + d.y
								if nx >= 0 and nx < size.x and ny >= 0 and ny < size.y:
									if src.get_pixel(nx, ny).a > 0.05:
										touches_solid = true
										break
							if touches_solid:
								img.set_pixel(x, y, outline_col)
								total_added += 1
		return {"outlined_pixels": total_added}
	)


func _cmd_auto_shading(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var light_dir_name := str(params.get("light_dir", "top_left")).to_lower()
	var highlight_strength := clampf(float(params.get("highlight_strength", 0.22)), 0.0, 0.8)
	var shadow_strength := clampf(float(params.get("shadow_strength", 0.28)), 0.0, 0.8)
	var hue_shift := bool(params.get("hue_shift", true))

	var light_vec := Vector2i(-1, -1)
	match light_dir_name:
		"top":
			light_vec = Vector2i(0, -1)
		"top_right":
			light_vec = Vector2i(1, -1)
		"left":
			light_vec = Vector2i(-1, 0)
		"right":
			light_vec = Vector2i(1, 0)
		"bottom":
			light_vec = Vector2i(0, 1)
		_:
			light_vec = Vector2i(-1, -1)

	return _edit_cel_with_undo(ctx, "Agent Auto Shading", func(img: Image, size: Vector2i) -> Dictionary:
		var src := img.duplicate() as Image
		var shaded := 0
		for y in size.y:
			for x in size.x:
				var c := src.get_pixel(x, y)
				if c.a <= 0.05:
					continue
				# Skip very dark outline pixels
				if c.v < 0.16:
					continue
				var lx := x + light_vec.x
				var ly := y + light_vec.y
				var sx := x - light_vec.x
				var sy := y - light_vec.y

				var light_exposed := (
					lx < 0 or lx >= size.x or ly < 0 or ly >= size.y
					or src.get_pixel(lx, ly).a <= 0.05
				)
				var shadow_exposed := (
					sx < 0 or sx >= size.x or sy < 0 or sy >= size.y
					or src.get_pixel(sx, sy).a <= 0.05
				)

				if light_exposed and not shadow_exposed:
					var h := c.h
					var s := c.s
					var v := clampf(c.v + highlight_strength, 0.0, 1.0)
					if hue_shift:
						# Shift slightly warmer (toward yellow ~0.16)
						h = fposmod(lerp_angle(h * TAU, 0.15 * TAU, 0.08) / TAU, 1.0)
						s = clampf(s * 0.92, 0.0, 1.0)
					img.set_pixel(x, y, Color.from_hsv(h, s, v, c.a))
					shaded += 1
				elif shadow_exposed and not light_exposed:
					var h := c.h
					var s := c.s
					var v := clampf(c.v * (1.0 - shadow_strength), 0.05, 1.0)
					if hue_shift:
						# Shift slightly cooler (toward blue/purple ~0.68)
						h = fposmod(lerp_angle(h * TAU, 0.68 * TAU, 0.10) / TAU, 1.0)
						s = clampf(s * 1.12, 0.0, 1.0)
					img.set_pixel(x, y, Color.from_hsv(h, s, v, c.a))
					shaded += 1
		return {"shaded_pixels": shaded, "light_dir": light_dir_name}
	)


func _apply_ascii_art_to_image(img: Image, size: Vector2i, params: Dictionary) -> Dictionary:
	var palette_raw: Variant = params.get("palette", {})
	var rows_raw: Variant = params.get("rows", [])
	if typeof(palette_raw) != TYPE_DICTIONARY:
		return _err("Parameter 'palette' must be a Dictionary")
	if typeof(rows_raw) != TYPE_ARRAY:
		return _err("Parameter 'rows' must be an Array of Strings")

	var x_offset := int(params.get("x_offset", 0))
	var y_offset := int(params.get("y_offset", 0))
	var transparent_char := str(params.get("transparent_char", "."))

	var color_map := {}
	var palette_dict: Dictionary = palette_raw
	for key in palette_dict.keys():
		color_map[str(key)] = _parse_color(palette_dict[key], Color.TRANSPARENT)

	var drawn := 0
	var rows_arr: Array = rows_raw
	for r_idx in rows_arr.size():
		var row_str := str(rows_arr[r_idx])
		var py := y_offset + r_idx
		if py < 0 or py >= size.y:
			continue
		for c_idx in row_str.length():
			var px := x_offset + c_idx
			if px < 0 or px >= size.x:
				continue
			var ch := row_str[c_idx]
			if color_map.has(ch):
				img.set_pixel(px, py, color_map[ch])
				drawn += 1
			elif ch == transparent_char or ch == " ":
				continue
	return {"drawn_count": drawn, "rows": rows_arr.size()}


func _cmd_draw_ascii_art(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Draw ASCII Art", func(img: Image, size: Vector2i) -> Dictionary:
		return _apply_ascii_art_to_image(img, size, params)
	)


const _BATCH_DRAW_METHODS := [
	"draw_pixels",
	"draw_ascii_art",
	"draw_rect",
	"draw_line",
	"draw_ellipse",
	"flood_fill",
	"clear_cel",
	"shift_cel",
	"flip_cel",
	"rotate_cel",
	"replace_color",
	"adjust_cel_hsv",
	"dither_rect",
	"auto_outline",
	"auto_shading",
]


func _apply_draw_op_on_image(method: String, p: Dictionary, img: Image, size: Vector2i) -> Dictionary:
	match method:
		"draw_pixels":
			var pixels: Variant = p.get("pixels", [])
			if typeof(pixels) != TYPE_ARRAY:
				return _err("Parameter 'pixels' must be an Array")
			var default_color := _parse_color(p.get("color", "#FFFFFFFF"), Color.WHITE)
			var drawn := 0
			for item in pixels:
				var x := -1
				var y := -1
				var col := default_color
				if typeof(item) == TYPE_DICTIONARY:
					x = int(item.get("x", -1))
					y = int(item.get("y", -1))
					if item.has("color"):
						col = _parse_color(item["color"], default_color)
				elif typeof(item) == TYPE_ARRAY and item.size() >= 2:
					x = int(item[0])
					y = int(item[1])
					if item.size() >= 3:
						col = _parse_color(item[2], default_color)
				if x >= 0 and x < size.x and y >= 0 and y < size.y:
					img.set_pixel(x, y, col)
					drawn += 1
			return {"ok": true, "method": method, "drawn_count": drawn}
		"draw_ascii_art":
			var r := _apply_ascii_art_to_image(img, size, p)
			if not r.has("_error"):
				r["ok"] = true
				r["method"] = method
			return r
		"draw_rect":
			var rx := int(p.get("x", 0))
			var ry := int(p.get("y", 0))
			var rw := int(p.get("width", 1))
			var rh := int(p.get("height", 1))
			var filled := bool(p.get("filled", true))
			var col := _parse_color(p.get("color", "#FFFFFFFF"), Color.WHITE)
			var drawn := 0
			for y in range(ry, ry + rh):
				for x in range(rx, rx + rw):
					if x < 0 or x >= size.x or y < 0 or y >= size.y:
						continue
					if filled or x == rx or x == rx + rw - 1 or y == ry or y == ry + rh - 1:
						img.set_pixel(x, y, col)
						drawn += 1
			return {"ok": true, "method": method, "drawn_count": drawn}
		"draw_line":
			var x0 := int(p.get("x0", 0))
			var y0 := int(p.get("y0", 0))
			var x1 := int(p.get("x1", 0))
			var y1 := int(p.get("y1", 0))
			var col := _parse_color(p.get("color", "#FFFFFFFF"), Color.WHITE)
			var drawn := 0
			var dx := absi(x1 - x0)
			var sx := 1 if x0 < x1 else -1
			var dy := -absi(y1 - y0)
			var sy := 1 if y0 < y1 else -1
			var err := dx + dy
			var cx := x0
			var cy := y0
			while true:
				if cx >= 0 and cx < size.x and cy >= 0 and cy < size.y:
					img.set_pixel(cx, cy, col)
					drawn += 1
				if cx == x1 and cy == y1:
					break
				var e2 := 2 * err
				if e2 >= dy:
					err += dy
					cx += sx
				if e2 <= dx:
					err += dx
					cy += sy
			return {"ok": true, "method": method, "drawn_count": drawn}
		"draw_ellipse":
			var cx := float(p.get("cx", 0.0))
			var cy := float(p.get("cy", 0.0))
			var rx := maxf(float(p.get("rx", 1.0)), 0.5)
			var ry := maxf(float(p.get("ry", 1.0)), 0.5)
			var filled := bool(p.get("filled", true))
			var col := _parse_color(p.get("color", "#FFFFFFFF"), Color.WHITE)
			var drawn := 0
			var min_x := maxi(0, int(floor(cx - rx - 1.0)))
			var max_x := mini(size.x - 1, int(ceil(cx + rx + 1.0)))
			var min_y := maxi(0, int(floor(cy - ry - 1.0)))
			var max_y := mini(size.y - 1, int(ceil(cy + ry + 1.0)))
			for y in range(min_y, max_y + 1):
				for x in range(min_x, max_x + 1):
					var nx := (float(x) - cx) / rx
					var ny := (float(y) - cy) / ry
					var dist := nx * nx + ny * ny
					if filled:
						if dist <= 1.0:
							img.set_pixel(x, y, col)
							drawn += 1
					else:
						var inner_rx := maxf(rx - 1.0, 0.0)
						var inner_ry := maxf(ry - 1.0, 0.0)
						var in_inner := false
						if inner_rx > 0.0 and inner_ry > 0.0:
							var inx := (float(x) - cx) / inner_rx
							var iny := (float(y) - cy) / inner_ry
							in_inner = (inx * inx + iny * iny) < 1.0
						if dist <= 1.0 and not in_inner:
							img.set_pixel(x, y, col)
							drawn += 1
			return {"ok": true, "method": method, "drawn_count": drawn}
		"flood_fill":
			var sx := int(p.get("x", 0))
			var sy := int(p.get("y", 0))
			var fill_col := _parse_color(p.get("color", "#FFFFFFFF"), Color.WHITE)
			var tolerance := clampf(float(p.get("tolerance", 0.01)), 0.0, 1.0)
			if sx < 0 or sx >= size.x or sy < 0 or sy >= size.y:
				return _err("Seed point out of bounds")
			var target := img.get_pixel(sx, sy)
			if _colors_match(target, fill_col, 0.001):
				return {"ok": true, "method": method, "filled_count": 0}
			var visited := PackedByteArray()
			visited.resize(size.x * size.y)
			var queue: Array[Vector2i] = [Vector2i(sx, sy)]
			visited[sy * size.x + sx] = 1
			var head := 0
			var count := 0
			while head < queue.size():
				var pt := queue[head]
				head += 1
				img.set_pixel(pt.x, pt.y, fill_col)
				count += 1
				for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
					var n: Vector2i = pt + d
					if n.x < 0 or n.x >= size.x or n.y < 0 or n.y >= size.y:
						continue
					var idx := n.y * size.x + n.x
					if visited[idx] == 1:
						continue
					if _colors_match(img.get_pixel(n.x, n.y), target, tolerance):
						visited[idx] = 1
						queue.append(n)
			return {"ok": true, "method": method, "filled_count": count}
		"clear_cel":
			img.fill(Color.TRANSPARENT)
			return {"ok": true, "method": method}
		"shift_cel":
			var dx := int(p.get("dx", 0))
			var dy := int(p.get("dy", 0))
			var wrap := bool(p.get("wrap", false))
			var src := img.duplicate() as Image
			img.fill(Color.TRANSPARENT)
			for y in size.y:
				for x in size.x:
					var c := src.get_pixel(x, y)
					if c.a <= 0.0:
						continue
					var nx := x + dx
					var ny := y + dy
					if wrap:
						nx = posmod(nx, size.x)
						ny = posmod(ny, size.y)
					if nx >= 0 and nx < size.x and ny >= 0 and ny < size.y:
						img.set_pixel(nx, ny, c)
			return {"ok": true, "method": method, "dx": dx, "dy": dy}
		"auto_outline":
			var outline_col := _parse_color(p.get("color", "#141013FF"), Color(0.08, 0.06, 0.08, 1.0))
			var thickness := clampi(int(p.get("thickness", 1)), 1, 4)
			var diagonal := bool(p.get("diagonal", false))
			var inside := bool(p.get("inside", false))
			var dirs: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
			if diagonal:
				dirs.append_array([Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)])
			var total_added := 0
			for _step in thickness:
				var src := img.duplicate() as Image
				for y in size.y:
					for x in size.x:
						var cur := src.get_pixel(x, y)
						if inside:
							if cur.a > 0.05:
								for d in dirs:
									var nx := x + d.x
									var ny := y + d.y
									if nx < 0 or nx >= size.x or ny < 0 or ny >= size.y or src.get_pixel(nx, ny).a <= 0.05:
										img.set_pixel(x, y, outline_col)
										total_added += 1
										break
						else:
							if cur.a <= 0.05:
								for d in dirs:
									var nx := x + d.x
									var ny := y + d.y
									if nx >= 0 and nx < size.x and ny >= 0 and ny < size.y and src.get_pixel(nx, ny).a > 0.05:
										img.set_pixel(x, y, outline_col)
										total_added += 1
										break
			return {"ok": true, "method": method, "outlined_pixels": total_added}
		"auto_shading":
			var light_dir_name := str(p.get("light_dir", "top_left")).to_lower()
			var highlight_strength := clampf(float(p.get("highlight_strength", 0.22)), 0.0, 0.8)
			var shadow_strength := clampf(float(p.get("shadow_strength", 0.28)), 0.0, 0.8)
			var hue_shift := bool(p.get("hue_shift", true))
			var light_vec := Vector2i(-1, -1)
			match light_dir_name:
				"top": light_vec = Vector2i(0, -1)
				"top_right": light_vec = Vector2i(1, -1)
				"left": light_vec = Vector2i(-1, 0)
				"right": light_vec = Vector2i(1, 0)
				"bottom": light_vec = Vector2i(0, 1)
				_: light_vec = Vector2i(-1, -1)
			var src := img.duplicate() as Image
			var shaded := 0
			for y in size.y:
				for x in size.x:
					var c := src.get_pixel(x, y)
					if c.a <= 0.05 or c.v < 0.16:
						continue
					var lx := x + light_vec.x
					var ly := y + light_vec.y
					var sx := x - light_vec.x
					var sy := y - light_vec.y
					var light_exposed := (lx < 0 or lx >= size.x or ly < 0 or ly >= size.y or src.get_pixel(lx, ly).a <= 0.05)
					var shadow_exposed := (sx < 0 or sx >= size.x or sy < 0 or sy >= size.y or src.get_pixel(sx, sy).a <= 0.05)
					if light_exposed and not shadow_exposed:
						var h := c.h
						var s := c.s
						var v := clampf(c.v + highlight_strength, 0.0, 1.0)
						if hue_shift:
							h = fposmod(lerp_angle(h * TAU, 0.15 * TAU, 0.08) / TAU, 1.0)
							s = clampf(s * 0.92, 0.0, 1.0)
						img.set_pixel(x, y, Color.from_hsv(h, s, v, c.a))
						shaded += 1
					elif shadow_exposed and not light_exposed:
						var h := c.h
						var s := c.s
						var v := clampf(c.v * (1.0 - shadow_strength), 0.05, 1.0)
						if hue_shift:
							h = fposmod(lerp_angle(h * TAU, 0.68 * TAU, 0.10) / TAU, 1.0)
							s = clampf(s * 1.12, 0.0, 1.0)
						img.set_pixel(x, y, Color.from_hsv(h, s, v, c.a))
						shaded += 1
			return {"ok": true, "method": method, "shaded_pixels": shaded}
		"flip_cel":
			var r := _apply_flip_to_image(img, p)
			r["ok"] = true
			r["method"] = method
			return r
		"rotate_cel":
			var r := _apply_rotate_to_image(img, size, p)
			if not r.has("_error"):
				r["ok"] = true
				r["method"] = method
			return r
		"replace_color":
			var r := _apply_replace_color_to_image(img, size, p)
			r["ok"] = true
			r["method"] = method
			return r
		"adjust_cel_hsv":
			var r := _apply_hsv_to_image(img, size, p)
			r["ok"] = true
			r["method"] = method
			return r
		"dither_rect":
			var r := _apply_dither_rect_to_image(img, size, p)
			r["ok"] = true
			r["method"] = method
			return r
		_:
			return _err("Unsupported batch draw method: %s" % method)


func _cmd_execute_batch(params: Dictionary) -> Dictionary:
	var ops_raw: Variant = params.get("operations", [])
	if typeof(ops_raw) != TYPE_ARRAY:
		return _err("Parameter 'operations' must be an Array")
	var ops: Array = ops_raw
	if ops.is_empty():
		return {"ok": true, "count": 0, "single_undo": false, "results": []}

	var project := Global.current_project
	var action_name := str(params.get("action_name", "Agent Batch (%d ops)" % ops.size()))

	# Fast path: if all operations are pixel-drawing ops on the same cel, coalesce into ONE UndoRedo step
	var can_coalesce := (project != null)
	var target_frame := int(params.get("frame", project.current_frame)) if project != null else -1
	var target_layer := int(params.get("layer", project.current_layer)) if project != null else -1

	if can_coalesce:
		for item in ops:
			if typeof(item) != TYPE_DICTIONARY:
				can_coalesce = false
				break
			var op_dict: Dictionary = item
			var m := str(op_dict.get("method", ""))
			if not (m in _BATCH_DRAW_METHODS):
				can_coalesce = false
				break
			var op_params: Dictionary = op_dict.get("params", {}) if typeof(op_dict.get("params", {})) == TYPE_DICTIONARY else {}
			var op_f := int(op_params.get("frame", target_frame))
			var op_l := int(op_params.get("layer", target_layer))
			if op_f != target_frame or op_l != target_layer:
				can_coalesce = false
				break

	if can_coalesce:
		var ctx := _resolve_cel({"frame": target_frame, "layer": target_layer})
		if ctx.has("_error"):
			return ctx
		return _edit_cel_with_undo(ctx, action_name, func(img: Image, size: Vector2i) -> Dictionary:
			var results := []
			for item in ops:
				var op_dict: Dictionary = item
				var m := str(op_dict.get("method", ""))
				var op_params: Dictionary = op_dict.get("params", {}) if typeof(op_dict.get("params", {})) == TYPE_DICTIONARY else {}
				var res := _apply_draw_op_on_image(m, op_params, img, size)
				if res.has("_error"):
					return res
				results.append(res)
			return {"count": results.size(), "single_undo": true, "results": results}
		)

	# General sequential execution for mixed project/layer/frame batches
	var seq_results := []
	for item in ops:
		if typeof(item) != TYPE_DICTIONARY:
			return _err("Each operation in 'operations' must be an object with 'method' and 'params'")
		var op_dict: Dictionary = item
		var m := str(op_dict.get("method", ""))
		if m == "execute_batch":
			return _err("Nested execute_batch is not allowed")
		var op_params: Dictionary = {}
		if op_dict.has("params") and typeof(op_dict["params"]) == TYPE_DICTIONARY:
			op_params = (op_dict["params"] as Dictionary).duplicate()
		if params.has("frame") and not op_params.has("frame"):
			op_params["frame"] = params["frame"]
		if params.has("layer") and not op_params.has("layer"):
			op_params["layer"] = params["layer"]
		var res := _dispatch(m, op_params)
		if res.has("_error"):
			return res
		seq_results.append({"method": m, "result": res})
	return {"ok": true, "count": seq_results.size(), "single_undo": false, "results": seq_results}


func _cmd_add_layer(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var layer_name := str(params.get("name", "Layer %d" % (project.layers.size() + 1)))
	var above_layer := int(params.get("above_layer", project.layers.size() - 1))
	above_layer = clampi(above_layer, 0, project.layers.size() - 1)
	ExtensionsApi.project.add_new_layer(above_layer, layer_name, Global.LayerTypes.PIXEL)
	var new_layer_idx := above_layer + 1
	project.change_cel(project.current_frame, new_layer_idx)
	return {
		"ok": true,
		"layer_index": new_layer_idx,
		"name": project.layers[new_layer_idx].name,
		"layer_count": project.layers.size(),
	}


func _cmd_set_layer_visibility(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var layer_idx := int(params.get("layer", project.current_layer))
	if layer_idx < 0 or layer_idx >= project.layers.size():
		return _err("Layer index out of range: %d" % layer_idx)
	var visible_val := bool(params.get("visible", true))
	project.layers[layer_idx].visible = visible_val
	Global.canvas.queue_redraw()
	return {"ok": true, "layer": layer_idx, "visible": visible_val}


func _cmd_select_cel(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := clampi(int(params.get("frame", project.current_frame)), 0, project.frames.size() - 1)
	var layer_idx := clampi(int(params.get("layer", project.current_layer)), 0, project.layers.size() - 1)
	ExtensionsApi.project.select_cels([[frame_idx, layer_idx]])
	return {"ok": true, "frame": project.current_frame, "layer": project.current_layer}


func _cmd_add_frame(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var after_frame := int(params.get("after_frame", project.frames.size() - 1))
	after_frame = clampi(after_frame, 0, project.frames.size() - 1)
	var duration := maxf(float(params.get("duration", 1.0)), 0.05)

	ExtensionsApi.project.add_new_frame(after_frame)
	var new_idx := after_frame + 1
	project.frames[new_idx].duration = duration
	project.change_cel(new_idx, project.current_layer)
	return {
		"ok": true,
		"frame_index": new_idx,
		"frame_count": project.frames.size(),
		"duration": duration,
	}


func _cmd_duplicate_frame(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var source_frame := int(params.get("source_frame", project.current_frame))
	if source_frame < 0 or source_frame >= project.frames.size():
		return _err("source_frame out of range: %d" % source_frame)
	var insert_after := int(params.get("insert_after", source_frame))
	insert_after = clampi(insert_after, 0, project.frames.size() - 1)

	Global.animation_timeline.copy_frames([source_frame], insert_after, false)
	var new_idx := insert_after + 1
	project.change_cel(new_idx, project.current_layer)
	return {
		"ok": true,
		"source_frame": source_frame,
		"frame_index": new_idx,
		"frame_count": project.frames.size(),
	}


func _cmd_set_fps(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var fps := maxf(float(params.get("fps", 8.0)), 0.1)
	project.fps = fps
	return {"ok": true, "fps": project.fps}


func _cmd_add_animation_tag(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var tag_name := str(params.get("name", "idle"))
	var from_frame := clampi(int(params.get("from_frame", 1)), 1, project.frames.size())
	var to_frame := clampi(int(params.get("to_frame", project.frames.size())), from_frame, project.frames.size())
	var tag_color := _parse_color(params.get("color", "#4CAF50FF"), Color.GREEN)
	var new_tags := project.animation_tags.duplicate()
	new_tags.append(AnimationTag.new(tag_name, tag_color, from_frame, to_frame))
	project.animation_tags = new_tags
	return {
		"ok": true,
		"name": tag_name,
		"from": from_frame,
		"to": to_frame,
	}


# ============================================================================
# Phase 3: Vision Feedback Loop & Export
# ============================================================================

func _draw_text_3x5(img: Image, text: String, x0: int, y0: int, color: Color) -> void:
	var cursor_x := x0
	var img_w := img.get_width()
	var img_h := img.get_height()
	for idx in text.length():
		var ch := text[idx]
		if FONT_3X5.has(ch):
			var rows: Array = FONT_3X5[ch]
			for ry in 5:
				var bits: int = rows[ry]
				for rx in 3:
					if (bits & (1 << (2 - rx))) != 0:
						var px := cursor_x + rx
						var py := y0 + ry
						if px >= 0 and px < img_w and py >= 0 and py < img_h:
							img.set_pixel(px, py, color)
		cursor_x += 4


func _cmd_render_canvas_preview(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)

	var scale := clampi(int(params.get("scale", 4)), 1, 32)
	var show_grid := bool(params.get("show_grid", true))
	var show_coords := bool(params.get("show_coords", true))
	var grid_step := clampi(int(params.get("grid_step", 4)), 1, 32)
	var checkerboard := bool(params.get("checkerboard", true))

	var blended := _blend_frame(project, frame_idx)
	var cw := project.size.x
	var ch := project.size.y

	var margin_left := 18 if show_coords else 0
	var margin_top := 12 if show_coords else 0
	var out_w := margin_left + cw * scale + 1
	var out_h := margin_top + ch * scale + 1

	var out := Image.create_empty(out_w, out_h, false, Image.FORMAT_RGBA8)
	out.fill(Color(0.12, 0.12, 0.14, 1.0))

	var check_a := Color(0.24, 0.24, 0.27, 1.0)
	var check_b := Color(0.30, 0.30, 0.34, 1.0)
	var minor_grid_col := Color(0.0, 0.0, 0.0, 0.28)
	var major_grid_col := Color(0.20, 0.85, 1.0, 0.55)
	var text_col := Color(0.92, 0.94, 0.98, 1.0)

	# Draw pixels & checkerboard
	for py in ch:
		for px in cw:
			var src_col := blended.get_pixel(px, py)
			var bg := check_a if ((px + py) % 2 == 0) else check_b
			if not checkerboard:
				bg = Color(0.15, 0.15, 0.18, 1.0)
			var final_col := bg.blend(src_col)
			var bx := margin_left + px * scale
			var by := margin_top + py * scale
			out.fill_rect(Rect2i(bx, by, scale, scale), final_col)

	# Draw grid overlay
	if show_grid and scale >= 3:
		for gx in range(0, cw + 1):
			var is_major := (gx % grid_step == 0)
			var gcol := major_grid_col if is_major else minor_grid_col
			var x_pos := margin_left + gx * scale
			for y_pos in range(margin_top, margin_top + ch * scale + 1):
				var base := out.get_pixel(x_pos, y_pos)
				out.set_pixel(x_pos, y_pos, base.blend(gcol))

		for gy in range(0, ch + 1):
			var is_major := (gy % grid_step == 0)
			var gcol := major_grid_col if is_major else minor_grid_col
			var y_pos := margin_top + gy * scale
			for x_pos in range(margin_left, margin_left + cw * scale + 1):
				var base := out.get_pixel(x_pos, y_pos)
				out.set_pixel(x_pos, y_pos, base.blend(gcol))

	# Draw coordinate labels along top & left margins
	if show_coords:
		for gx in range(0, cw, grid_step):
			var label := str(gx)
			var x_pos := margin_left + gx * scale + 1
			_draw_text_3x5(out, label, x_pos, 3, text_col)
		for gy in range(0, ch, grid_step):
			var label := str(gy)
			var y_pos := margin_top + gy * scale + 1
			_draw_text_3x5(out, label, 2, y_pos, text_col)

	var png_bytes := out.save_png_to_buffer()
	var b64 := Marshalls.raw_to_base64(png_bytes)

	var output_path := str(params.get("output_path", ""))
	if not output_path.is_empty():
		var save_err := out.save_png(output_path)
		if save_err != OK:
			return _err("Failed to save preview PNG to %s (err=%d)" % [output_path, save_err])

	return {
		"ok": true,
		"frame": frame_idx,
		"canvas_width": cw,
		"canvas_height": ch,
		"scale": scale,
		"image_width": out_w,
		"image_height": out_h,
		"mime_type": "image/png",
		"image_base64": b64,
		"output_path": output_path,
	}


func _cmd_export_frame_png(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)
	var scale := clampi(int(params.get("scale", 1)), 1, 32)
	var output_path := str(params.get("output_path", ""))
	var return_base64 := bool(params.get("return_base64", false))

	var img := _blend_frame(project, frame_idx)
	if scale > 1:
		img.resize(project.size.x * scale, project.size.y * scale, Image.INTERPOLATE_NEAREST)

	if not output_path.is_empty():
		var err := img.save_png(output_path)
		if err != OK:
			return _err("Failed to save PNG to %s (err=%d)" % [output_path, err])

	var res := {
		"ok": true,
		"frame": frame_idx,
		"width": img.get_width(),
		"height": img.get_height(),
		"output_path": output_path,
	}
	if return_base64:
		res["image_base64"] = Marshalls.raw_to_base64(img.save_png_to_buffer())
	return res


func _cmd_export_spritesheet(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_count := project.frames.size()
	if frame_count <= 0:
		return _err("Project has no frames")

	var scale := clampi(int(params.get("scale", 1)), 1, 32)
	var orientation := str(params.get("orientation", "rows")).to_lower()
	var columns := int(params.get("columns", 0))
	var output_path := str(params.get("output_path", ""))
	var return_base64 := bool(params.get("return_base64", false))

	var cols := frame_count
	var rows := 1
	if orientation == "columns":
		cols = 1
		rows = frame_count
	elif columns > 0:
		cols = mini(columns, frame_count)
		rows = int(ceil(float(frame_count) / float(cols)))

	var fw := project.size.x * scale
	var fh := project.size.y * scale
	var sheet := Image.create_empty(cols * fw, rows * fh, false, Image.FORMAT_RGBA8)

	for i in frame_count:
		var frame_img := _blend_frame(project, i)
		if scale > 1:
			frame_img.resize(fw, fh, Image.INTERPOLATE_NEAREST)
		var col_i := i % cols
		var row_i := int(i / cols)
		sheet.blit_rect(frame_img, Rect2i(0, 0, fw, fh), Vector2i(col_i * fw, row_i * fh))

	if not output_path.is_empty():
		var err := sheet.save_png(output_path)
		if err != OK:
			return _err("Failed to save spritesheet to %s (err=%d)" % [output_path, err])

	var res := {
		"ok": true,
		"frame_count": frame_count,
		"columns": cols,
		"rows": rows,
		"frame_width": fw,
		"frame_height": fh,
		"sheet_width": sheet.get_width(),
		"sheet_height": sheet.get_height(),
		"output_path": output_path,
	}
	if return_base64:
		res["image_base64"] = Marshalls.raw_to_base64(sheet.save_png_to_buffer())
	return res


func _cmd_save_pxo(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var output_path := str(params.get("output_path", ""))
	if output_path.is_empty():
		return _err("Missing output_path")
	if not output_path.ends_with(".pxo"):
		output_path += ".pxo"
	var ok := OpenSave.save_pxo_file(output_path, false, project)
	return {"ok": ok, "output_path": output_path}


# ============================================================================
# Phase 4: Senior Pixel Artist & Godot Asset Pipeline Extensions
# ============================================================================

func _blend_mode_to_name(mode: int) -> String:
	for k in BaseLayer.BlendModes.keys():
		if int(BaseLayer.BlendModes[k]) == mode:
			return str(k).to_lower()
	return "normal"


func _parse_blend_mode(mode_name: String) -> int:
	var upper := mode_name.strip_edges().to_upper().replace(" ", "_").replace("-", "_")
	if BaseLayer.BlendModes.has(upper):
		return int(BaseLayer.BlendModes[upper])
	return -999


func _cmd_open_pxo(params: Dictionary) -> Dictionary:
	var path := str(params.get("path", "")).strip_edges()
	if path.is_empty():
		return _err("Missing parameter 'path'")
	if not FileAccess.file_exists(path):
		return _err("PXO file not found: %s" % path)
	OpenSave.open_pxo_file(path, false, false)
	var info := _cmd_get_project_info()
	if info.has("_error"):
		return info
	info["ok"] = true
	info["opened_path"] = path
	return info


func _cmd_import_image_to_cel(params: Dictionary) -> Dictionary:
	var path := str(params.get("path", "")).strip_edges()
	if path.is_empty():
		return _err("Missing parameter 'path'")
	if not FileAccess.file_exists(path):
		return _err("Image file not found: %s" % path)

	var loaded := Image.load_from_file(path)
	if loaded == null or loaded.is_empty():
		return _err("Failed to load image from: %s" % path)
	if loaded.get_format() != Image.FORMAT_RGBA8:
		loaded.convert(Image.FORMAT_RGBA8)

	var resize_canvas := bool(params.get("resize_canvas", false))
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	if resize_canvas and (loaded.get_width() != project.size.x or loaded.get_height() != project.size.y):
		DrawingAlgos.resize_canvas(loaded.get_width(), loaded.get_height(), 0, 0)

	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var x_offset := int(params.get("x_offset", 0))
	var y_offset := int(params.get("y_offset", 0))
	var clear_first := bool(params.get("clear_first", false))

	return _edit_cel_with_undo(ctx, "Agent Import Image", func(img: Image, size: Vector2i) -> Dictionary:
		if clear_first:
			img.fill(Color.TRANSPARENT)
		var imported := 0
		for sy in loaded.get_height():
			var dy := y_offset + sy
			if dy < 0 or dy >= size.y:
				continue
			for sx in loaded.get_width():
				var dx := x_offset + sx
				if dx < 0 or dx >= size.x:
					continue
				var c := loaded.get_pixel(sx, sy)
				if c.a > 0.0:
					img.set_pixel(dx, dy, c)
					imported += 1
		return {
			"source_width": loaded.get_width(),
			"source_height": loaded.get_height(),
			"imported_pixels": imported,
			"path": path,
		}
	)


func _cmd_get_cel_pixels(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	var project: Project = ctx["project"]
	var cel: PixelCel = ctx["cel"]
	var canvas_img := project.crop_image_to_project_size(cel.image, cel.offset)

	var rx := clampi(int(params.get("x", 0)), 0, project.size.x - 1)
	var ry := clampi(int(params.get("y", 0)), 0, project.size.y - 1)
	var rw := clampi(int(params.get("width", project.size.x - rx)), 1, project.size.x - rx)
	var rh := clampi(int(params.get("height", project.size.y - ry)), 1, project.size.y - ry)
	var include_transparent := bool(params.get("include_transparent", false))
	var max_pixels := clampi(int(params.get("max_pixels", 4096)), 1, 16384)

	var pixels := []
	var palette_counts := {}
	var min_x := project.size.x
	var min_y := project.size.y
	var max_x := -1
	var max_y := -1
	var truncated := false

	for py in range(ry, ry + rh):
		for px in range(rx, rx + rw):
			var c := canvas_img.get_pixel(px, py)
			var is_opaque := c.a > 0.001
			if is_opaque:
				min_x = mini(min_x, px)
				min_y = mini(min_y, py)
				max_x = maxi(max_x, px)
				max_y = maxi(max_y, py)
				var hex := "#" + c.to_html(true).to_upper()
				palette_counts[hex] = int(palette_counts.get(hex, 0)) + 1
			if is_opaque or include_transparent:
				if pixels.size() < max_pixels:
					pixels.append([px, py, "#" + c.to_html(true).to_upper()])
				else:
					truncated = true

	var bbox := {}
	if max_x >= min_x and max_y >= min_y:
		bbox = {
			"x": min_x,
			"y": min_y,
			"width": max_x - min_x + 1,
			"height": max_y - min_y + 1,
		}

	return {
		"ok": true,
		"frame": ctx["frame_idx"],
		"layer": ctx["layer_idx"],
		"region": {"x": rx, "y": ry, "width": rw, "height": rh},
		"bounding_box": bbox,
		"pixel_count": pixels.size(),
		"truncated": truncated,
		"palette_counts": palette_counts,
		"pixels": pixels,
	}


func _cmd_get_project_palette(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)
	var max_colors := clampi(int(params.get("max_colors", 64)), 1, 512)

	var blended := _blend_frame(project, frame_idx)
	var counts := {}
	for y in project.size.y:
		for x in project.size.x:
			var c := blended.get_pixel(x, y)
			if c.a <= 0.001:
				continue
			var hex := "#" + c.to_html(true).to_upper()
			counts[hex] = int(counts.get(hex, 0)) + 1

	var entries := []
	for hex in counts.keys():
		entries.append({"color": hex, "count": int(counts[hex])})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["count"]) > int(b["count"])
	)
	if entries.size() > max_colors:
		entries = entries.slice(0, max_colors)

	return {
		"ok": true,
		"frame": frame_idx,
		"unique_color_count": counts.size(),
		"colors": entries,
	}


func _cmd_update_layer(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var layer_idx := int(params.get("layer", project.current_layer))
	if layer_idx < 0 or layer_idx >= project.layers.size():
		return _err("Layer index out of range: %d" % layer_idx)
	var layer := project.layers[layer_idx]

	if params.has("name") and params["name"] != null:
		layer.name = str(params["name"])
	if params.has("visible") and params["visible"] != null:
		layer.visible = bool(params["visible"])
	if params.has("opacity") and params["opacity"] != null:
		layer.opacity = clampf(float(params["opacity"]), 0.0, 1.0)
	if params.has("locked") and params["locked"] != null:
		layer.locked = bool(params["locked"])
	if params.has("clipping_mask") and params["clipping_mask"] != null:
		layer.clipping_mask = bool(params["clipping_mask"])
	if params.has("blend_mode") and params["blend_mode"] != null:
		var parsed_mode := _parse_blend_mode(str(params["blend_mode"]))
		if parsed_mode == -999:
			return _err("Unknown blend_mode: %s" % str(params["blend_mode"]))
		layer.blend_mode = parsed_mode

	if is_instance_valid(Global.canvas):
		Global.canvas.queue_redraw()
	return {
		"ok": true,
		"layer": layer_idx,
		"name": layer.name,
		"visible": layer.visible,
		"opacity": layer.opacity,
		"locked": layer.locked,
		"clipping_mask": layer.clipping_mask,
		"blend_mode": _blend_mode_to_name(layer.blend_mode),
	}


func _cmd_delete_layer(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	if project.layers.size() <= 1:
		return _err("Cannot delete the last remaining layer")
	var layer_idx := int(params.get("layer", project.current_layer))
	if layer_idx < 0 or layer_idx >= project.layers.size():
		return _err("Layer index out of range: %d" % layer_idx)

	var indices := PackedInt32Array([layer_idx])
	var layers: Array[BaseLayer] = [project.layers[layer_idx]]
	var cels := [[]]
	for frame in project.frames:
		cels[0].append(frame.cels[layer_idx])

	var prev_layer := project.current_layer
	project.undo_redo.create_action("Agent Delete Layer")
	project.undo_redo.add_do_method(project.remove_layers.bind(indices))
	project.undo_redo.add_undo_method(project.add_layers.bind(layers, indices, cels))
	project.undo_redo.add_do_method(project.change_cel.bind(-1, maxi(layer_idx - 1, 0)))
	project.undo_redo.add_undo_method(project.change_cel.bind(-1, prev_layer))
	project.undo_redo.add_do_method(Global.undo_or_redo.bind(false))
	project.undo_redo.add_undo_method(Global.undo_or_redo.bind(true))
	project.undo_redo.commit_action()

	return {
		"ok": true,
		"deleted_layer": layer_idx,
		"layer_count": project.layers.size(),
		"current_layer": project.current_layer,
	}


func _cmd_move_layer(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var layer_idx := int(params.get("layer", project.current_layer))
	if layer_idx < 0 or layer_idx >= project.layers.size():
		return _err("Layer index out of range: %d" % layer_idx)
	var direction := str(params.get("direction", "up")).to_lower()
	var move_up := (direction == "up")
	if move_up and layer_idx >= project.layers.size() - 1:
		return _err("Layer %d is already at the top" % layer_idx)
	if not move_up and layer_idx <= 0:
		return _err("Layer %d is already at the bottom" % layer_idx)

	project.change_cel(project.current_frame, layer_idx)
	Global.animation_timeline.change_layer_order(move_up)
	return {
		"ok": true,
		"direction": "up" if move_up else "down",
		"new_layer_index": project.current_layer,
		"layer_count": project.layers.size(),
	}


func _cpu_blend_pixel(base: Color, top: Color, blend_mode: int, opacity: float) -> Color:
	var a := top.a * clampf(opacity, 0.0, 1.0)
	if a <= 0.0001:
		return base
	var src := Color(top.r, top.g, top.b, a)
	match blend_mode:
		BaseLayer.BlendModes.ADD:
			return Color(
				clampf(base.r + src.r * a, 0.0, 1.0),
				clampf(base.g + src.g * a, 0.0, 1.0),
				clampf(base.b + src.b * a, 0.0, 1.0),
				clampf(base.a + a * (1.0 - base.a), 0.0, 1.0)
			)
		BaseLayer.BlendModes.MULTIPLY:
			if base.a <= 0.0001:
				return src
			var mr := lerpf(base.r, base.r * src.r, a)
			var mg := lerpf(base.g, base.g * src.g, a)
			var mb := lerpf(base.b, base.b * src.b, a)
			return Color(mr, mg, mb, clampf(base.a + a * (1.0 - base.a), 0.0, 1.0))
		_:
			return base.blend(src)


func _cmd_merge_layers(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var layers_raw: Variant = params.get("layers", [])
	var only_visible := bool(params.get("only_visible", false))
	var merged_name := str(params.get("name", "Merged"))

	var indices := PackedInt32Array()
	if typeof(layers_raw) == TYPE_ARRAY and not (layers_raw as Array).is_empty():
		for item in (layers_raw as Array):
			var idx := int(item)
			if idx < 0 or idx >= project.layers.size():
				return _err("Layer index out of range: %d" % idx)
			if not indices.has(idx):
				indices.append(idx)
		indices.sort()
	else:
		for i in project.layers.size():
			if not only_visible or project.layers[i].visible:
				indices.append(i)

	if indices.size() <= 1:
		return {
			"ok": true,
			"layer_count": project.layers.size(),
			"current_layer": project.current_layer,
			"name": project.layers[project.current_layer].name,
		}

	if DisplayServer.get_name() != "headless":
		Global.animation_timeline.flatten_layers(indices, only_visible, merged_name)
		return {
			"ok": true,
			"layer_count": project.layers.size(),
			"current_layer": project.current_layer,
			"name": project.layers[project.current_layer].name,
		}

	# Headless-safe CPU merge (avoids GPU ShaderImageEffect returning blank images in headless mode)
	var new_layer := PixelLayer.new(project)
	new_layer.name = merged_name
	new_layer.index = indices[0]
	var prev_layers: Array[BaseLayer] = []
	var prev_cels := []
	prev_cels.resize(indices.size())
	for i in indices.size():
		prev_layers.append(project.layers[indices[i]])
		prev_cels[i] = []

	var new_cels := []
	for frame in project.frames:
		var merged_img := ImageExtended.create_custom(
			project.size.x, project.size.y, false, project.get_image_format(), project.is_indexed()
		)
		merged_img.fill(Color.TRANSPARENT)
		for i in indices.size():
			var layer_idx := indices[i]
			var lyr := project.layers[layer_idx]
			var cel := frame.cels[layer_idx]
			prev_cels[i].append(cel)
			if only_visible and not lyr.visible:
				continue
			if cel is PixelCel:
				var pcel := cel as PixelCel
				var cimg := project.crop_image_to_project_size(pcel.image, pcel.offset)
				for y in project.size.y:
					for x in project.size.x:
						var tc := cimg.get_pixel(x, y)
						if tc.a > 0.0001:
							var bc := merged_img.get_pixel(x, y)
							merged_img.set_pixel(x, y, _cpu_blend_pixel(bc, tc, lyr.blend_mode, lyr.opacity))
		merged_img.convert_rgb_to_indexed()
		var new_cel := new_layer.new_cel_from_image(merged_img)
		new_cel.shrink_to_content()
		new_cels.append(new_cel)

	var prev_current_layer := project.current_layer
	project.undo_redo.create_action("Agent Merge Layers")
	project.undo_redo.add_do_method(project.remove_layers.bind(indices))
	project.undo_redo.add_do_method(project.add_layers.bind([new_layer], [indices[0]], [new_cels]))
	project.undo_redo.add_do_method(project.change_cel.bind(-1, indices[0]))
	project.undo_redo.add_undo_method(project.remove_layers.bind(PackedInt32Array([indices[0]])))
	project.undo_redo.add_undo_method(project.add_layers.bind(prev_layers, indices, prev_cels))
	project.undo_redo.add_undo_method(project.change_cel.bind(-1, prev_current_layer))
	project.undo_redo.add_do_method(Global.undo_or_redo.bind(false))
	project.undo_redo.add_undo_method(Global.undo_or_redo.bind(true))
	project.undo_redo.commit_action()

	return {
		"ok": true,
		"layer_count": project.layers.size(),
		"current_layer": project.current_layer,
		"name": project.layers[project.current_layer].name,
	}


func _cmd_delete_frame(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	if project.frames.size() <= 1:
		return _err("Cannot delete the last remaining frame")
	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)

	Global.animation_timeline.delete_frames(PackedInt32Array([frame_idx]))
	return {
		"ok": true,
		"deleted_frame": frame_idx,
		"frame_count": project.frames.size(),
		"current_frame": project.current_frame,
	}


func _cmd_set_frame_duration(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)
	var duration := clampf(float(params.get("duration", 1.0)), 0.05, 100.0)
	project.frames[frame_idx].duration = duration
	return {
		"ok": true,
		"frame": frame_idx,
		"duration": project.frames[frame_idx].duration,
	}


func _cmd_copy_cel(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var src_ctx := _resolve_cel({
		"frame": int(params.get("src_frame", project.current_frame)),
		"layer": int(params.get("src_layer", project.current_layer)),
	})
	if src_ctx.has("_error"):
		return src_ctx
	var dst_ctx := _resolve_cel({
		"frame": int(params.get("dst_frame", project.current_frame)),
		"layer": int(params.get("dst_layer", project.current_layer)),
	})
	if dst_ctx.has("_error"):
		return dst_ctx
	var blend := bool(params.get("blend", false))
	var src_cel: PixelCel = src_ctx["cel"]
	var src_img := project.crop_image_to_project_size(src_cel.image, src_cel.offset)

	return _edit_cel_with_undo(dst_ctx, "Agent Copy Cel", func(img: Image, size: Vector2i) -> Dictionary:
		if not blend:
			img.copy_from(src_img)
		else:
			for y in size.y:
				for x in size.x:
					var sc := src_img.get_pixel(x, y)
					if sc.a > 0.0:
						img.set_pixel(x, y, img.get_pixel(x, y).blend(sc))
		return {
			"src_frame": src_ctx["frame_idx"],
			"src_layer": src_ctx["layer_idx"],
			"dst_frame": dst_ctx["frame_idx"],
			"dst_layer": dst_ctx["layer_idx"],
			"blend": blend,
		}
	)


func _apply_flip_to_image(img: Image, p: Dictionary) -> Dictionary:
	var horizontal := bool(p.get("horizontal", true))
	var vertical := bool(p.get("vertical", false))
	if horizontal:
		img.flip_x()
	if vertical:
		img.flip_y()
	return {"horizontal": horizontal, "vertical": vertical}


func _cmd_flip_cel(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Flip Cel", func(img: Image, _size: Vector2i) -> Dictionary:
		return _apply_flip_to_image(img, params)
	)


func _apply_rotate_to_image(img: Image, size: Vector2i, p: Dictionary) -> Dictionary:
	var angle := posmod(int(p.get("angle", 90)), 360)
	if angle != 0 and angle != 90 and angle != 180 and angle != 270:
		return _err("Parameter 'angle' must be one of 0, 90, 180, 270 (got %d)" % angle)
	if angle == 0:
		return {"angle": 0}
	var src := img.duplicate() as Image
	img.fill(Color.TRANSPARENT)
	var cx := (float(size.x) - 1.0) * 0.5
	var cy := (float(size.y) - 1.0) * 0.5
	for y in size.y:
		for x in size.x:
			var c := src.get_pixel(x, y)
			if c.a <= 0.0:
				continue
			var dx := float(x) - cx
			var dy := float(y) - cy
			var nx := 0
			var ny := 0
			match angle:
				90:
					nx = int(round(cx - dy))
					ny = int(round(cy + dx))
				180:
					nx = int(round(cx - dx))
					ny = int(round(cy - dy))
				270:
					nx = int(round(cx + dy))
					ny = int(round(cy - dx))
			if nx >= 0 and nx < size.x and ny >= 0 and ny < size.y:
				img.set_pixel(nx, ny, c)
	return {"angle": angle}


func _cmd_rotate_cel(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Rotate Cel", func(img: Image, size: Vector2i) -> Dictionary:
		return _apply_rotate_to_image(img, size, params)
	)


func _apply_replace_color_to_image(img: Image, size: Vector2i, p: Dictionary) -> Dictionary:
	var from_col := _parse_color(p.get("from_color", "#000000FF"), Color.BLACK)
	var to_col := _parse_color(p.get("to_color", "#FFFFFFFF"), Color.WHITE)
	var tolerance := clampf(float(p.get("tolerance", 0.01)), 0.0, 1.0)
	var replaced := 0
	for y in size.y:
		for x in size.x:
			if _colors_match(img.get_pixel(x, y), from_col, tolerance):
				img.set_pixel(x, y, to_col)
				replaced += 1
	return {"replaced_pixels": replaced}


func _cmd_replace_color(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var all_frames := bool(params.get("all_frames", false))
	if not all_frames:
		var ctx := _resolve_cel(params)
		if ctx.has("_error"):
			return ctx
		return _edit_cel_with_undo(ctx, "Agent Replace Color", func(img: Image, size: Vector2i) -> Dictionary:
			return _apply_replace_color_to_image(img, size, params)
		)

	var layer_idx := int(params.get("layer", project.current_layer))
	var total_replaced := 0
	var frames_touched := 0
	for f_idx in project.frames.size():
		var ctx := _resolve_cel({"frame": f_idx, "layer": layer_idx})
		if ctx.has("_error"):
			return ctx
		var r := _edit_cel_with_undo(ctx, "Agent Replace Color (All Frames)", func(img: Image, size: Vector2i) -> Dictionary:
			return _apply_replace_color_to_image(img, size, params)
		)
		if r.has("_error"):
			return r
		total_replaced += int(r.get("replaced_pixels", 0))
		frames_touched += 1
	return {
		"ok": true,
		"layer": layer_idx,
		"all_frames": true,
		"frames_touched": frames_touched,
		"replaced_pixels": total_replaced,
	}


func _apply_hsv_to_image(img: Image, size: Vector2i, p: Dictionary) -> Dictionary:
	var hue_shift := float(p.get("hue_shift", 0.0))  # in degrees (-360..360)
	var sat_delta := float(p.get("saturation_delta", 0.0))  # -1.0..1.0
	var val_delta := float(p.get("value_delta", 0.0))  # -1.0..1.0
	var hue_norm := hue_shift / 360.0
	var adjusted := 0
	for y in size.y:
		for x in size.x:
			var c := img.get_pixel(x, y)
			if c.a <= 0.001:
				continue
			var h := fposmod(c.h + hue_norm, 1.0)
			var s := clampf(c.s + sat_delta, 0.0, 1.0)
			var v := clampf(c.v + val_delta, 0.0, 1.0)
			img.set_pixel(x, y, Color.from_hsv(h, s, v, c.a))
			adjusted += 1
	return {
		"adjusted_pixels": adjusted,
		"hue_shift": hue_shift,
		"saturation_delta": sat_delta,
		"value_delta": val_delta,
	}


func _cmd_adjust_cel_hsv(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Adjust Cel HSV", func(img: Image, size: Vector2i) -> Dictionary:
		return _apply_hsv_to_image(img, size, params)
	)


func _apply_dither_rect_to_image(img: Image, size: Vector2i, p: Dictionary) -> Dictionary:
	var rx := int(p.get("x", 0))
	var ry := int(p.get("y", 0))
	var rw := int(p.get("width", size.x))
	var rh := int(p.get("height", size.y))
	var col_a := _parse_color(p.get("color_a", "#4A5568FF"), Color.GRAY)
	var col_b := _parse_color(p.get("color_b", "#2D3748FF"), Color.DIM_GRAY)
	var pattern := str(p.get("pattern", "checker")).to_lower()
	var threshold := clampf(float(p.get("ratio", 0.5)), 0.0, 1.0)

	const BAYER_4 := [
		[0, 8, 2, 10],
		[12, 4, 14, 6],
		[3, 11, 1, 9],
		[15, 7, 13, 5],
	]
	const BAYER_2 := [
		[0, 2],
		[3, 1],
	]

	var drawn := 0
	for y in range(ry, ry + rh):
		if y < 0 or y >= size.y:
			continue
		for x in range(rx, rx + rw):
			if x < 0 or x >= size.x:
				continue
			var use_b := false
			match pattern:
				"bayer2":
					var b2: float = float(BAYER_2[posmod(y, 2)][posmod(x, 2)]) / 4.0
					use_b = b2 < threshold
				"bayer4":
					var b4: float = float(BAYER_4[posmod(y, 4)][posmod(x, 4)]) / 16.0
					use_b = b4 < threshold
				"horizontal":
					use_b = (posmod(y, 2) == 1)
				"vertical":
					use_b = (posmod(x, 2) == 1)
				_:  # checker
					use_b = (posmod(x + y, 2) == 1)
			img.set_pixel(x, y, col_b if use_b else col_a)
			drawn += 1
	return {"drawn_count": drawn, "pattern": pattern}


func _cmd_dither_rect(params: Dictionary) -> Dictionary:
	var ctx := _resolve_cel(params)
	if ctx.has("_error"):
		return ctx
	return _edit_cel_with_undo(ctx, "Agent Dither Rect", func(img: Image, size: Vector2i) -> Dictionary:
		return _apply_dither_rect_to_image(img, size, params)
	)


func _sanitize_resource_name(raw: String) -> String:
	var s := raw.strip_edges().to_lower()
	var out := ""
	for i in s.length():
		var ch := s[i]
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			out += ch
		elif ch == " ":
			out += "_"
	return out if not out.is_empty() else "sprite"


func _cmd_export_godot_spriteframes(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var output_dir := str(params.get("output_dir", "")).strip_edges()
	if output_dir.is_empty():
		return _err("Missing parameter 'output_dir'")
	DirAccess.make_dir_recursive_absolute(output_dir)

	var res_name := _sanitize_resource_name(str(params.get("resource_name", project.name)))
	var res_path_prefix := str(params.get("res_path_prefix", "res://assets/sprites")).trim_suffix("/")
	var orientation := str(params.get("orientation", "rows")).to_lower()
	var columns := int(params.get("columns", 0))
	var scale := clampi(int(params.get("scale", 1)), 1, 32)
	var default_loop := bool(params.get("loop", true))

	var png_filename := "%s_spritesheet.png" % res_name
	var png_path := output_dir.path_join(png_filename)
	var json_path := output_dir.path_join("%s_spritesheet.json" % res_name)
	var tres_path := output_dir.path_join("%s.tres" % res_name)

	var sheet_res := _cmd_export_spritesheet({
		"output_path": png_path,
		"orientation": orientation,
		"columns": columns,
		"scale": scale,
		"return_base64": false,
	})
	if sheet_res.has("_error"):
		return sheet_res

	var cols := int(sheet_res["columns"])
	var fw := int(sheet_res["frame_width"])
	var fh := int(sheet_res["frame_height"])
	var frame_count := project.frames.size()

	# Build animation definitions from Pixelorama animation_tags (or fallback to "default")
	var anim_defs := []
	if project.animation_tags.is_empty():
		anim_defs.append({
			"name": "default",
			"from_idx": 0,
			"to_idx": frame_count - 1,
			"loop": default_loop,
			"speed": project.fps,
		})
	else:
		for tag in project.animation_tags:
			var from_idx := clampi(tag.from - 1, 0, frame_count - 1)
			var to_idx := clampi(tag.to - 1, from_idx, frame_count - 1)
			anim_defs.append({
				"name": tag.name,
				"from_idx": from_idx,
				"to_idx": to_idx,
				"loop": default_loop,
				"speed": project.fps,
			})

	# Generate Godot 4 SpriteFrames .tres
	var load_steps := frame_count + 2
	var lines: PackedStringArray = []
	lines.append('[gd_resource type="SpriteFrames" load_steps=%d format=3]' % load_steps)
	lines.append("")
	lines.append('[ext_resource type="Texture2D" path="%s/%s" id="1_sheet"]' % [res_path_prefix, png_filename])
	lines.append("")

	var frames_meta := []
	for i in frame_count:
		var col_i := i % cols
		var row_i := int(i / cols)
		var rx := col_i * fw
		var ry := row_i * fh
		var dur := float(project.frames[i].duration)
		frames_meta.append({
			"index": i,
			"x": rx,
			"y": ry,
			"width": fw,
			"height": fh,
			"duration": dur,
		})
		lines.append('[sub_resource type="AtlasTexture" id="AtlasTexture_f%d"]' % i)
		lines.append('atlas = ExtResource("1_sheet")')
		lines.append('region = Rect2(%d, %d, %d, %d)' % [rx, ry, fw, fh])
		lines.append("")

	lines.append("[resource]")
	var anim_entries: PackedStringArray = []
	for anim in anim_defs:
		var frame_blocks: PackedStringArray = []
		for f_idx in range(int(anim["from_idx"]), int(anim["to_idx"]) + 1):
			var dur := float(project.frames[f_idx].duration)
			frame_blocks.append('{\n"duration": %.3f,\n"texture": SubResource("AtlasTexture_f%d")\n}' % [dur, f_idx])
		var anim_block := (
			'{\n"frames": [%s],\n"loop": %s,\n"name": &"%s",\n"speed": %.2f\n}'
			% [", ".join(frame_blocks), "true" if bool(anim["loop"]) else "false", str(anim["name"]), float(anim["speed"])]
		)
		anim_entries.append(anim_block)
	lines.append("animations = [%s]" % ", ".join(anim_entries))

	var tres_file := FileAccess.open(tres_path, FileAccess.WRITE)
	if tres_file == null:
		return _err("Failed to write SpriteFrames .tres to %s" % tres_path)
	tres_file.store_string("\n".join(lines) + "\n")
	tres_file.close()

	# Write JSON atlas metadata
	var meta := {
		"resource_name": res_name,
		"spritesheet": png_filename,
		"godot_tres": "%s.tres" % res_name,
		"godot_texture_path": "%s/%s" % [res_path_prefix, png_filename],
		"fps": project.fps,
		"frame_count": frame_count,
		"columns": cols,
		"rows": int(sheet_res["rows"]),
		"frame_width": fw,
		"frame_height": fh,
		"sheet_width": int(sheet_res["sheet_width"]),
		"sheet_height": int(sheet_res["sheet_height"]),
		"frames": frames_meta,
		"animations": anim_defs,
	}
	var json_file := FileAccess.open(json_path, FileAccess.WRITE)
	if json_file == null:
		return _err("Failed to write JSON metadata to %s" % json_path)
	json_file.store_string(JSON.stringify(meta, "  ") + "\n")
	json_file.close()

	return {
		"ok": true,
		"resource_name": res_name,
		"spritesheet_path": png_path,
		"tres_path": tres_path,
		"json_path": json_path,
		"animation_count": anim_defs.size(),
		"frame_count": frame_count,
	}


func _cmd_export_tileset_metadata(params: Dictionary) -> Dictionary:
	var project := Global.current_project
	if project == null:
		return _err("No active project")
	var output_dir := str(params.get("output_dir", "")).strip_edges()
	if output_dir.is_empty():
		return _err("Missing parameter 'output_dir'")
	DirAccess.make_dir_recursive_absolute(output_dir)

	var frame_idx := int(params.get("frame", project.current_frame))
	if frame_idx < 0 or frame_idx >= project.frames.size():
		return _err("Frame index out of range: %d" % frame_idx)

	var tile_w := clampi(int(params.get("tile_width", 16)), 1, project.size.x)
	var tile_h := clampi(int(params.get("tile_height", 16)), 1, project.size.y)
	var scale := clampi(int(params.get("scale", 1)), 1, 32)
	var res_name := _sanitize_resource_name(str(params.get("resource_name", project.name + "_tileset")))

	var png_path := output_dir.path_join("%s.png" % res_name)
	var json_path := output_dir.path_join("%s.json" % res_name)

	var img := _blend_frame(project, frame_idx)
	var cols := int(project.size.x / tile_w)
	var rows := int(project.size.y / tile_h)
	var occupied_tiles := []

	for ty in rows:
		for tx in cols:
			var has_pixel := false
			for py in range(ty * tile_h, (ty + 1) * tile_h):
				for px in range(tx * tile_w, (tx + 1) * tile_w):
					if img.get_pixel(px, py).a > 0.001:
						has_pixel = true
						break
				if has_pixel:
					break
			if has_pixel:
				occupied_tiles.append({
					"atlas_coords": [tx, ty],
					"x": tx * tile_w * scale,
					"y": ty * tile_h * scale,
					"width": tile_w * scale,
					"height": tile_h * scale,
				})

	if scale > 1:
		img.resize(project.size.x * scale, project.size.y * scale, Image.INTERPOLATE_NEAREST)
	var save_err := img.save_png(png_path)
	if save_err != OK:
		return _err("Failed to save tileset PNG to %s (err=%d)" % [png_path, save_err])

	var meta := {
		"resource_name": res_name,
		"texture_file": "%s.png" % res_name,
		"tile_size": [tile_w * scale, tile_h * scale],
		"grid_columns": cols,
		"grid_rows": rows,
		"occupied_tile_count": occupied_tiles.size(),
		"occupied_tiles": occupied_tiles,
	}
	var json_file := FileAccess.open(json_path, FileAccess.WRITE)
	if json_file == null:
		return _err("Failed to write tileset JSON to %s" % json_path)
	json_file.store_string(JSON.stringify(meta, "  ") + "\n")
	json_file.close()

	return {
		"ok": true,
		"resource_name": res_name,
		"png_path": png_path,
		"json_path": json_path,
		"tile_size": [tile_w * scale, tile_h * scale],
		"occupied_tile_count": occupied_tiles.size(),
	}
