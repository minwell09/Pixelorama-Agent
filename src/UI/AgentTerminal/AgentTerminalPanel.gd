class_name AgentTerminalPanel
extends VBoxContainer

## Built-in Terminal & AI Agent Console for Pixelorama.
## Supports:
## - Running OS shell commands (Linux/macOS bash, Windows cmd) in a background thread
## - Persistent working directory via `cd`
## - Command history (Up / Down arrow keys)
## - Direct AgentBridge slash commands (/ping, /info, /new, /rpc, /help, etc.)
## - Live WebSocket JSON-RPC activity stream from connected AI Agents / MCP clients
## - Pop-out floating Window mode

var _cwd := ""
var _history: Array[String] = []
var _history_idx := -1
var _worker_thread: Thread = null
var _running_cmd := false
var _popup_window: Window = null
var _dock_parent: Node = null

var _status_label: Label
var _cwd_label: Label
var _output: RichTextLabel
var _input: LineEdit
var _run_btn: Button
var _popout_btn: Button


func _init() -> void:
	name = "Agent Terminal"
	custom_minimum_size = Vector2(280, 180)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL


func _ready() -> void:
	_cwd = ProjectSettings.globalize_path("res://")
	if _cwd.ends_with("/") and _cwd.length() > 1:
		_cwd = _cwd.substr(0, _cwd.length() - 1)

	_build_ui()
	_connect_bridge_signals()

	_append_line("[color=#61AFEF][b]Pixelorama Agent Terminal[/b][/color] — ready.")
	_append_line(
		"[color=#98C379]Bridge:[/color] ws://%s:%d  |  Type [color=#E5C07B]/help[/color] for Pixelorama RPC commands or run any OS shell command."
		% [AgentBridge.get_host(), AgentBridge.get_port()]
	)
	_update_status()


func _exit_tree() -> void:
	if _worker_thread != null and _worker_thread.is_started():
		_worker_thread.wait_to_finish()
	if is_instance_valid(_popup_window):
		_popup_window.queue_free()


func _build_ui() -> void:
	# Header toolbar
	var toolbar := HBoxContainer.new()
	toolbar.add_theme_constant_override("separation", 6)
	add_child(toolbar)

	_status_label = Label.new()
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.clip_text = true
	toolbar.add_child(_status_label)

	var demo_btn := Button.new()
	demo_btn.text = "Knight Demo"
	demo_btn.tooltip_text = "Run agent_mcp/demo_knight.py"
	demo_btn.pressed.connect(_on_run_demo_pressed)
	toolbar.add_child(demo_btn)

	var clear_btn := Button.new()
	clear_btn.text = "Clear"
	clear_btn.pressed.connect(_on_clear_pressed)
	toolbar.add_child(clear_btn)

	_popout_btn = Button.new()
	_popout_btn.text = "Pop Out"
	_popout_btn.tooltip_text = "Open Terminal in a separate floating window"
	_popout_btn.pressed.connect(_on_popout_pressed)
	toolbar.add_child(_popout_btn)

	# Current working directory bar
	_cwd_label = Label.new()
	_cwd_label.text = "cwd: %s" % _cwd
	_cwd_label.clip_text = true
	_cwd_label.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	add_child(_cwd_label)

	# Dark terminal output panel
	var output_panel := PanelContainer.new()
	output_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	output_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.11, 1.0)
	style.border_color = Color(0.20, 0.23, 0.29, 1.0)
	style.set_border_width_all(1)
	style.set_content_margin_all(6)
	output_panel.add_theme_stylebox_override("panel", style)
	add_child(output_panel)

	_output = RichTextLabel.new()
	_output.bbcode_enabled = true
	_output.scroll_following = true
	_output.selection_enabled = true
	_output.context_menu_enabled = true
	_output.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_output.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_output.add_theme_color_override("default_color", Color(0.86, 0.89, 0.94))
	var mono_font := SystemFont.new()
	mono_font.font_names = PackedStringArray(["JetBrains Mono", "Fira Code", "DejaVu Sans Mono", "Consolas", "Courier New", "monospace"])
	_output.add_theme_font_override("normal_font", mono_font)
	_output.add_theme_font_override("bold_font", mono_font)
	_output.add_theme_font_size_override("normal_font_size", 13)
	_output.add_theme_font_size_override("bold_font_size", 13)
	output_panel.add_child(_output)

	# Command input bar
	var input_row := HBoxContainer.new()
	input_row.add_theme_constant_override("separation", 6)
	add_child(input_row)

	var prompt_lbl := Label.new()
	prompt_lbl.text = "$"
	prompt_lbl.add_theme_color_override("font_color", Color(0.38, 0.82, 0.50))
	input_row.add_child(prompt_lbl)

	_input = LineEdit.new()
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.placeholder_text = "Enter shell command or /help for Pixelorama RPC..."
	_input.add_theme_font_override("font", mono_font)
	_input.add_theme_font_size_override("font_size", 13)
	_input.text_submitted.connect(_on_command_submitted)
	_input.gui_input.connect(_on_input_gui_input)
	_input.focus_entered.connect(_on_input_focus_entered)
	_input.focus_exited.connect(_on_input_focus_exited)
	input_row.add_child(_input)

	_run_btn = Button.new()
	_run_btn.text = "Run"
	_run_btn.pressed.connect(func(): _on_command_submitted(_input.text))
	input_row.add_child(_run_btn)


func _connect_bridge_signals() -> void:
	if not AgentBridge.rpc_logged.is_connected(_on_bridge_rpc_logged):
		AgentBridge.rpc_logged.connect(_on_bridge_rpc_logged)
	if not AgentBridge.peer_count_changed.is_connected(_on_peer_count_changed):
		AgentBridge.peer_count_changed.connect(_on_peer_count_changed)


func _set_writing_text(active: bool) -> void:
	if is_inside_tree() and get_tree().current_scene != null:
		if "is_writing_text" in get_tree().current_scene:
			get_tree().current_scene.is_writing_text = active


func _on_input_focus_entered() -> void:
	_set_writing_text(true)


func _on_input_focus_exited() -> void:
	_set_writing_text(false)


func _on_input_gui_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_UP and not _history.is_empty():
			if _history_idx == -1:
				_history_idx = _history.size() - 1
			elif _history_idx > 0:
				_history_idx -= 1
			_input.text = _history[_history_idx]
			_input.caret_column = _input.text.length()
			accept_event()
		elif event.keycode == KEY_DOWN and not _history.is_empty():
			if _history_idx != -1:
				_history_idx += 1
				if _history_idx >= _history.size():
					_history_idx = -1
					_input.text = ""
				else:
					_input.text = _history[_history_idx]
					_input.caret_column = _input.text.length()
			accept_event()


func _update_status() -> void:
	if not is_instance_valid(_status_label):
		return
	var state_str := "ON" if AgentBridge.is_listening() else "OFF"
	_status_label.text = "WS %s (%s:%d | clients: %d)" % [
		state_str,
		AgentBridge.get_host(),
		AgentBridge.get_port(),
		AgentBridge.get_peer_count(),
	]


func _on_peer_count_changed(_count: int) -> void:
	_update_status()


func _on_bridge_rpc_logged(direction: String, summary: String) -> void:
	var color := "#56B6C2" if direction == "IN" else "#98C379"
	if direction == "ERR":
		color = "#E06C75"
	_append_line("[color=%s][RPC %s][/color] %s" % [color, direction, _escape_bbcode(summary)])


func _escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")


func _append_line(bbcode_text: String) -> void:
	if is_instance_valid(_output):
		_output.append_text(bbcode_text + "\n")


func _on_clear_pressed() -> void:
	if is_instance_valid(_output):
		_output.clear()


func _on_run_demo_pressed() -> void:
	var mcp_dir := _cwd.path_join("agent_mcp")
	if DirAccess.dir_exists_absolute(mcp_dir):
		_on_command_submitted("cd \"%s\" && uv run python demo_knight.py" % mcp_dir)
	else:
		_on_command_submitted("uv run python agent_mcp/demo_knight.py")


func _on_popout_pressed() -> void:
	if is_instance_valid(_popup_window):
		# Dock back
		_popup_window.remove_child(self)
		if is_instance_valid(_dock_parent):
			_dock_parent.add_child(self)
		_popup_window.queue_free()
		_popup_window = null
		_popout_btn.text = "Pop Out"
		return

	_dock_parent = get_parent()
	if _dock_parent == null:
		return
	_dock_parent.remove_child(self)

	_popup_window = Window.new()
	_popup_window.title = "Pixelorama — Agent Terminal"
	_popup_window.size = Vector2i(760, 440)
	_popup_window.min_size = Vector2i(400, 240)
	_popup_window.close_requested.connect(_on_popout_pressed)
	Global.control.add_child(_popup_window)
	_popup_window.add_child(self)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_popup_window.popup_centered()
	_popout_btn.text = "Dock Back"


func _on_command_submitted(raw_cmd: String) -> void:
	var cmd := raw_cmd.strip_edges()
	if cmd.is_empty():
		return
	_input.clear()
	if _history.is_empty() or _history[-1] != cmd:
		_history.append(cmd)
	_history_idx = -1

	_append_line("[color=#61AFEF]$[/color] [b]%s[/b]" % _escape_bbcode(cmd))

	if cmd == "clear" or cmd == "/clear":
		_on_clear_pressed()
		return
	if cmd.begins_with("/"):
		_handle_slash_command(cmd)
		return
	if cmd == "cd" or cmd.begins_with("cd "):
		_handle_cd(cmd)
		return

	_run_shell_command_async(cmd)


func _handle_cd(cmd: String) -> void:
	var target := cmd.substr(2).strip_edges().trim_prefix("\"").trim_suffix("\"")
	if target.is_empty():
		target = OS.get_environment("HOME")
		if target.is_empty():
			target = ProjectSettings.globalize_path("res://")
	var next_path := target if target.is_absolute_path() else _cwd.path_join(target)
	next_path = next_path.simplify_path()
	if DirAccess.dir_exists_absolute(next_path):
		_cwd = next_path
		_cwd_label.text = "cwd: %s" % _cwd
	else:
		_append_line("[color=#E06C75]cd: no such directory: %s[/color]" % _escape_bbcode(next_path))


func _handle_slash_command(cmd: String) -> void:
	var parts := cmd.split(" ", false)
	var verb := parts[0].to_lower()
	match verb:
		"/help":
			_append_line("[color=#E5C07B]Built-in Pixelorama Agent Commands:[/color]")
			_append_line("  /ping                        — Check AgentBridge status")
			_append_line("  /info                        — Show active project info")
			_append_line("  /new <name> <w> <h>          — Create new project")
			_append_line("  /rect <x> <y> <w> <h> <#hex> — Draw filled rectangle")
			_append_line("  /shade [light_dir]           — Apply pixel-art auto shading")
			_append_line("  /outline [#hex]              — Apply pixel-art auto outline")
			_append_line("  /undo  |  /redo              — Undo / Redo last action")
			_append_line("  /rpc <method> [json_params]  — Call any AgentBridge JSON-RPC method")
			_append_line("  /clear                       — Clear terminal output")
			_append_line("  (Any other text runs directly in your OS shell!)")
		"/ping":
			_print_rpc_result(AgentBridge.execute_local_rpc("ping", {}))
		"/info":
			_print_rpc_result(AgentBridge.execute_local_rpc("get_project_info", {}))
		"/undo":
			_print_rpc_result(AgentBridge.execute_local_rpc("undo", {}))
		"/redo":
			_print_rpc_result(AgentBridge.execute_local_rpc("redo", {}))
		"/new":
			var p_name := parts[1] if parts.size() >= 2 else "agent_sprite"
			var w := int(parts[2]) if parts.size() >= 3 else 32
			var h := int(parts[3]) if parts.size() >= 4 else 32
			_print_rpc_result(AgentBridge.execute_local_rpc("create_project", {"name": p_name, "width": w, "height": h}))
		"/rect":
			if parts.size() < 6:
				_append_line("[color=#E06C75]Usage: /rect <x> <y> <w> <h> <#RRGGBBAA>[/color]")
				return
			_print_rpc_result(AgentBridge.execute_local_rpc("draw_rect", {
				"x": int(parts[1]),
				"y": int(parts[2]),
				"width": int(parts[3]),
				"height": int(parts[4]),
				"color": parts[5],
			}))
		"/shade":
			var dir := parts[1] if parts.size() >= 2 else "top_left"
			_print_rpc_result(AgentBridge.execute_local_rpc("auto_shading", {"light_dir": dir}))
		"/outline":
			var col := parts[1] if parts.size() >= 2 else "#141013FF"
			_print_rpc_result(AgentBridge.execute_local_rpc("auto_outline", {"color": col}))
		"/rpc":
			if parts.size() < 2:
				_append_line("[color=#E06C75]Usage: /rpc <method> [json_params][/color]")
				return
			var method := parts[1]
			var params := {}
			var space_idx := cmd.find(method) + method.length()
			var rest := cmd.substr(space_idx).strip_edges()
			if not rest.is_empty():
				var parsed: Variant = JSON.parse_string(rest)
				if typeof(parsed) == TYPE_DICTIONARY:
					params = parsed
				else:
					_append_line("[color=#E06C75]Invalid JSON params: %s[/color]" % _escape_bbcode(rest))
					return
			_print_rpc_result(AgentBridge.execute_local_rpc(method, params))
		_:
			_append_line("[color=#E06C75]Unknown command: %s (try /help)[/color]" % _escape_bbcode(verb))


func _print_rpc_result(res: Dictionary) -> void:
	if res.has("_error"):
		_append_line("[color=#E06C75]Error: %s[/color]" % _escape_bbcode(str(res["_error"])))
	else:
		_append_line("[color=#98C379]%s[/color]" % _escape_bbcode(JSON.stringify(res)))


func _run_shell_command_async(cmd: String) -> void:
	if _running_cmd:
		_append_line("[color=#E5C07B]A command is already running. Please wait for it to finish.[/color]")
		return
	if _worker_thread != null and _worker_thread.is_started():
		_worker_thread.wait_to_finish()

	_running_cmd = true
	_run_btn.disabled = true
	var captured_cwd := _cwd

	_worker_thread = Thread.new()
	_worker_thread.start(func():
		var output := []
		var exit_code := -1
		if OS.get_name() == "Windows":
			var win_cmd := "cd /d \"%s\" && %s" % [captured_cwd, cmd]
			exit_code = OS.execute("cmd.exe", ["/C", win_cmd], output, true)
		else:
			var unix_cmd := "cd \"%s\" && %s" % [captured_cwd.replace("\"", "\\\""), cmd]
			exit_code = OS.execute("/bin/bash", ["-lc", unix_cmd], output, true)
		call_deferred("_on_shell_command_finished", exit_code, output)
	)


func _on_shell_command_finished(exit_code: int, output: Array) -> void:
	if _worker_thread != null and _worker_thread.is_started():
		_worker_thread.wait_to_finish()
	_running_cmd = false
	if is_instance_valid(_run_btn):
		_run_btn.disabled = false

	for chunk in output:
		var text := str(chunk).strip_edges(false, true)
		if not text.is_empty():
			_append_line(_escape_bbcode(text))

	if exit_code != 0:
		_append_line("[color=#E06C75][exit code: %d][/color]" % exit_code)
