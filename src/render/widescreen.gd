## BuckdroidWidescreen - original code, part of Buckdroid Roulette.
##
## Widescreen (graphics.ini widescreen = off | on, default off: the PC picture). The game is made for 16:9 at 960x540
## and Godot keeps that shape, so phones wider than 16:9 (most are 19.5:9 to 21:9) get black bars at the sides. With
## widescreen on, the picture fills the screen instead:
##   - 3D: the window's content aspect becomes "expand", so the viewport grows sideways (1170x540 on 19.5:9). The game's
##     cameras keep their vertical field of view, so nothing is cut off or stretched; more of the room shows at the
##     sides.
##   - 2D: the game's menus, text and controller targets are laid out for a 960-wide screen at fixed places. They are
##     kept in a 960-wide area in the middle (the root canvas, and the game's own CanvasLayers, are moved right by
##     half the extra width; controls anchored to the screen are given back their 960-wide box). Since the cameras keep
##     their height, a 3D object appears exactly that much further right too, so the game's 2D buttons over 3D objects
##     (controller targets) still line up, and its controller raycast points (mouseRaycastVector) are moved the same.
##   - Full-screen layers (the game's screen filter, fades to black, flashes) are widened to the whole screen, so the
##     sides get the same look and go dark with the middle.
## Our own overlays (chat, mic, back button, toasts) are anchored to the real screen edges and are left alone.
## The game never reads the screen size or projects 3D positions to 2D itself (checked in its scripts), so it is
## unaware of the wider viewport.
extends Node

const OURS_PREFIX := "Buckdroid"
const FULL_SLACK := 2.0             # base pixels: a control within this of every screen edge counts as full-screen

var enabled := false
var extra := 0.0                    # width added to the game's 960, in base pixels
var _base := Vector2(960, 540)
var _anchor_fix := {}               # top-level Control id -> [node, offset_left, offset_right] as made
var _wide := {}                     # full-screen Control id -> [node, global left, width] in the 960 layout
var _layers := {}                   # CanvasLayer id -> [node, offset as made]
var _rays := {}                     # node id -> [node, mouseRaycastVector as made]
var _pending: Array = []


func _ready() -> void:
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	var v: String = settings.get_value("graphics", "widescreen") if settings else ""
	enabled = v == "on" or "--bd-widescreen" in OS.get_cmdline_user_args()
	if not enabled:
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	var root := get_tree().root
	_base = Vector2(root.content_scale_size) if root.content_scale_size != Vector2i.ZERO else _base
	root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	root.size_changed.connect(_update_extra)
	get_tree().node_added.connect(_on_node_added)
	_update_extra.call_deferred()
	_scan.call_deferred(root)


func _on_node_added(n: Node) -> void:
	if n is Control or n is CanvasLayer or n.get_script() != null:
		_pending.append(n)


func _process(_delta: float) -> void:
	if _pending.is_empty():
		return
	var batch := _pending
	_pending = []
	# Two passes: boxes anchored to the screen first, so full-screen layers are measured in the 960 layout.
	for n in batch:
		if is_instance_valid(n) and n.is_inside_tree():
			_track_layout(n)
	for n in batch:
		if is_instance_valid(n) and n.is_inside_tree():
			_track_wide(n)


func _scan(root: Node) -> void:
	var all: Array[Node] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		all.append(n)
		stack.append_array(n.get_children())
	for n in all:
		_track_layout(n)
	for n in all:
		_track_wide(n)


func _ours(n: Node) -> bool:
	var root := get_tree().root
	while n and n.get_parent() != root:
		n = n.get_parent()
	return n != null and String(n.name).begins_with(OURS_PREFIX)


func _top_level(c: Control) -> bool:
	return not (c.get_parent() is CanvasItem)


func _track_layout(n: Node) -> void:
	var id := n.get_instance_id()
	if _ours(n):
		return
	if n is CanvasLayer:
		if not _layers.has(id) and not n.follow_viewport_enabled and n.get_parent() != null:
			_layers[id] = [n, n.offset]
			_apply_layer(_layers[id])
	elif n is Control and _top_level(n):
		if not _anchor_fix.has(id) and (n.anchor_left != 0.0 or n.anchor_right != 0.0):
			_anchor_fix[id] = [n, n.offset_left, n.offset_right]
			_apply_anchor(_anchor_fix[id])
	elif n.get_script() != null and not _rays.has(id) and "mouseRaycastVector" in n:
		_rays[id] = [n, n.get("mouseRaycastVector")]
		_apply_ray(_rays[id])


func _track_wide(n: Node) -> void:
	# Solid or shader layers only (ColorRect: fades, flashes, the post-processing passes; Panel: click blockers).
	# Full-screen pictures (TextureRect) would be stretched, so they stay in the middle.
	if not (n is ColorRect or n is Panel) or _wide.has(n.get_instance_id()) or _ours(n):
		return
	var c: Control = n
	var sx := c.get_global_transform().get_scale().x
	if absf(c.rotation) > 0.001 or sx <= 0.0:
		return
	var r := c.get_global_rect()
	if r.position.x <= FULL_SLACK and r.position.y <= FULL_SLACK and r.end.x >= _base.x - FULL_SLACK and r.end.y >= _base.y - FULL_SLACK:
		_wide[c.get_instance_id()] = [c, r.position.x, r.size.x, sx]
		_apply_wide(_wide[c.get_instance_id()])


func _update_extra() -> void:
	var w := get_tree().root.get_visible_rect().size.x
	var e := maxf(0.0, w - _base.x)
	if is_equal_approx(e, extra):
		return
	extra = e
	get_tree().root.canvas_transform = Transform2D(0.0, Vector2(extra / 2.0, 0.0))
	for d in [_layers, _anchor_fix, _rays, _wide]:
		for id in d.keys():
			if not is_instance_valid(d[id][0]):
				d.erase(id)
	for e2 in _layers.values():
		_apply_layer(e2)
	for e2 in _anchor_fix.values():
		_apply_anchor(e2)
	for e2 in _rays.values():
		_apply_ray(e2)
	for e2 in _wide.values():
		_apply_wide(e2)


func _apply_layer(e: Array) -> void:
	e[0].offset = e[1] + Vector2(extra / 2.0, 0.0)


func _apply_anchor(e: Array) -> void:
	# Anchors of a top-level control resolve against the real (wider) screen; give it its 960-wide box back.
	var c: Control = e[0]
	c.offset_left = e[1] - c.anchor_left * extra
	c.offset_right = e[2] - c.anchor_right * extra


func _apply_ray(e: Array) -> void:
	e[0].set("mouseRaycastVector", e[1] + Vector2(extra / 2.0, 0.0))


func _apply_wide(e: Array) -> void:
	var c: Control = e[0]
	c.global_position.x = e[1] - extra / 2.0
	c.size.x = (e[2] + extra) / e[3]
