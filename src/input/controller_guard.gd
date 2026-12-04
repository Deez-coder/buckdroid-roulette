## BuckdroidPad - original code, part of Buckdroid Roulette.
##
## Keeps the game's own controller support from getting stuck, and adds a "find" button.
##
## The game's controller code (ControllerManager / MP_ControllerManager, read from the user's copy) can end up in states
## it never leaves on its own (user report: controller input stopped working once, no logs):
##   - Nothing focused while the controller is in use. The game picks a control for the d-pad only when it switches
##     into controller mode (a one-shot latch) or when one of its screens asks for it, so when that control is hidden,
##     freed or the focus is taken away, the d-pad has nothing to move from until the mouse or a touch is used. Here a
##     d-pad / stick press with nothing usable focused selects a control instead (that press only selects).
##   - previousFocus pointing at a freed control: the game's next switch into controller mode then stops with a script
##     error on every press. It is cleared here once the control is gone.
##   - Free look held forever: the game ends free look only when it sees the release of "free look toggle", and only
##     while its player is active. A release lost to a scene change, the app going to the background or a controller
##     unplugged mid-press left the camera captured and MP_ControllerManager.checkingForInput false, so the game stopped
##     switching between controller and mouse. Free look is ended here when the action has not been held for a moment,
##     and checkingForInput is turned back on when no free look is running.
##   - A stick held when a controller is unplugged or the app is left: Godot sends no "back to centre", so the game kept
##     the last stick value. Centred here.
##   - Taps and clicks dead after the in-game menu (multiplayer; tester reports: touch stopped working in a match while
##     the on-screen buttons kept working, v1 after a revive, Niko's 1.0.6 log). The game turns its mouse picking off
##     when the menu opens with the "exit game" key and back on only when the same key closes it
##     (MP_UserInstanceProperties._unhandled_input); its CONTINUE button closes the menu without turning picking back on
##     (MP_InteractionIntermediary "continue button"), so after it nothing under the pointer was ever picked. Touch
##     players close the menu with CONTINUE. The controller path does not use mouse picking, hence "buttons work". Here:
##     menu closed but picking off -> picking back on (SetMouseRaycast(true), what the key would have done).
##
## Find button: Select / View / Back on a controller (JOY_BUTTON_BACK, unused by the game), F on a keyboard, and FIND
## among the on-screen buttons (TouchPad sends the same joypad button). It makes the game highlight something usable:
## the control it had selected, or the shotgun, or the first lobby button, or the usable control nearest the screen
## centre. The game draws its own selection (its brackets and hover) for it, as if the d-pad had moved there.
extends Node

const FIND_BUTTON := JOY_BUTTON_BACK
const FIND_KEY := KEY_F
const LOOK_ACTION := &"free look toggle"
const LOOK_LOST_AFTER := 0.5        # seconds free look may run without the action held before it is ended
const CHECK_EVERY := 0.25           # seconds between the stuck-state checks
const RESCAN_EVERY := 3.0           # seconds between looks for the game's controller nodes while a scene runs
const NAV_ACTIONS := [&"ui_up", &"ui_down", &"ui_left", &"ui_right"]

var _scene: Node
var _managers: Array = []          # ControllerManager / MP_ControllerManager nodes in the current scene
var _looks: Array = []             # MP_UserCameraLook nodes
var _lobby_ui: Node                # MP_LobbyUI (GetFirstUIFocus)
var _rescan_in := 0.0
var _check_in := 0.0
var _look_unheld := {}             # look node instance id -> seconds running without the action held
var _find_free := true             # false if the game's input map uses the find button / key itself
var finds := 0                     # for the test driver
var recoveries := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	Input.joy_connection_changed.connect(_on_joy_connection)
	for action in InputMap.get_actions():
		if String(action).begins_with("ui_") and action != &"ui_cancel":
			continue
		for e in InputMap.action_get_events(action):
			if (e is InputEventJoypadButton and e.button_index == FIND_BUTTON) or (e is InputEventKey and (e.keycode == FIND_KEY or e.physical_keycode == FIND_KEY)):
				push_warning("Buckdroid: the game binds the find button itself (%s); find stays on the on-screen button only" % action)
				_find_free = false


func _process(delta: float) -> void:
	var scene := get_tree().current_scene
	if scene != _scene:
		_scene = scene
		_managers.clear()
		_looks.clear()
		_lobby_ui = null
		_look_unheld.clear()
		_rescan_in = 0.5
	_rescan_in -= delta
	if _rescan_in <= 0.0 and is_instance_valid(scene):
		_rescan_in = RESCAN_EVERY
		_scan(scene)
	_check_in -= delta
	if _check_in <= 0.0:
		_check_stuck(CHECK_EVERY - _check_in)
		_check_in = CHECK_EVERY


func _scan(scene: Node) -> void:
	_managers.clear()
	_looks.clear()
	_lobby_ui = null
	var stack: Array[Node] = [scene]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var sc: Script = n.get_script()
		if sc:
			match sc.resource_path.get_file():
				"ControllerManager.gd", "MP_ControllerManager.gd":
					_managers.append(n)
				"MP_UserCameraLook.gd":
					_looks.append(n)
				"MP_LobbyUI.gd":
					_lobby_ui = n
		stack.append_array(n.get_children())


# --- stuck states ---------------------------------------------------------------------------------------------------

func _check_stuck(dt: float) -> void:
	var any_look := false
	for look in _looks:
		if not is_instance_valid(look):
			continue
		var id: int = look.get_instance_id()
		if look.get("looking_active") and not Input.is_action_pressed(LOOK_ACTION):
			_look_unheld[id] = float(_look_unheld.get(id, 0.0)) + dt
			if _look_unheld[id] >= LOOK_LOST_AFTER:
				push_warning("Buckdroid: free look was still on without its button held; ended it")
				look.call(&"EndCameraLook")
				_look_unheld.erase(id)
				recoveries += 1
		else:
			_look_unheld.erase(id)
		if look.get("looking_active"):
			any_look = true
		_check_picking(look.get("properties"))
	for m in _managers:
		if not is_instance_valid(m):
			continue
		var prev = m.get("previousFocus")
		if prev != null and (not is_instance_valid(prev) or not prev.is_inside_tree()):
			m.set("previousFocus", null)
			recoveries += 1
		# Only the multiplayer free look turns this off for a while; the single-player key rebinding menu also does,
		# for as long as it waits for a key, so leave the single-player manager alone.
		if not any_look and m.get("checkingForInput") == false and m.get_script().resource_path.get_file() == "MP_ControllerManager.gd":
			m.set("checkingForInput", true)
			recoveries += 1


func _check_picking(props) -> void:
	if props == null or not is_instance_valid(props) or not props.get("is_active"):
		return
	var ray = props.get("mouse_raycast")
	var inter = props.get("intermediary")
	var menu = inter.get("ingame_lobby_ui") if inter else null
	if ray == null or menu == null or menu.get("viewing_ui") or ray.get("getting_selection") != false:
		return
	print("[buckdroid] the game's mouse picking was still off after its menu closed; turned it back on")
	ray.call(&"SetMouseRaycast", true)
	recoveries += 1


func _on_joy_connection(device: int, connected: bool) -> void:
	if not connected:
		_centre_sticks(device)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN or what == NOTIFICATION_APPLICATION_RESUMED:
		for device in Input.get_connected_joypads():
			_centre_sticks(device, true)


func _centre_sticks(device: int, only_if_centred := false) -> void:
	for axis in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y, JOY_AXIS_RIGHT_X, JOY_AXIS_RIGHT_Y]:
		if only_if_centred and absf(Input.get_joy_axis(device, axis)) > 0.2:
			continue
		var e := InputEventJoypadMotion.new()
		e.device = device
		e.axis = axis
		e.axis_value = 0.0
		Input.parse_input_event(e)


# --- focus recovery and the find button ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	if _is_find(event):
		get_viewport().set_input_as_handled()
		find.call_deferred()   # after the game's own handling of this press (it switches into controller mode)
		return
	if not _is_nav(event) or not _controller_in_use() or _usable(get_viewport().gui_get_focus_owner()):
		return
	if _typing() or _lobby_code_panel_open():
		return
	var target := _pick_target()
	if target:
		target.grab_focus()
		recoveries += 1
		get_viewport().set_input_as_handled()


func _is_find(event: InputEvent) -> bool:
	if event is InputEventJoypadButton:
		return event.button_index == FIND_BUTTON and (_find_free or event.device == 15)
	if event is InputEventKey and _find_free and not _typing():
		return event.keycode == FIND_KEY or event.physical_keycode == FIND_KEY
	return false


func _is_nav(event: InputEvent) -> bool:
	if event is InputEventJoypadMotion:
		return absf(event.axis_value) > 0.5 and event.axis <= JOY_AXIS_LEFT_Y
	if event is InputEventJoypadButton or event is InputEventKey:
		for a in NAV_ACTIONS:
			if event.is_action(a):
				return true
	return false


func _lobby_code_panel_open() -> bool:
	var boot := get_node_or_null(^"/root/BuckdroidBoot")
	var panel = boot.get("_panel") if boot else null
	return panel != null and is_instance_valid(panel) and panel.visible


func _typing() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f is LineEdit or f is TextEdit


## Highlights something usable now; returns what was highlighted.
func find() -> Control:
	finds += 1
	var current := get_viewport().gui_get_focus_owner()
	if _typing():
		return null
	_set_controller_mode()
	var target: Control = current if _usable(current) else _pick_target()
	if target == null:
		var toast := get_node_or_null(^"/root/BuckdroidToast")
		if toast:
			toast.show_text("Nothing to select right now", 1.5)
		return null
	if target == current:
		target.release_focus()   # focus again, so the game draws its selection again (focus_entered)
	target.grab_focus()
	return target


func _set_controller_mode() -> void:
	# What the game itself does on a controller button press (its _input), for a find from a keyboard.
	for m in _managers:
		if not is_instance_valid(m):
			continue
		var cursor = m.get("cursor")
		if cursor and not cursor.get("controller_active"):
			cursor.set("controller_active", true)
			if cursor.has_method(&"SetCursor"):
				cursor.call(&"SetCursor", cursor.get("cursor_visible"), false)


func _controller_in_use() -> bool:
	for m in _managers:
		if is_instance_valid(m):
			var cursor = m.get("cursor")
			if cursor and cursor.get("controller_active"):
				return true
	return false


func _usable(c) -> bool:
	if c == null or not is_instance_valid(c) or not (c is Control) or not c.is_inside_tree() or not c.is_visible_in_tree():
		return false
	if c.focus_mode == Control.FOCUS_NONE or (c is BaseButton and c.disabled) or c is LineEdit or c is TextEdit:
		return false
	var n: Node = c
	while n:                                   # our own overlays (chat, voice, lobby code) are not game objects
		if n.get_parent() == get_tree().root and String(n.name).begins_with("Buckdroid"):
			return false
		n = n.get_parent()
	return true


func _pick_target() -> Control:
	# 1. what the game had selected last
	for m in _managers:
		if is_instance_valid(m) and _usable(m.get("previousFocus")):
			return m.get("previousFocus")
	# 2. the shotgun (multiplayer: the active player's, single player: the round manager's)
	if is_instance_valid(_scene):
		for p in _scene.find_children("*", "", true, false):
			var sc: Script = p.get_script()
			if sc == null:
				continue
			var file := sc.resource_path.get_file()
			if file == "MP_UserInstanceProperties.gd" and p.get("is_active") and _usable(p.get("btn_shotgun")):
				return p.get("btn_shotgun")
			if file == "RoundManager.gd" and _usable(p.get("deskUI_shotgun")):
				return p.get("deskUI_shotgun")
	# 3. the lobby's first button
	if is_instance_valid(_lobby_ui) and _lobby_ui.has_method(&"GetFirstUIFocus"):
		var first = _lobby_ui.call(&"GetFirstUIFocus")
		if _usable(first):
			return first
	# 4. the usable control nearest the screen centre
	var centre := get_viewport().get_visible_rect().get_center()
	var best: Control = null
	var best_d := INF
	if is_instance_valid(_scene):
		for c in _scene.find_children("*", "Control", true, false):
			if _usable(c):
				var d: float = c.get_global_rect().get_center().distance_squared_to(centre)
				if d < best_d:
					best_d = d
					best = c
	return best
