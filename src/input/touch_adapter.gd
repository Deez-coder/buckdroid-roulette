## BuckdroidTouch - original code, part of Buckdroid Roulette.
##
## Turns touches into the mouse events the game was written for. Two modes (controls.ini: touch_mode):
##
## direct (default): the game is clicked where the finger touches. The game picks what is under the pointer over two
##   frames (a camera raycast, then the interaction lookup) and only acts on a click if something was already under
##   the pointer, while Godot's built-in touch emulation sends move and press together, so every tap on a 3D object
##   missed. Here the pointer moves first, the press follows HOVER_FRAMES frames later, and the release always
##   follows its press. (input_devices/pointing/emulate_mouse_from_touch is turned off by the installer.)
##
## relative: works like a laptop trackpad. Dragging moves an on-screen cursor (controls.ini: cursor_speed); a quick
##   tap without movement clicks where the cursor is. The cursor is drawn with the game's own cursor images (pointer,
##   hover, invalid) taken from its CursorManager, follows the game's own show/hide state, and switches to the hover
##   image the same way the game's InteractionManager decides it. If those aren't available it uses the project's
##   default cursor image.
##
## Both modes: "press any button" screens. Some game screens continue on any key press that reaches
## _unhandled_input (e.g. the end-of-run stats). A tap becomes a mouse click that the screen's UI overlay consumes,
## so the screen never saw it. While such a screen is waiting, a tap also sends a harmless InputEventAction
## ("buckdroid_any_button") that the UI ignores. Only the screens listed in ANY_BUTTON_SCREENS get it, because other
## screens (the key-rebinding menu) would capture it.
##
## Direct mode: bigger hit areas (controls.ini: tap_assist = on | off, default off). If a tap lands on nothing the
##   game can use, the nearest usable object within ASSIST_RADII is tapped instead, found with the same kind of camera
##   raycast the game uses. Small items and buttons get easier to hit with a finger.
##
## Only the first finger acts as the mouse.
##
## Look around (multiplayer free look): on PC it is the right mouse button held while moving the mouse. Here two fingers
## on the screen hold it (InputEventAction "free look toggle"), and their movement becomes the mouse movement; lifting
## them lets the game turn the camera back as it does on PC. A first finger's tap that has not happened yet is dropped;
## the remaining finger does nothing until all fingers are up. controls.ini look_speed (0.25 - 3, default 1.0).
extends Node

const HOVER_FRAMES := 3            # direct mode: frames between the pointer move and the press (50 ms at 60 fps)
const TAP_SLOP := 8.0              # relative mode: movement (base pixels) below which a touch counts as a tap
const TAP_TIME_MS := 350           # relative mode: longest touch that still counts as a tap
const ANY_BUTTON_ACTION := &"buckdroid_any_button"
## script file -> property that is true while that screen waits for "any button"
const ANY_BUTTON_SCREENS := {"EndingManager.gd": "waitingForInput"}
const CURSOR_HOTSPOTS := {"point": Vector2(12, 0), "hover": Vector2(9, 0), "invalid": Vector2(12, 0)}
const ASSIST_RADII := [10.0, 20.0, 32.0]             # base pixels (the game draws at 960x540)
const ASSIST_DIRECTIONS := 12

var mode := "direct"
var cursor_speed := 1.0           # controls.ini cursor_speed: cursor movement per finger movement (0.25 - 4)
var cursor_size := 1.0            # controls.ini cursor_size: cursor image scale (0.5 - 3)
var tap_assist := false           # controls.ini tap_assist
var look_speed := 1.0             # controls.ini look_speed

const LOOK_ACTION := &"free look toggle"
const LOOK_SCALE := 1.0           # base pixels of finger movement -> game mouse units (the game turns 0.25 degree each); doubled after playtest
var _touching := {}               # finger index -> position
var _look := false
var _look_accum := Vector2.ZERO
var _look_suppress := false       # after a look: ignore the fingers until all are up

var _queue: Array = []             # [{frames_left: int, event: InputEvent}]
var _finger_down := false
var _press_sent := false
var _release_pending: InputEvent = null
var _last_pos := Vector2.ZERO
var _debug := OS.get_cmdline_user_args().has("--bd-touch-debug")
var _overlay_touch := false       # the finger went down on one of our own boxes (BuckdroidChat.consume_tap)
var _rel_scroll := false          # trackpad mode: the finger went down on the chat's message list and scrolls it
var _touch_time := {}             # finger index -> last time (ms) a touch or drag of it arrived
const STALE_FINGER_MS := 3000     # a remembered finger silent this long when another goes down: its lift was lost

# relative mode
var _cursor := Vector2(480, 270)   # game base coordinates
var _rel_start_ms := 0
var _rel_moved := 0.0

# game nodes found as they enter the tree
var _any_screens: Array[Node] = []
var _cursor_manager: Node = null
var _interaction_manager: Node = null
var _raycast_camera: Camera3D = null  # the game's MouseRaycast camera

# cursor overlay
var _layer: CanvasLayer
var _cursor_rect: TextureRect
var _cursor_log_state := ""        # diagnostics: the last logged reason for the trackpad cursor's visibility
var _cursor_log_time := 0.0
var _fallback_texture: Texture2D
var _fallback_hotspot := Vector2.ZERO


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000       # run before the game's _process so queued events land at the start of a frame
	if not InputMap.has_action(ANY_BUTTON_ACTION):
		InputMap.add_action(ANY_BUTTON_ACTION)
	get_tree().node_added.connect(_on_node_added)
	_build_cursor_overlay()
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	if settings:
		settings.controls_changed.connect(_read_settings)
	_read_settings()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bd-touch-mode="):
			mode = arg.trim_prefix("--bd-touch-mode=")
	print("[buckdroid] touch mode=%s cursor_speed=%.2f cursor_size=%.2f" % [mode, cursor_speed, cursor_size])


func _read_settings() -> void:
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	if settings == null:
		return
	var m: String = settings.get_value("controls", "touch_mode")
	mode = m if m in ["direct", "relative"] else "direct"
	cursor_speed = clampf(settings.get_float("controls", "cursor_speed", 1.0), 0.25, 4.0)
	cursor_size = clampf(settings.get_float("controls", "cursor_size", 1.0), 0.5, 3.0)
	tap_assist = settings.get_value("controls", "tap_assist") == "on"
	look_speed = clampf(settings.get_float("controls", "look_speed", 1.0), 0.25, 3.0)


# --- input ---------------------------------------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if _debug and (event is InputEventScreenTouch or event is InputEventMouseButton):
		print("[bd-touch] in ", event)
	if event is InputEventScreenTouch and event.canceled:
		_reset_touch("touch canceled by the system")
		return
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		_touch_time[event.index] = Time.get_ticks_msec()
	if event is InputEventScreenTouch and event.pressed:
		_drop_stale_touch(event.index)
	if _voice_finger(event):
		return
	if (event is InputEventScreenTouch or event is InputEventScreenDrag) and _handle_look(event):
		return
	if mode == "relative":
		_input_relative(event)
	else:
		_input_direct(event)


## Lost finger lifts (tester reports: touch stopped working at random while the on-screen buttons, which do not come
## through here, kept working). Every per-finger state here waits for that finger's lift: the remembered fingers of the
## two-finger look-around, the chat and trackpad scrolling, the mic's held finger. Android can take a gesture away (the
## notification shade, the back or home gesture, a call, switching apps) and the lift then never arrives: one stale
## finger made every later single tap count as a second finger (a look-around), and after it all fingers were ignored
## "until all are up", for good. Now: a canceled touch or the window losing focus forgets every finger, and a remembered
## finger that has been silent for STALE_FINGER_MS when another goes down is forgotten too.
func _notification(what: int) -> void:
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		if not _touching.is_empty() or _look or _look_suppress or _overlay_touch or _rel_scroll or _finger_down or _voice_index >= 0:
			_reset_touch("the game lost focus")


func _reset_touch(why: String) -> void:
	print("[buckdroid] touch: forgot every finger (%s)" % why)
	if _look:
		_end_look()
	_touching.clear()
	_touch_time.clear()
	_look_suppress = false
	_overlay_touch = false
	_rel_scroll = false
	if _finger_down and _press_sent:
		_queue.append({"frames_left": 0, "event": _button(_last_pos_base(), false)})
	_finger_down = false
	_release_pending = null
	if _voice_index >= 0:
		_voice_index = -1
		var voice := get_node_or_null(^"/root/BuckdroidVoice")
		if voice:
			voice.release()


func _drop_stale_touch(new_index: int) -> void:
	var now := Time.get_ticks_msec()
	var stale := []
	for i in _touching.keys():
		if i != new_index and now - int(_touch_time.get(i, 0)) > STALE_FINGER_MS:
			stale.append(i)
	if _touching.has(new_index) or (_voice_index == new_index) or not stale.is_empty() 			or (new_index == 0 and (_overlay_touch or _rel_scroll)):
		print("[buckdroid] touch: a finger's lift was lost (fingers %s, new %d); forgetting it" % [_touching.keys(), new_index])
	for i in stale:
		_touching.erase(i)
		_touch_time.erase(i)
	if _touching.is_empty():
		_look_suppress = false
		if _look:
			_end_look()
	if new_index == _voice_index:
		_voice_index = -1
		var voice := get_node_or_null(^"/root/BuckdroidVoice")
		if voice:
			voice.release()
	if new_index == 0:                 # the first finger going down again: its earlier scroll ended without a lift
		_overlay_touch = false
		_rel_scroll = false


## A finger put down on the voice chat's mic button belongs to it until it is lifted (hold to talk), in every control
## mode; the game and the look-around never see it.
var _voice_index := -1


func _voice_finger(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		var voice := get_node_or_null(^"/root/BuckdroidVoice")
		if event.pressed:
			if _voice_index < 0 and voice and voice.press_at(event.position):
				_voice_index = event.index
				return true
		elif event.index == _voice_index:
			_voice_index = -1
			if voice:
				voice.release()
			return true
		return false
	return event is InputEventScreenDrag and event.index == _voice_index


## Our own boxes (chat, lobby ID entry) take a tap before the game sees it as a click.
func _overlay_tap(pos: Vector2) -> bool:
	var chat := get_node_or_null(^"/root/BuckdroidChat")
	return chat != null and chat.consume_tap(pos)


func _chat() -> Node:
	return get_node_or_null(^"/root/BuckdroidChat")


func _input_direct(event: InputEvent) -> void:
	if event is InputEventScreenTouch and event.index == 0 and (_overlay_touch or (event.pressed and _overlay_tap(event.position))):
		_overlay_touch = event.pressed
		if event.pressed:
			_chat().overlay_drag(event.position, Vector2.ZERO, true)
		return
	if event is InputEventScreenDrag and event.index == 0 and _overlay_touch:
		_chat().overlay_drag(event.position, event.relative, false)   # dragging the chat's message list scrolls it
		return
	if event is InputEventScreenTouch and event.index == 0:
		if event.pressed:
			_log_match_input_state()
			_finger_down = true
			_press_sent = false
			_release_pending = null
			_move_to(event.position)
			_queue.append({"frames_left": HOVER_FRAMES, "event": _button(event.position, true),
					"base_pos": event.position, "assist": tap_assist})
			_notify_any_button()
		elif _finger_down:
			_finger_down = false
			var release := _button(event.position, false)
			if _press_sent:
				_queue.append({"frames_left": 0, "event": release})
			else:
				_release_pending = release
	elif event is InputEventScreenDrag and event.index == 0:
		_move_to(event.position, event.relative, event.velocity)


func _input_relative(event: InputEvent) -> void:
	# A finger put down on the open chat's message list scrolls it instead of moving the cursor.
	var chat := _chat()
	if event is InputEventScreenTouch and event.index == 0 and event.pressed and chat and chat.on_message_list(event.position):
		_rel_scroll = true
		chat.overlay_drag(event.position, Vector2.ZERO, true)
		return
	if _rel_scroll and event.index == 0 and (event is InputEventScreenTouch or event is InputEventScreenDrag):
		if event is InputEventScreenDrag:
			chat.overlay_drag(event.position, event.relative, false)
		elif not event.pressed:
			_rel_scroll = false
		return
	if event is InputEventScreenTouch and event.index == 0:
		if event.pressed:
			_finger_down = true
			_rel_start_ms = Time.get_ticks_msec()
			_rel_moved = 0.0
		elif _finger_down:
			_finger_down = false
			if _rel_moved < TAP_SLOP and Time.get_ticks_msec() - _rel_start_ms <= TAP_TIME_MS:
				if _overlay_tap(_cursor):
					return
				# The cursor has been resting on its target, so the game already knows what is under it.
				_log_match_input_state()
				_press_sent = false
				_queue.append({"frames_left": 0, "event": _button(_cursor, true)})
				_queue.append({"frames_left": 2, "event": _button(_cursor, false)})
				_notify_any_button()
	elif event is InputEventScreenDrag and event.index == 0:
		_rel_moved += event.relative.length()
		var size := get_viewport().get_visible_rect().size
		_cursor = (_cursor + event.relative * cursor_speed).clamp(Vector2.ZERO, size - Vector2.ONE)
		# With a speed, like a real mouse: the game's controller code switches back from controller to mouse (and shows
		# the cursor again) only on mouse movement with a speed; without it the trackpad cursor stayed hidden for good
		# once anything had put the game in controller mode (tester report: cursor gone in the multiplayer lobby).
		var v: Vector2 = event.velocity * cursor_speed
		if v == Vector2.ZERO:
			v = event.relative * cursor_speed * 60.0
		_move_to(_cursor, event.relative * cursor_speed, v)


## Two fingers: look around (see header). Returns true when the event belongs to a look and must not act as a tap.
func _handle_look(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		if event.pressed:
			_touching[event.index] = event.position
			if _touching.size() >= 2 and not _look and not _look_suppress and InputMap.has_action(LOOK_ACTION):
				_start_look()
				return true
		else:
			_touching.erase(event.index)
			if _look:
				_end_look()
				return true
			if _look_suppress:
				if _touching.is_empty():
					_look_suppress = false
				return true
		return _look or _look_suppress
	if event is InputEventScreenDrag:
		_touching[event.index] = event.position
		if _look:
			_look_accum += event.relative / 2.0   # two fingers: their average movement
			return true
		return _look_suppress
	return false


func _start_look() -> void:
	# The first finger's tap must not happen: drop it if it is still waiting, finish it if it was already pressed.
	_queue = _queue.filter(func(item): return not (item.event is InputEventMouseButton))
	if _press_sent and _finger_down:
		_queue.append({"frames_left": 0, "event": _button(_last_pos_base(), false)})
	_finger_down = false
	_release_pending = null
	_look = true
	_look_accum = Vector2.ZERO
	var a := InputEventAction.new()
	a.action = LOOK_ACTION
	a.pressed = true
	Input.parse_input_event(a)


func _end_look() -> void:
	_look = false
	_look_suppress = not _touching.is_empty()
	var a := InputEventAction.new()
	a.action = LOOK_ACTION
	a.pressed = false
	Input.parse_input_event(a)


func _last_pos_base() -> Vector2:
	return get_tree().root.get_final_transform().affine_inverse() * _last_pos


func _process(_delta: float) -> void:
	if _look and _look_accum != Vector2.ZERO:
		# One movement event a frame (the game keeps only the last one it sees before turning the camera).
		var m := InputEventMouseMotion.new()
		m.position = _last_pos
		m.global_position = _last_pos
		m.relative = _look_accum * LOOK_SCALE * look_speed
		_look_accum = Vector2.ZERO
		Input.parse_input_event(m)
	var still: Array = []
	for item in _queue:
		if item.frames_left > 0:
			item.frames_left -= 1
			still.append(item)
			continue
		if item.has("base_pos"):
			var verdict := _check_press(item)
			if verdict == "retry":
				still.append(item)
				continue
		if _debug:
			print("[bd-touch] send ", item.event)
		Input.parse_input_event(item.event)
		if item.event is InputEventMouseButton and item.event.pressed:
			_press_sent = true
			if _release_pending:
				still.append({"frames_left": 1, "event": _release_pending})
				_release_pending = null
	_queue = still
	_update_cursor()


## Events reach _input already in the game's base resolution; Input.parse_input_event expects window pixels.
func _to_window(pos: Vector2) -> Vector2:
	return get_tree().root.get_final_transform() * pos


func _move_to(pos: Vector2, relative := Vector2.ZERO, velocity := Vector2.ZERO) -> void:
	pos = _to_window(pos)
	var m := InputEventMouseMotion.new()
	m.position = pos
	m.global_position = pos
	m.relative = relative if relative != Vector2.ZERO else pos - _last_pos
	m.velocity = velocity
	m.button_mask = MOUSE_BUTTON_MASK_LEFT if (_press_sent and _finger_down and mode == "direct") else 0
	_last_pos = pos
	Input.parse_input_event.call_deferred(m)


func _button(pos: Vector2, pressed: bool) -> InputEventMouseButton:
	pos = _to_window(pos)
	var b := InputEventMouseButton.new()
	b.button_index = MOUSE_BUTTON_LEFT
	b.position = pos
	b.global_position = pos
	b.pressed = pressed
	b.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	return b


# --- bigger hit areas ------------------------------------------------------------------------------------------------

## Decides what to do with a press about to be sent: "send", or "retry" when the pointer was moved to an assisted
## target (the press waits until the game has noticed what is under the pointer).
func _check_press(item: Dictionary) -> String:
	var branch = _hover_branch()
	if branch == null and item.get("assist", false):
		item["assist"] = false
		var target = _find_assist_target(item["base_pos"])
		if target != null:
			_move_to(target)
			item["event"] = _button(target, true)
			item["base_pos"] = target
			item["frames_left"] = HOVER_FRAMES
			if _release_pending:
				_release_pending = _button(target, false)
			return "retry"
	return "send"


## The game's current usable hover target (InteractionBranch), or null.
func _hover_branch():
	if not is_instance_valid(_interaction_manager):
		return null
	var branch = _interaction_manager.get("activeInteractionBranch")
	if branch == null or not is_instance_valid(branch):
		return null
	if branch.get("interactionAllowed") != true or branch.get("interactionInvalid") == true:
		return null
	return branch


## Nearest point around base_pos whose raycast hits an object the game can interact with right now.
func _find_assist_target(base_pos: Vector2):
	if not is_instance_valid(_raycast_camera) or not _raycast_camera.is_inside_tree():
		return null
	if is_instance_valid(_cursor_manager) and _cursor_manager.get("cursor_visible") == false:
		return null
	for r in ASSIST_RADII:
		for k in ASSIST_DIRECTIONS:
			var a := TAU * k / ASSIST_DIRECTIONS
			var p: Vector2 = base_pos + Vector2(cos(a), sin(a)) * r
			if _usable_at(p):
				return p
	return null


func _usable_at(p: Vector2) -> bool:
	var space := _raycast_camera.get_world_3d().direct_space_state
	var from := _raycast_camera.project_ray_origin(p)
	var to := _raycast_camera.project_position(p, 20000)
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to))
	if hit.is_empty() or hit.collider == null:
		return false
	var parent: Node = hit.collider.get_parent()
	if parent == null:
		return false
	for c in parent.get_children():
		var sc: Script = c.get_script()
		if sc and sc.resource_path.get_file() == "InteractionBranch.gd":
			return c.get("interactionAllowed") == true and c.get("interactionInvalid") != true
	return false


# --- "press any button" screens ------------------------------------------------------------------------------------

func _on_node_added(node: Node) -> void:
	var s: Script = node.get_script()
	if s == null:
		return
	var file := s.resource_path.get_file()
	if ANY_BUTTON_SCREENS.has(file):
		_any_screens.append(node)
	elif file == "CursorManager.gd":
		_cursor_manager = node
	elif file == "InteractionManager.gd":
		_interaction_manager = node
	elif file == "MouseRaycast.gd":
		_raycast_camera = node


func _notify_any_button() -> void:
	var waiting := false
	var i := 0
	while i < _any_screens.size():
		var n := _any_screens[i]
		if not is_instance_valid(n) or not n.is_inside_tree():
			_any_screens.remove_at(i)
			continue
		if n.get(ANY_BUTTON_SCREENS[n.get_script().resource_path.get_file()]) == true:
			waiting = true
		i += 1
	if not waiting:
		return
	var press := InputEventAction.new()
	press.action = ANY_BUTTON_ACTION
	press.pressed = true
	var release := InputEventAction.new()
	release.action = ANY_BUTTON_ACTION
	release.pressed = false
	_queue.append({"frames_left": 0, "event": press})
	_queue.append({"frames_left": 1, "event": release})
	if _debug:
		print("[bd-touch] any-button screen waiting: sent ", ANY_BUTTON_ACTION)


# --- cursor overlay (relative mode) --------------------------------------------------------------------------------

func _build_cursor_overlay() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 128
	add_child(_layer)
	_cursor_rect = TextureRect.new()
	_cursor_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cursor_rect.visible = false
	_layer.add_child(_cursor_rect)
	var path: String = ProjectSettings.get_setting("display/mouse_cursor/custom_image", "")
	if not path.is_empty() and ResourceLoader.exists(path):
		_fallback_texture = load(path)
		_fallback_hotspot = ProjectSettings.get_setting("display/mouse_cursor/custom_image_hotspot", Vector2.ZERO)


func _update_cursor() -> void:
	var show := mode == "relative"
	var state := "point"
	var scene := get_tree().current_scene
	if show and scene and scene.scene_file_path.begins_with("res://multiplayer/"):
		# Multiplayer: each player's MP_CursorManager shows and hides the cursor through the mouse mode (visible /
		# hidden); the scene also holds a leftover single-player CursorManager that always says hidden, which made the
		# trackpad cursor vanish for the whole match (tester report: gone after the intro).
		show = Input.mouse_mode == Input.MOUSE_MODE_VISIBLE
	elif show and is_instance_valid(_cursor_manager):
		var cv = _cursor_manager.get("cursor_visible")
		if cv != null:
			show = bool(cv)
	if show and is_instance_valid(_interaction_manager):
		var branch = _interaction_manager.get("activeInteractionBranch")
		if branch != null and is_instance_valid(branch) and branch.get("interactionAllowed") == true:
			state = "invalid" if branch.get("interactionInvalid") == true else "hover"
	var tex: Texture2D = null
	var hotspot := Vector2.ZERO
	if is_instance_valid(_cursor_manager):
		tex = _cursor_manager.get("cursor_" + state)
		hotspot = CURSOR_HOTSPOTS[state]
	if tex == null:
		tex = _fallback_texture
		hotspot = _fallback_hotspot
	_cursor_rect.visible = show and tex != null
	if mode == "relative":
		_log_cursor_state(show and tex != null, scene)
	if _cursor_rect.visible:
		_cursor_rect.texture = tex
		_cursor_rect.size = tex.get_size()
		_cursor_rect.scale = Vector2.ONE * cursor_size
		_cursor_rect.position = _cursor - hotspot * cursor_size


## Diagnostics (tester reports of the trackpad cursor staying hidden): logs every change of the cursor's visibility with
## what decided it, and every 10 s while it stays hidden in a multiplayer scene. Shows up in Export logs.
func _log_cursor_state(drawn: bool, scene: Node) -> void:
	var mp := "-"
	if scene and scene.scene_file_path.begins_with("res://multiplayer/"):
		var mpc: Node = null
		for n in scene.find_children("*", "Node", true, false):
			var sc: Script = n.get_script()
			if sc and sc.resource_path.get_file() == "MP_CursorManager.gd":
				mpc = n
				break
		if mpc:
			mp = "cursor_visible=%s controller_active=%s" % [mpc.get("cursor_visible"), mpc.get("controller_active")]
	var state := "%s mouse_mode=%d %s scene=%s" % ["shown" if drawn else "hidden", Input.mouse_mode, mp,
			scene.scene_file_path.get_file() if scene else "-"]
	var now := Time.get_ticks_msec() / 1000.0
	if state != _cursor_log_state or (not drawn and mp != "-" and now - _cursor_log_time > 10.0):
		_cursor_log_state = state
		_cursor_log_time = now
		print("[buckdroid] trackpad cursor " + state)


## Diagnostics (tester report, 1.0.3: in a match, taps stopped working after the player was shot and revived, while
## our chat kept working): on a tap in a multiplayer match, logs the game's own conditions for accepting a click
## whenever they change. MP_InteractionManager only acts on a click with the turn permission, outside free look, while
## the game counts its cursor as visible, and its menu closed. Read only; changes nothing.
var _match_input_state := ""

func _log_match_input_state() -> void:
	var inter := get_node_or_null(^"/root/mp_main/standalone managers/interactions/interaction intermediary")
	if inter == null:
		return
	var p: Object = inter.get("intermed_properties")
	if p == null:
		return
	var cur: Object = p.get("cursor")
	var look: Object = p.get("camera_look")
	var death: Object = p.get("death")
	var ui: Object = inter.get("ingame_lobby_ui")
	var state := "permission=%s turn=%s free_look=%s cursor_visible=%s menu_open=%s options=%s reviving=%s returned=%s mouse_mode=%d" % [
			p.get("major_permission_enabled"), p.get("has_turn"),
			look.get("looking_active") if look else "?", cur.get("cursor_visible") if cur else "?",
			ui.get("viewing_ui") if ui else "?", cur.get("checking_options") if cur else "?",
			p.get("is_being_revived"), death.get("user_returned_from_death") if death else "?", Input.mouse_mode]
	if state != _match_input_state:
		_match_input_state = state
		print("[buckdroid] tap in match: " + state)
