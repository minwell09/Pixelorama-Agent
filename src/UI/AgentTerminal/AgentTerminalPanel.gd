class_name AgentTerminalPanel
extends VBoxContainer

## Full Interactive PTY Terminal embedded inside Pixelorama.
## Spawns agent_mcp/pty_bridge.py (real POSIX PTY + pyte VT100 emulator) so you can
## run interactive CLI/TUI apps like `agy`, `claude`, `bash`, `zsh`, `vim`, etc.
## directly inside Pixelorama's docked tab or a popped-out floating Window.

const DEFAULT_PTY_PORT := 18766
const FONT_SIZE := 13

var _pty_host := "127.0.0.1"
var _pty_port := DEFAULT_PTY_PORT
var _pty_pid := -1
var _ws := WebSocketPeer.new()
var _ws_connected := false
var _reconnect_timer := 0.0
var _shell_name := "shell"

var _cols := 90
var _rows := 24
var _popup_window: Window = null
var _dock_parent: Node = null

var _status_label: Label
var _screen_panel: PanelContainer
var _screen: RichTextLabel
var _popout_btn: Button
var _mono_font: Font


func _init() -> void:
	name = "Agent Terminal"
	custom_minimum_size = Vector2(360, 220)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL


func _ready() -> void:
	if OS.has_environment("PIXELORAMA_PTY_PORT"):
		var p := OS.get_environment("PIXELORAMA_PTY_PORT").to_int()
		if p > 0 and p < 65536:
			_pty_port = p

	_build_ui()
	if not AgentBridge.peer_count_changed.is_connected(_on_bridge_peers_changed):
		AgentBridge.peer_count_changed.connect(_on_bridge_peers_changed)

	_start_pty_bridge()
	_connect_ws()
	_update_status()


func _exit_tree() -> void:
	_set_writing_text(false)
	_ws.close()
	if _pty_pid > 0:
		OS.kill(_pty_pid)
		_pty_pid = -1
	if is_instance_valid(_popup_window):
		_popup_window.queue_free()


func _process(delta: float) -> void:
	_ws.poll()
	var state := _ws.get_ready_state()

	if state == WebSocketPeer.STATE_OPEN:
		if not _ws_connected:
			_ws_connected = true
			_update_status()
			_send_resize()
		while _ws.get_available_packet_count() > 0:
			var raw := _ws.get_packet().get_string_from_utf8()
			_handle_pty_message(raw)
	elif state == WebSocketPeer.STATE_CLOSED:
		if _ws_connected:
			_ws_connected = false
			_update_status()
		_reconnect_timer += delta
		if _reconnect_timer >= 0.6:
			_reconnect_timer = 0.0
			_connect_ws()


func _build_ui() -> void:
	var toolbar := HBoxContainer.new()
	toolbar.add_theme_constant_override("separation", 6)
	add_child(toolbar)

	_status_label = Label.new()
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.clip_text = true
	toolbar.add_child(_status_label)

	var agy_btn := Button.new()
	agy_btn.text = "Run agy"
	agy_btn.tooltip_text = "Launch Antigravity CLI (agy) inside this terminal"
	agy_btn.pressed.connect(func():
		_send_input("agy\r")
		_screen.grab_focus()
	)
	toolbar.add_child(agy_btn)

	var demo_btn := Button.new()
	demo_btn.text = "Knight Demo"
	demo_btn.tooltip_text = "Run agent_mcp/demo_knight.py"
	demo_btn.pressed.connect(func():
		_send_input("cd agent_mcp && uv run python demo_knight.py\r")
		_screen.grab_focus()
	)
	toolbar.add_child(demo_btn)

	var restart_btn := Button.new()
	restart_btn.text = "Restart"
	restart_btn.tooltip_text = "Restart interactive shell session"
	restart_btn.pressed.connect(func():
		_send_json({"type": "restart"})
		_screen.grab_focus()
	)
	toolbar.add_child(restart_btn)

	_popout_btn = Button.new()
	_popout_btn.text = "Pop Out"
	_popout_btn.tooltip_text = "Detach Terminal into a floating window"
	_popout_btn.pressed.connect(_on_popout_pressed)
	toolbar.add_child(_popout_btn)

	# Dark interactive terminal screen
	_screen_panel = PanelContainer.new()
	_screen_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_screen_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.078, 0.090, 0.122, 1.0)
	style.border_color = Color(0.22, 0.26, 0.34, 1.0)
	style.set_border_width_all(1)
	style.set_content_margin_all(6)
	_screen_panel.add_theme_stylebox_override("panel", style)
	add_child(_screen_panel)

	var sys_font := SystemFont.new()
	sys_font.font_names = PackedStringArray([
		"JetBrains Mono",
		"Fira Code",
		"DejaVu Sans Mono",
		"Liberation Mono",
		"Ubuntu Mono",
		"Consolas",
		"monospace",
	])
	_mono_font = sys_font

	_screen = RichTextLabel.new()
	_screen.bbcode_enabled = true
	_screen.scroll_active = false
	_screen.autowrap_mode = TextServer.AUTOWRAP_OFF
	_screen.selection_enabled = true
	_screen.context_menu_enabled = true
	_screen.focus_mode = Control.FOCUS_ALL
	_screen.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_screen.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_screen.add_theme_color_override("default_color", Color(0.86, 0.88, 0.90))
	_screen.add_theme_font_override("normal_font", _mono_font)
	_screen.add_theme_font_override("bold_font", _mono_font)
	_screen.add_theme_font_size_override("normal_font_size", FONT_SIZE)
	_screen.add_theme_font_size_override("bold_font_size", FONT_SIZE)
	_screen.text = "[color=#61AFEF]Starting interactive PTY terminal...[/color]"
	_screen.gui_input.connect(_on_screen_gui_input)
	_screen.focus_entered.connect(_on_screen_focus_entered)
	_screen.focus_exited.connect(_on_screen_focus_exited)
	_screen.resized.connect(_on_screen_resized)
	_screen_panel.add_child(_screen)

	var hint := Label.new()
	hint.text = "Click terminal to type (bash / agy / claude)  •  Ctrl+Shift+V: Paste  •  Ctrl+C: Interrupt"
	hint.clip_text = true
	hint.add_theme_color_override("font_color", Color(0.55, 0.62, 0.72))
	hint.add_theme_font_size_override("font_size", 11)
	add_child(hint)


func _start_pty_bridge() -> void:
	var project_dir := ProjectSettings.globalize_path("res://")
	if project_dir.ends_with("/") and project_dir.length() > 1:
		project_dir = project_dir.substr(0, project_dir.length() - 1)
	var mcp_dir := project_dir.path_join("agent_mcp")
	var script_path := mcp_dir.path_join("pty_bridge.py")
	if not FileAccess.file_exists(script_path):
		_screen.text = "[color=#E06C75]Missing agent_mcp/pty_bridge.py[/color]"
		return

	var venv_python := mcp_dir.path_join(".venv/bin/python")
	var args := PackedStringArray([
		script_path,
		"--host", _pty_host,
		"--port", str(_pty_port),
		"--cwd", project_dir,
		"--cols", str(_cols),
		"--rows", str(_rows),
	])

	if FileAccess.file_exists(venv_python):
		_pty_pid = OS.create_process(venv_python, args)
	else:
		var uv_args := PackedStringArray(["--directory", mcp_dir, "run", "python"])
		uv_args.append_array(args)
		_pty_pid = OS.create_process("uv", uv_args)

	if _pty_pid <= 0:
		_screen.text = "[color=#E06C75]Failed to spawn pty_bridge.py. Run 'cd agent_mcp && uv sync' first.[/color]"


func _connect_ws() -> void:
	_ws = WebSocketPeer.new()
	_ws.inbound_buffer_size = 8 * 1024 * 1024
	_ws.outbound_buffer_size = 2 * 1024 * 1024
	_ws.connect_to_url("ws://%s:%d" % [_pty_host, _pty_port])


func _send_json(payload: Dictionary) -> void:
	if _ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_ws.send_text(JSON.stringify(payload))


func _send_input(data: String) -> void:
	if data.is_empty():
		return
	_send_json({"type": "input", "data": data})


func _handle_pty_message(raw: String) -> void:
	var parsed: Variant = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var msg: Dictionary = parsed
	if msg.get("type", "") == "screen":
		var sh := str(msg.get("shell", _shell_name))
		if sh != _shell_name:
			_shell_name = sh
			_update_status()
		if is_instance_valid(_screen):
			_screen.text = str(msg.get("bbcode", ""))


func _on_screen_resized() -> void:
	_send_resize()


func _send_resize() -> void:
	if not is_instance_valid(_screen) or _mono_font == null:
		return
	var char_size := _mono_font.get_string_size("W", HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
	var line_h := maxf(_mono_font.get_height(FONT_SIZE) + 2.0, float(FONT_SIZE + 3))
	var char_w := maxf(char_size.x, 7.5)
	var new_cols := clampi(int(_screen.size.x / char_w) - 1, 30, 260)
	var new_rows := clampi(int(_screen.size.y / line_h), 6, 100)
	if new_cols != _cols or new_rows != _rows:
		_cols = new_cols
		_rows = new_rows
		_send_json({"type": "resize", "cols": _cols, "rows": _rows})


func _set_writing_text(active: bool) -> void:
	if is_inside_tree() and get_tree().current_scene != null:
		if "is_writing_text" in get_tree().current_scene:
			get_tree().current_scene.is_writing_text = active


func _on_screen_focus_entered() -> void:
	_set_writing_text(true)
	var style := _screen_panel.get_theme_stylebox("panel") as StyleBoxFlat
	if style != null:
		style.border_color = Color(0.38, 0.69, 0.94, 1.0)


func _on_screen_focus_exited() -> void:
	_set_writing_text(false)
	var style := _screen_panel.get_theme_stylebox("panel") as StyleBoxFlat
	if style != null:
		style.border_color = Color(0.22, 0.26, 0.34, 1.0)


func _on_screen_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		_screen.grab_focus()
		return

	if event is InputEventKey and event.pressed:
		var key := event as InputEventKey

		# Paste: Ctrl+Shift+V
		if key.ctrl_pressed and key.shift_pressed and key.keycode == KEY_V:
			var clip := DisplayServer.clipboard_get()
			if not clip.is_empty():
				_send_input(clip)
			accept_event()
			return

		# Copy selection: Ctrl+Shift+C
		if key.ctrl_pressed and key.shift_pressed and key.keycode == KEY_C:
			var sel := _screen.get_selected_text()
			if not sel.is_empty():
				DisplayServer.clipboard_set(sel)
			accept_event()
			return

		var seq := _key_event_to_ansi(key)
		if not seq.is_empty():
			_send_input(seq)
			accept_event()


func _key_event_to_ansi(key: InputEventKey) -> String:
	# Ctrl+A .. Ctrl+Z
	if key.ctrl_pressed and not key.alt_pressed:
		if key.keycode >= KEY_A and key.keycode <= KEY_Z:
			return String.chr(key.keycode - KEY_A + 1)
		if key.keycode == KEY_BRACKETLEFT:
			return "\u001b"
		if key.keycode == KEY_BACKSLASH:
			return "\u001c"
		if key.keycode == KEY_BRACKETRIGHT:
			return "\u001d"

	match key.keycode:
		KEY_ENTER, KEY_KP_ENTER:
			return "\r"
		KEY_BACKSPACE:
			return "\u007f"
		KEY_TAB:
			return "\u001b[Z" if key.shift_pressed else "\t"
		KEY_ESCAPE:
			return "\u001b"
		KEY_UP:
			return "\u001b[A"
		KEY_DOWN:
			return "\u001b[B"
		KEY_RIGHT:
			return "\u001b[C"
		KEY_LEFT:
			return "\u001b[D"
		KEY_HOME:
			return "\u001b[H"
		KEY_END:
			return "\u001b[F"
		KEY_DELETE:
			return "\u001b[3~"
		KEY_PAGEUP:
			return "\u001b[5~"
		KEY_PAGEDOWN:
			return "\u001b[6~"
		KEY_INSERT:
			return "\u001b[2~"

	if key.unicode > 0:
		var ch := String.chr(key.unicode)
		if key.alt_pressed:
			return "\u001b" + ch
		return ch
	return ""


func _on_bridge_peers_changed(_count: int) -> void:
	_update_status()


func _update_status() -> void:
	if not is_instance_valid(_status_label):
		return
	var pty_state := _shell_name if _ws_connected else "connecting..."
	_status_label.text = "PTY: %s  |  Bridge: %s:%d (%d)" % [
		pty_state,
		AgentBridge.get_host(),
		AgentBridge.get_port(),
		AgentBridge.get_peer_count(),
	]


func _on_popout_pressed() -> void:
	if is_instance_valid(_popup_window):
		_popup_window.remove_child(self)
		if is_instance_valid(_dock_parent):
			_dock_parent.add_child(self)
		_popup_window.queue_free()
		_popup_window = null
		_popout_btn.text = "Pop Out"
		call_deferred("_send_resize")
		return

	_dock_parent = get_parent()
	if _dock_parent == null:
		return
	_dock_parent.remove_child(self)

	_popup_window = Window.new()
	_popup_window.title = "Pixelorama — Interactive Terminal"
	_popup_window.size = Vector2i(900, 540)
	_popup_window.min_size = Vector2i(480, 280)
	_popup_window.close_requested.connect(_on_popout_pressed)
	Global.control.add_child(_popup_window)
	_popup_window.add_child(self)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_popup_window.popup_centered()
	_popout_btn.text = "Dock Back"
	call_deferred("_send_resize")
	_screen.grab_focus()
