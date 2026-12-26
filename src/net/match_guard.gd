extends Node
## BuckdroidMatchGuard - keeps a multiplayer match from standing still. Original code, part of Buckdroid Roulette
## (GPL-3.0-or-later).
##
## In a match every action (take the shotgun, shoot, use an item, take or place an item) is a request to the host. The
## game hides the player's cursor, sends the request once and waits; the host checks it against its own copy of the
## match (MP_PacketVerification.VerifyPacket) and, if it does not fit, ignores it without an answer. The player then
## waits for good: the cursor stays off and taps, buttons and controllers all do nothing (tester reports: "touch breaks
## in a match"; Kein's 1.0.7 host log: a beer, "pickup shotgun request" refused, the host's own end of the beer one line
## later). The usual reason is timing: the player's own animation of an item ends before the host's third-person
## animation of the same item, so a quick next tap reaches the host too early. The game's turn timers, which would end
## such a wait, are switched off (GlobalVariables.timeouts_enabled).
##
## 1. Host: a request the game would refuse right now is kept and handed over as soon as the game would accept it. After
##    HOLD_MAX it is handed over anyway, and the game refuses it as before. The host's rules are not changed.
## 2. Every player: if it is their move and the game has not let them act for STUCK_AFTER (longer than HOLD_MAX), they
##    get the same control back the game gives at that point, so they can simply try again (a request lost with a
##    connection, or a host without part 1).
## 3. The log names who a match is waiting for, so a report shows which player's log is needed.

const REQUESTS := [10, 12, 17, 19, 22, 24]   # packet IDs: take shotgun, shoot, take item, place item, use item, second step
const HOLD_MAX := 8.0
const HOLD_LIMIT := 16               # requests kept at once, at most
const STUCK_AFTER := 11.0
const CHECK_EVERY := 0.25
const WAIT_LOG_AFTER := 20.0

var held := 0                        # requests kept so far (diagnostics)
var recovered := 0
var _net: Node
var _scene: Node
var _packets: Node                   # MP_PacketManager
var _rescan_in := 0.0
var _hold: Array = []                # [{sender, data, dict, since}]
var _check_in := 0.0
var _stuck_state := ""
var _stuck_for := 0.0
var _wait_state := ""
var _wait_for := 0.0
var _wait_logged := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -900          # before the game reads its packets this frame
	_net = get_node_or_null(^"/root/BuckdroidNet")


func _process(delta: float) -> void:
	var scene := get_tree().current_scene
	if scene != _scene:
		_scene = scene
		_packets = null
		_hold.clear()
		_rescan_in = 0.0
		_stuck_state = ""
		_wait_state = ""
	if _net == null or _net.lobby_id == 0 or scene == null or not scene.scene_file_path.ends_with("/mp_main.tscn"):
		_hold.clear()
		return
	if not is_instance_valid(_packets):
		_rescan_in -= delta
		if _rescan_in > 0.0:
			return
		_rescan_in = 1.0
		_packets = _net._find_script_node(scene, "MP_PacketManager.gd")
		if _packets == null:
			return
	_release_held()
	_check_in -= delta
	if _check_in <= 0.0:
		var dt := CHECK_EVERY - _check_in
		_check_in = CHECK_EVERY
		_check_player(dt)
		_check_waiting(dt)


# --- host: requests that come too early ------------------------------------------------------------------------------
## BuckdroidNet asks for every game packet a member sent to this host. True: the packet is kept here for now.
func keep(sender: int, data: PackedByteArray) -> bool:
	if not is_instance_valid(_packets) or not _net.is_host:
		return false
	var raw := data.decompress_dynamic(65536, FileAccess.COMPRESSION_GZIP)
	if raw.is_empty():
		return false
	var d = bytes_to_var(raw)
	if not (d is Dictionary) or d.get("packet category") != "MP_PacketVerification" or not (d.get("packet_id") in REQUESTS):
		return false
	if _acceptable(d) != 0:
		return false
	for h in _hold:
		if h.sender == sender and h.dict == d:
			return true                  # the same request again (tapped twice): one is enough
	if _hold.size() >= HOLD_LIMIT:
		return false
	_hold.append({"sender": sender, "data": data, "dict": d, "since": _now()})
	held += 1
	print("[buckdroid] match guard: \"%s\" from %s came before the host was ready for it; keeping it" % [d.get("packet alias"), _net.member_name(sender)])
	return true


## 1: the game would accept it now, 0: it would refuse it, -1: cannot be checked (hand it to the game as it is).
func _acceptable(d: Dictionary) -> int:
	var verifier = _packets.get("verifier")
	var socket = d.get("sent_from_socket")
	if verifier == null or not is_instance_valid(verifier) or not (socket is int):
		return -1
	var state = verifier.get("game_state")
	if state == null or state.GetSocketProperties(socket) == null:
		return -1
	return 0 if verifier.VerifyPacket(d) == {} else 1


func _release_held() -> void:
	if _hold.is_empty():
		return
	var still: Array = []
	for h in _hold:
		var waited: float = _now() - h.since
		if not _net._is_member(h.sender):
			continue
		if _acceptable(h.dict) == 0 and waited < HOLD_MAX:
			still.append(h)
			continue
		print("[buckdroid] match guard: \"%s\" handed over after %.2f s%s" % [h.dict.get("packet alias"), waited,
				"" if waited < HOLD_MAX else " (the game never became ready for it)"])
		_net.deliver_game(h.sender, h.data)
	_hold = still


# --- every player: control that never came back ------------------------------------------------------------------------
func _me():
	var inter = _packets.get("instance_handler").get("intermediary") if _packets.get("instance_handler") else null
	var p = inter.get("intermed_properties") if inter else null
	return p if p != null and is_instance_valid(p) else null


## What this player should be doing now, "" when it is not their move, and whether the game lets them.
func _move(p) -> Array:
	var inter = p.intermediary
	if inter == null or p.health_current <= 0 or p.is_being_revived or not p.major_permission_enabled \
			or p.camera_look.looking_active or inter.game_state.MAIN_running_win_routine:
		return ["", true]
	var cursor: bool = p.cursor.cursor_visible
	if p.is_grabbing_items and p.item_manager.bp_item_distribution.visible:
		if p.is_holding_item_to_place:
			for b in p.item_manager.intbranch_grid_colliders:
				if b.interactionAllowed:
					return ["place item", cursor]
			return ["place item", false]
		return ["take item", cursor and p.item_manager.intbranch_intake.interactionAllowed]
	if not p.has_turn or inter.game_state.MAIN_active_current_turn_socket != p.socket_number:
		return ["", true]
	if p.is_holding_shotgun:
		return ["shoot", cursor]
	if p.is_stealing_item:
		return ["steal item", cursor]
	if p.is_viewing_jammer:
		return ["jammer", cursor]
	if p.is_interacting_with_item:
		return ["", true]
	return ["turn", cursor and inter.intbranch_shotgun.interactionAllowed]


func _check_player(dt: float) -> void:
	var p = _me()
	if p == null or p.intermediary == null or p.intermediary.ingame_lobby_ui.viewing_ui:
		return                           # (the menu shows its own cursor; the time goes on once it is closed)
	var m := _move(p)
	if m[0] == "" or m[1]:
		_stuck_state = ""
		_stuck_for = 0.0
		return
	if m[0] != _stuck_state:
		_stuck_state = m[0]
		_stuck_for = 0.0
	_stuck_for += dt
	if _stuck_for < STUCK_AFTER:
		return
	_stuck_for = 0.0
	recovered += 1
	print("[buckdroid] match guard: no answer to this player's move (%s) for %d s; giving control back" % [m[0], int(STUCK_AFTER)])
	_give_back(p, m[0])


## The same calls the game makes when that move becomes possible.
func _give_back(p, move: String) -> void:
	match move:
		"take item":
			p.item_manager.SetGridColliders(false)
			p.item_manager.SetIntakeCollider(true)
			_show_cursor(p)
		"place item":
			p.item_manager.SetIntakeCollider(false)
			p.item_manager.SetGridColliders(true)
			_show_cursor(p)
		"turn":
			p.permissions.SetMainPermission(true)
			p.SetTurnControllerPrompts(true)
			p.FreeLookCameraForUser_Enable()
		"steal item":
			p.permissions.SetMainPermission_Stealing()
		"shoot":
			p.shotgun.ui_you.get_child(0).play("show")
			_show_cursor(p)
			p.look_manager.checking = true
			for other in p.intermediary.instance_handler.instance_property_array:
				other.hover_pan.SetState()
			p.shotgun.SetTargetControllerPrompts(true)
		"jammer":
			p.jammer_manager.looping = false
			p.jammer_manager.BootupJammer()


func _show_cursor(p) -> void:
	get_node(^"/root/GlobalVariables").cursor_state_after_toggle = true
	p.cursor.SetCursor(true, true)


# --- log: who the match is waiting for ---------------------------------------------------------------------------------
func _check_waiting(dt: float) -> void:
	var handler = _packets.get("instance_handler")
	if handler == null:
		return
	var who := ""
	for p in handler.instance_property_array:
		if not is_instance_valid(p) or p.health_current <= 0:
			continue
		var current: bool = p.has_turn and handler.intermediary.game_state.MAIN_active_current_turn_socket == p.socket_number
		if p.is_grabbing_items and not current:
			# (only the host clears is_grabbing_items after a player's last item, so a member's log can name them longer)
			who += "%s taking items (%d so far)%s, " % [p.user_name, p.num_of_items_currently_grabbed, " holding one" if p.is_holding_item_to_place else ""]
		elif current:
			who += "%s's turn%s, " % [p.user_name, " with the shotgun" if p.is_holding_shotgun else ""]
	if who != _wait_state:
		_wait_state = who
		_wait_for = 0.0
		_wait_logged = false
		return
	_wait_for += dt
	if who != "" and not _wait_logged and _wait_for >= WAIT_LOG_AFTER:
		_wait_logged = true
		var me = _me()
		var mine := ""
		if me != null and me.intermediary != null:
			mine = "; this player: move \"%s\", allowed %s, picking %s, menu %s, look %s" % [_move(me)[0], _move(me)[1],
					me.mouse_raycast.getting_selection, me.intermediary.ingame_lobby_ui.viewing_ui, me.camera_look.looking_active]
		print("[buckdroid] match guard: nothing has happened for %d s, waiting for: %s%s" % [int(WAIT_LOG_AFTER), who.trim_suffix(", "), mine])


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
