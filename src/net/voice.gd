extends Node
## BuckdroidVoice - voice chat for multiplayer. Original code, part of Buckdroid Roulette (GPL-3.0-or-later).
## The mic icon (ui/mic.png) was drawn for this project by Mr Frosty (credited in README.md).
##
## A mic button sits next to the CHAT button on the lobby screen and during a match (only while in a lobby;
## multiplayer.ini voice = on, the default). Two ways to talk (multiplayer.ini voice_mode):
##   - toggle (default): tap the button to switch your mic on or off. While it is on, you are only sent when you speak
##     (a simple loudness gate), so the others don't hear the room all the time;
##   - hold: you are sent while you hold the button down.
## The mic starts off. On Android the system asks for the microphone permission the first time the mic is switched on.
## A player who is speaking gets the mic icon next to the name tag above their seat (match only; the game's own tags).
## On the PC the V key does what the button does (testing).
##
## Sound path: the engine's input buffer (AudioServer.get_input_frames, at the input rate) -> mono, 16 kHz -> 20 ms
## frames (320 samples) -> IMA ADPCM, 4 bits a sample (163 bytes a frame, about 8 KB/s while speaking) -> BuckdroidNet
## (a separate unordered channel without resends; the host forwards to the others). Each other speaker gets an
## AudioStreamGenerator; frames are put in order and kept about 60-100 ms ahead, so small network hiccups don't cut
## the sound, and a lost frame is just skipped.
## On Android the engine records with the voice-communication preset (engine patch 0020), which turns on the phone's
## echo cancelling, noise suppression and level control. Nothing is recorded or kept: frames go out as they come.

const LOBBY_SCENE := "res://multiplayer/scenes/mp_lobby.tscn"
const MATCH_SCENE := "res://multiplayer/scenes/mp_main.tscn"
const ICON_PATH := "res://buckdroid/ui/mic.png"
const RATE := 16000
const FRAME := 320                    # samples in a 20 ms frame
const FRAME_SEC := 0.02
const GATE_OPEN := 0.012              # RMS loudness (0..1) that opens the gate in toggle mode (about -38 dBFS)
const GATE_HANG := 0.4                # the gate stays open this long after the last loud frame (ends of words)
const SPEAKING_HOLD := 0.3            # a player shows as speaking this long after their last frame
const PREBUFFER := 3                  # frames gathered before a speaker's sound starts (60 ms)
const AHEAD_MAX := 0.1                # sound queued ahead of what is playing, at most (s)
const QUEUE_MAX := 12                 # frames waiting at most; older ones are dropped to catch up
const QUEUE_CALM := 4                 # more than this waiting (after a hitch): skip a frame now and then to catch up

const _INDEX := [-1, -1, -1, -1, 2, 4, 6, 8]
const _STEP := [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80,
		88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
		724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026,
		4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350,
		22385, 24623, 27086, 29794, 32767]

var enabled := true
var mode := "toggle"                  # toggle | hold
var volume := 1.0
var mic_on := false                   # toggle mode: the player switched the mic on
var holding := false                  # hold mode: the button (or V) is held down
var transmitting := false             # frames are going out right now (the gate is open)

var _net: Node
var _icon: Texture2D
var _layer: CanvasLayer
var _button: TextureButton
var _scene_path := ""
var _capturing := false               # the engine's microphone input is running for us
var _skip_stale := false              # drop what was in the input buffer before we started
var _wait_permission := false
var _in_ratio := 2.75625              # input samples per 16 kHz sample
var _phase := 0.0
var _acc := 0.0
var _acc_n := 0
var _pcm := PackedFloat32Array()      # 16 kHz samples waiting to fill a frame
var _seq := 0
var _enc_pred := 0
var _enc_index := 0
var _gate_until := 0.0
var _tone := false                    # dev: --bd-voice-tone sends a test tone instead of the microphone
var _tone_phase := 0.0
var _tone_carry := 0.0
var _remote := {}                     # player ID -> Speaker
var _handler: Node                    # the match's MP_UserInstanceHandler (players and their name tags)
var _handler_scene: Node
var _handler_retry := 0.0
var _tag_check := 0.0
var _tags := {}                       # name tag (Label3D) instance ID -> Sprite3D
var _key_down := false


class Speaker:
	var player: AudioStreamPlayer
	var playback: AudioStreamGeneratorPlayback
	var queue: Array = []             # [[seq, PackedVector2Array]] in order
	var next_seq := -1                # the next frame to play; -1 = take whatever comes first
	var started := false
	var ahead_until := 0.0            # when what was pushed to the generator runs out (engine time, s)
	var last_heard := -10.0
	var frames_in := 0                # received (diagnostics)
	var frames_late := 0              # arrived after their turn had passed
	var last_skip := 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	if settings:
		enabled = settings.get_value("multiplayer", "voice").to_lower() != "off"
		mode = "hold" if settings.get_value("multiplayer", "voice_mode").to_lower() == "hold" else "toggle"
		volume = clampf(settings.get_value("multiplayer", "voice_volume").to_float() / 100.0, 0.0, 2.0) \
				if settings.get_value("multiplayer", "voice_volume") != "" else 1.0
	_tone = "--bd-voice-tone" in OS.get_cmdline_user_args() or "--bd-voice-tone" in OS.get_cmdline_args()
	_net = get_node_or_null(^"/root/BuckdroidNet")
	if _net and _net.has_signal("voice_received"):
		_net.voice_received.connect(_on_voice)
	get_tree().on_request_permissions_result.connect(_on_permission)
	_icon = _make_icon()
	_build()


# --- the button --------------------------------------------------------------------------------------------------------
## The friend's icon is dark (black and dark grey), which disappears on the game's dark screens: it gets a white
## outline one icon-pixel wide (8 px), drawn here from the original file. Modulating then tints only the outline.
func _make_icon() -> Texture2D:
	var bytes := FileAccess.get_file_as_bytes(ICON_PATH)
	var src := Image.new()
	if bytes.is_empty() or src.load_png_from_buffer(bytes) != OK:
		return null
	src.convert(Image.FORMAT_RGBA8)
	var w := src.get_width()
	var h := src.get_height()
	var r := 8
	var out := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var c := src.get_pixel(x, y)
			if c.a > 0.5:
				out.set_pixel(x, y, c)
				continue
			var near := false
			for dy in [-r, 0, r]:
				for dx in [-r, 0, r]:
					var sx: int = x + dx
					var sy: int = y + dy
					if sx >= 0 and sy >= 0 and sx < w and sy < h and src.get_pixel(sx, sy).a > 0.5:
						near = true
			if near:
				out.set_pixel(x, y, Color.WHITE)
	return ImageTexture.create_from_image(out)


func _build() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 55
	add_child(_layer)
	_button = TextureButton.new()
	_button.texture_normal = _icon
	_button.ignore_texture_size = true
	_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	_button.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_button.focus_mode = Control.FOCUS_NONE
	_button.anchor_left = 1.0
	_button.anchor_right = 1.0
	_button.pressed.connect(func() -> void:
		if mode == "toggle":
			_toggle())
	_button.button_down.connect(func() -> void:     # mouse (PC); touches come through press_at()
		if mode == "hold":
			_set_holding(true))
	_button.button_up.connect(func() -> void:
		if mode == "hold":
			_set_holding(false))
	_button.draw.connect(_draw_button)
	_layer.add_child(_button)
	_layer.visible = false
	var chat := get_node_or_null(^"/root/BuckdroidChat")
	if chat and chat.has_method("register"):
		chat.register(_button)          # taps on it never reach the game; the on-screen pad lets them through


func _draw_button() -> void:
	if _talk_wanted():
		return
	var s := _button.size                 # a red slash while the mic is off
	var a := Vector2(s.x * 0.2, s.y * 0.85)
	var b := Vector2(s.x * 0.8, s.y * 0.15)
	_button.draw_line(a, b, Color.WHITE, 7.0)
	_button.draw_line(a, b, Color(0.85, 0.12, 0.1), 4.0)


func _update_button() -> void:
	if transmitting:
		_button.modulate = Color(0.45, 1.0, 0.5)
	elif _talk_wanted():
		_button.modulate = Color.WHITE
	else:
		_button.modulate = Color(1, 1, 1, 0.6)
	_button.queue_redraw()


## Next to the CHAT button (left of its text), or in the corner when the chat is off.
func _place() -> void:
	var y := 182.0 if _scene_path == LOBBY_SCENE else 12.0
	var right := -26.0
	var chat := get_node_or_null(^"/root/BuckdroidChat")
	if chat and chat.get("enabled") and chat.has_method("button_text_width"):
		right = -30.0 - chat.button_text_width() - 10.0
	_button.offset_left = right - 34.0
	_button.offset_right = right
	_button.offset_top = y - 2.0
	_button.offset_bottom = y + 32.0


## Touch: a finger put down on the button (BuckdroidTouch asks first, in every control mode). Toggle mode switches
## the mic; hold mode talks until release(). True when the finger is ours.
func press_at(pos: Vector2) -> bool:
	if not _layer.visible or not _button.get_global_rect().grow(6.0).has_point(pos):
		return false
	if mode == "toggle":
		_toggle()
	else:
		_set_holding(true)
	return true


func release() -> void:
	if mode == "hold":
		_set_holding(false)


func _toggle() -> void:
	mic_on = not mic_on
	print("[buckdroid] voice: mic %s" % ("on" if mic_on else "off"))
	_update_capture()


func _set_holding(on: bool) -> void:
	if holding == on:
		return
	holding = on
	_update_capture()


func _talk_wanted() -> bool:
	return mic_on if mode == "toggle" else holding


func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or event.keycode != KEY_V or event.echo or not _layer.visible:
		return
	if OS.get_name() == "Android":
		return
	if event.pressed and not _key_down:
		_key_down = true
		if mode == "toggle":
			_toggle()
		else:
			_set_holding(true)
	elif not event.pressed and _key_down:
		_key_down = false
		if mode == "hold":
			_set_holding(false)


# --- capture -----------------------------------------------------------------------------------------------------------
func _update_capture() -> void:
	var want := enabled and _talk_wanted() and _layer.visible
	if want and not _capturing:
		_start_capture()
	elif not want and _capturing:
		_stop_capture()
	if not want:
		_set_transmitting(false)
	_update_button()


func _start_capture() -> void:
	if _tone:
		_capturing = true
		return
	if OS.get_name() == "Android" and not OS.request_permission("RECORD_AUDIO"):
		_wait_permission = true          # the system asks; _on_permission carries on
		print("[buckdroid] voice: asking for the microphone permission")
		return
	var err := AudioServer.set_input_device_active(true)
	# ERR_ALREADY_IN_USE: the engine already started the input itself (right after the permission was granted).
	if err != OK and err != ERR_ALREADY_IN_USE:
		AudioServer.set_input_device_active(false)
		print("[buckdroid] voice: the microphone could not be started (error %d)" % err)
		_toast("The microphone could not be started.")
		mic_on = false
		holding = false
		return
	_capturing = true
	_skip_stale = true
	var in_rate := AudioServer.get_input_mix_rate()
	_in_ratio = maxf(in_rate, 8000.0) / RATE
	print("[buckdroid] voice: microphone on (%d Hz)" % int(in_rate))


func _stop_capture() -> void:
	_capturing = false
	if not _tone:
		AudioServer.set_input_device_active(false)
		print("[buckdroid] voice: microphone off")
	_pcm.clear()
	_acc = 0.0
	_acc_n = 0
	_phase = 0.0


func _on_permission(permission: String, granted: bool) -> void:
	if not permission.ends_with("RECORD_AUDIO"):
		return
	var was_waiting := _wait_permission
	_wait_permission = false
	print("[buckdroid] voice: microphone permission %s" % ("granted" if granted else "refused"))
	if granted:
		# The engine has just started the input by itself: take it over, or stop it if the mic is no longer wanted.
		AudioServer.set_input_device_active(true)
		if was_waiting and enabled and _talk_wanted() and _layer.visible:
			_capturing = false
			_start_capture()
		else:
			AudioServer.set_input_device_active(false)
	else:
		mic_on = false
		holding = false
		_toast("Voice chat needs the microphone permission (Android settings > Apps > Buckdroid Roulette).")
	_update_button()


func _poll_capture() -> void:
	if not _capturing:
		return
	if _tone:
		_tone_frames()
	else:
		var n := AudioServer.get_input_frames_available()
		if n <= 0:
			return
		var buf := AudioServer.get_input_frames(n)
		if _skip_stale:
			_skip_stale = false
			return
		for v in buf:
			_acc += (v.x + v.y) * 0.5
			_acc_n += 1
			_phase += 1.0
			if _phase >= _in_ratio:
				_phase -= _in_ratio
				_pcm.append(_acc / _acc_n)
				_acc = 0.0
				_acc_n = 0
	while _pcm.size() >= FRAME:
		var frame := _pcm.slice(0, FRAME)
		_pcm = _pcm.slice(FRAME)
		_send_frame(frame)


## Dev: a 440 Hz tone with a short pause every second (so the gate and the speaking icon can be watched).
func _tone_frames() -> void:
	_tone_carry += get_process_delta_time() * RATE
	var n := int(_tone_carry)
	_tone_carry -= n
	for i in n:
		_tone_phase += 1.0
		var t := _tone_phase / RATE
		var on := fmod(t, 1.0) < 0.7
		_pcm.append(sin(TAU * 440.0 * t) * 0.3 if on else 0.0)


func _send_frame(frame: PackedFloat32Array) -> void:
	var sum := 0.0
	for s in frame:
		sum += s * s
	var rms := sqrt(sum / FRAME)
	var now := _now()
	if mode == "hold" or rms >= GATE_OPEN:
		_gate_until = now + GATE_HANG
	var open := now < _gate_until
	_set_transmitting(open)
	if not open or _net == null or _net.lobby_id == 0:
		return
	_seq = (_seq + 1) & 0xFFFF
	_net.send_voice(_seq, _encode(frame))


func _set_transmitting(on: bool) -> void:
	if transmitting != on:
		transmitting = on
		_update_button()


# --- IMA ADPCM ---------------------------------------------------------------------------------------------------------
# A frame: predictor (s16), step index (u8), then 160 bytes holding 320 4-bit codes (low nibble first). Each frame
# starts from its own header, so a lost frame does not spoil the next one.
func _encode(frame: PackedFloat32Array) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(3 + FRAME / 2)
	out.encode_s16(0, _enc_pred)
	out[2] = _enc_index
	var pred := _enc_pred
	var index := _enc_index
	var byte := 0
	for i in FRAME:
		var s := clampi(int(frame[i] * 32767.0), -32768, 32767)
		var step: int = _STEP[index]
		var diff := s - pred
		var code := 0
		if diff < 0:
			code = 8
			diff = -diff
		var vpdiff := step >> 3
		if diff >= step:
			code |= 4
			diff -= step
			vpdiff += step
		step >>= 1
		if diff >= step:
			code |= 2
			diff -= step
			vpdiff += step
		step >>= 1
		if diff >= step:
			code |= 1
			vpdiff += step
		pred = clampi(pred - vpdiff if code & 8 else pred + vpdiff, -32768, 32767)
		index = clampi(index + _INDEX[code & 7], 0, 88)
		if i & 1 == 0:
			byte = code
		else:
			out[3 + (i >> 1)] = byte | (code << 4)
	_enc_pred = pred
	_enc_index = index
	return out


static func _decode(data: PackedByteArray, gain: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	if data.size() != 3 + FRAME / 2:
		return out
	out.resize(FRAME)
	var pred := data.decode_s16(0)
	var index := clampi(data[2], 0, 88)
	var k := gain / 32768.0
	for i in FRAME:
		var b := data[3 + (i >> 1)]
		var code := (b & 0x0F) if i & 1 == 0 else (b >> 4)
		var step: int = _STEP[index]
		var vpdiff := step >> 3
		if code & 4:
			vpdiff += step
		if code & 2:
			vpdiff += step >> 1
		if code & 1:
			vpdiff += step >> 2
		pred = clampi(pred - vpdiff if code & 8 else pred + vpdiff, -32768, 32767)
		index = clampi(index + _INDEX[code & 7], 0, 88)
		var v := clampf(pred * k, -1.0, 1.0)
		out[i] = Vector2(v, v)
	return out


# --- playback ----------------------------------------------------------------------------------------------------------
func _on_voice(sender: int, seq: int, frame: PackedByteArray) -> void:
	if not enabled or volume <= 0.0:
		return
	var sp: Speaker = _remote.get(sender)
	if sp == null:
		sp = _new_speaker()
		_remote[sender] = sp
	sp.last_heard = _now()
	sp.frames_in += 1
	if sp.next_seq >= 0 and _seq_diff(seq, sp.next_seq) < 0:
		sp.frames_late += 1
		return                           # too late: already played past it
	var i := sp.queue.size()
	while i > 0 and _seq_diff(seq, sp.queue[i - 1][0]) < 0:
		i -= 1
	if i > 0 and sp.queue[i - 1][0] == seq:
		return                           # a copy
	sp.queue.insert(i, [seq, frame])
	while sp.queue.size() > QUEUE_MAX:
		sp.queue.pop_front()


func _new_speaker() -> Speaker:
	var sp := Speaker.new()
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = RATE
	gen.buffer_length = 0.4
	sp.player = AudioStreamPlayer.new()
	sp.player.stream = gen
	sp.player.volume_db = linear_to_db(maxf(volume, 0.0001)) if volume <= 1.0 else 0.0
	add_child(sp.player)
	sp.player.play()
	sp.playback = sp.player.get_stream_playback()
	return sp


static func _seq_diff(a: int, b: int) -> int:
	var d := (a - b) & 0xFFFF
	return d - 0x10000 if d >= 0x8000 else d


func _poll_playback() -> void:
	var now := _now()
	var gain := maxf(volume, 1.0)        # above 100 %: louder samples (the player is at 0 dB then)
	for id in _remote.keys():
		var sp: Speaker = _remote[id]
		if not sp.started:
			if sp.queue.size() >= PREBUFFER or (not sp.queue.is_empty() and now - sp.last_heard > 0.1):
				sp.started = true
				sp.ahead_until = now
			else:
				continue
		if sp.ahead_until < now:
			sp.ahead_until = now
		# Frames come in at the rate they play, so a backlog left by a hitch (a match loading) would stay for good and
		# delay every word: drop one frame every quarter second until it is gone (a 20 ms skip is hard to hear).
		if sp.queue.size() > QUEUE_CALM and now - sp.last_skip > 0.25:
			sp.last_skip = now
			var skipped: Array = sp.queue.pop_front()
			sp.next_seq = (int(skipped[0]) + 1) & 0xFFFF
		while sp.ahead_until - now < AHEAD_MAX and not sp.queue.is_empty() \
				and sp.playback.get_frames_available() >= FRAME:
			var item: Array = sp.queue.pop_front()
			sp.next_seq = (int(item[0]) + 1) & 0xFFFF
			var pcm := _decode(item[1], gain)
			if pcm.is_empty():
				continue
			sp.playback.push_buffer(pcm)
			sp.ahead_until += FRAME_SEC
		if sp.queue.is_empty() and now > sp.ahead_until + 0.05:
			sp.started = false           # ran dry: gather a few frames again before the next words
		if now - sp.last_heard > 10.0:
			sp.player.queue_free()      # quiet for a while: free it (a new one is made when they speak)
			_remote.erase(id)


func is_speaking(id: int) -> bool:
	var sp: Speaker = _remote.get(id)
	return sp != null and _now() - sp.last_heard < SPEAKING_HOLD


# --- name tags ---------------------------------------------------------------------------------------------------------
# The match's players are MP_UserInstanceHandler.instance_property_array (MP_UserInstanceProperties); each has a
# state_manager whose nametag is a Label3D above the seat (hidden for your own seat and while dead). The icon is a
# Sprite3D child of that label, set up like it (billboard, drawn over everything when the label is) and moved left of
# the text with its offset, which follows the billboard.
func _poll_tags(delta: float) -> void:
	_tag_check -= delta
	if _tag_check > 0.0:
		return
	_tag_check = 0.1
	var scene := get_tree().current_scene
	_poll_lobby_list(scene)
	if _scene_path != MATCH_SCENE or scene == null:
		_handler = null
		return
	if _handler == null or not is_instance_valid(_handler) or _handler_scene != scene:
		_handler_retry -= 0.1
		if _handler_retry > 0.0:
			return
		_handler_retry = 2.0
		_handler_scene = scene
		_handler = _find_script_node(scene, "MP_UserInstanceHandler.gd")
		if _handler == null:
			return
	var props = _handler.get("instance_property_array")
	if not (props is Array):
		return
	for p in props:
		if not is_instance_valid(p):
			continue
		var sm = p.get("state_manager")
		if sm == null or not is_instance_valid(sm):
			continue
		var tag = sm.get("nametag")
		if not (tag is Label3D) or not is_instance_valid(tag):
			continue
		var spr: Sprite3D = _tags.get(tag.get_instance_id())
		var speaking := is_speaking(int(p.get("user_id")))
		if spr == null or not is_instance_valid(spr):
			if not speaking:
				continue
			spr = _new_tag_icon(tag)
			_tags[tag.get_instance_id()] = spr
		if speaking:
			_fit_tag_icon(tag, spr)
		spr.visible = speaking


# --- the lobby's player list -------------------------------------------------------------------------------------------
# MP_LobbyUI.array_members are the list's name labels, in the order of GlobalSteam.LOBBY_MEMBERS (each has steam_id,
# which is our player ID). A speaking player gets the icon just right of their name, tinted like the lobby text; you
# see it for yourself too while you are being sent.
var _lobby_ui: Node
var _lobby_ui_scene: Node
var _list_icons := {}                 # label instance ID -> TextureRect


func _poll_lobby_list(scene: Node) -> void:
	if _scene_path != LOBBY_SCENE or scene == null or _net == null or _net.lobby_id == 0:
		return
	if _lobby_ui == null or not is_instance_valid(_lobby_ui) or _lobby_ui_scene != scene:
		_lobby_ui_scene = scene
		_lobby_ui = _find_script_node(scene, "MP_LobbyUI.gd")
		_list_icons.clear()
		if _lobby_ui == null:
			return
	var labels = _lobby_ui.get("array_members")
	var gs := get_node_or_null(^"/root/GlobalSteam")
	var members = gs.get("LOBBY_MEMBERS") if gs else null
	if not (labels is Array) or not (members is Array):
		return
	for i in labels.size():
		var label = labels[i]
		if not (label is Label) or not is_instance_valid(label):
			continue
		var id := 0
		if i < members.size() and members[i] is Dictionary:
			id = int(members[i].get("steam_id", 0))
		var speaking: bool = id != 0 and label.text != "" and (is_speaking(id) or (id == _net.my_id and transmitting))
		var icon: TextureRect = _list_icons.get(label.get_instance_id())
		if icon == null or not is_instance_valid(icon):
			if not speaking:
				continue
			icon = TextureRect.new()
			icon.name = "BuckdroidSpeaking"
			icon.texture = _icon
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
			icon.modulate = Color(0.45, 1.0, 0.5)
			label.add_child(icon)
			_list_icons[label.get_instance_id()] = icon
		if speaking:
			var font: Font = label.get_theme_font(&"font")
			var fs: int = label.get_theme_font_size(&"font_size")
			var text_w: float = font.get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x if font else 0.0
			var left := 0.0
			if label.horizontal_alignment == HORIZONTAL_ALIGNMENT_CENTER:
				left = (label.size.x - text_w) * 0.5
			elif label.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
				left = label.size.x - text_w
			var h := maxf(label.size.y - 2.0, fs * 1.0)
			icon.size = Vector2(h, h)
			icon.position = Vector2(left + text_w + h * 0.35, (label.size.y - h) * 0.5)
		icon.visible = speaking


func _new_tag_icon(tag: Label3D) -> Sprite3D:
	var spr := Sprite3D.new()
	spr.name = "BuckdroidSpeaking"
	spr.texture = _icon
	spr.billboard = tag.billboard
	spr.no_depth_test = tag.no_depth_test
	spr.fixed_size = tag.fixed_size
	spr.shaded = false
	spr.double_sided = true
	spr.render_priority = tag.render_priority + 1
	spr.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	spr.alpha_cut = SpriteBase3D.ALPHA_CUT_DISABLED
	spr.modulate = Color(0.55, 1.0, 0.6)
	spr.visible = false
	tag.add_child(spr)
	return spr


func _fit_tag_icon(tag: Label3D, spr: Sprite3D) -> void:
	var font: Font = tag.font if tag.font else ThemeDB.fallback_font
	var text_w := font.get_string_size(tag.text, HORIZONTAL_ALIGNMENT_LEFT, -1, tag.font_size).x * tag.pixel_size
	var line_h := tag.font_size * tag.pixel_size
	var left := -text_w * 0.5
	if tag.horizontal_alignment == HORIZONTAL_ALIGNMENT_LEFT:
		left = 0.0
	elif tag.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
		left = -text_w
	left += tag.offset.x * tag.pixel_size
	var size := line_h * 1.3                     # the icon, a bit taller than the text
	spr.pixel_size = size / 128.0
	var x := left - size * 0.6                   # centre of the icon, a small gap before the text
	spr.offset = Vector2(x, tag.offset.y * tag.pixel_size) / spr.pixel_size
	spr.position = Vector3.ZERO


static func _find_script_node(n: Node, file: String) -> Node:
	if n == null:
		return null
	var sc: Script = n.get_script()
	if sc and sc.resource_path.get_file() == file:
		return n
	for c in n.get_children():
		var r := _find_script_node(c, file)
		if r:
			return r
	return null


# --- every frame -------------------------------------------------------------------------------------------------------
func _process(delta: float) -> void:
	var scene := get_tree().current_scene
	var path: String = scene.scene_file_path if scene else ""
	var in_lobby: bool = _net != null and _net.lobby_id != 0
	var show := enabled and _icon != null and in_lobby and (path == LOBBY_SCENE or path == MATCH_SCENE)
	if path != _scene_path:
		_scene_path = path
		_tags.clear()
		_list_icons.clear()
	if show != _layer.visible:
		_layer.visible = show
		if not show:
			holding = false
			if not in_lobby:
				mic_on = false           # a new lobby starts with the mic off again
		_update_capture()                # (a switched-on mic stays on from the lobby into the match)
	if show:
		_place()
	_poll_capture()
	_poll_playback()
	_poll_tags(delta)
	if not in_lobby and not _remote.is_empty():
		for sp in _remote.values():
			sp.player.queue_free()
		_remote.clear()


func _toast(text: String) -> void:
	var t := get_node_or_null(^"/root/BuckdroidToast")
	if t and t.has_method("show_text"):
		t.show_text(text, 5.0)


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
