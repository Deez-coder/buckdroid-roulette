extends Node
## BuckdroidNet - the multiplayer session behind our Steam replacement. Original code, part of Buckdroid Roulette
## (GPL-3.0-or-later). Design and security notes: docs/MULTIPLAYER.md.
##
## A lobby is a star around the host, like the game's own design: every member has one WebRTC data channel to the host,
## and the host forwards. The game never sees this; steam_stub.gd turns its Steam lobby and P2P calls into calls here.
##
## Finding the host, two ways at once (whichever answers first is used):
##   - local network: the host announces its lobby by UDP broadcast; a joiner that knows the lobby ID waits for the
##     announcement and opens a short TCP connection to the host to exchange the WebRTC offer and answer;
##   - internet: the lobby ID is the room code; both sides meet through public brokers with encrypted, authenticated
##     messages (room_signal.gd). Local network addresses are left out of what is sent this way, and public STUN servers
##     help the direct connection through routers.
## Then everything runs over the WebRTC data channel, directly between the phones. If the networks allow no direct path
## (strict NAT on both sides), the same messages go through the room servers instead, encrypted (relay_link.gd); voice
## does not, it would be too much for public servers.
##
## Wire format on the data channel: one byte message type, then
##   MSG_CTL   var_to_bytes(Dictionary) (objects never decoded): hello, welcome, deny, joined, left, data, ping, pong
##   MSG_GAME  8 bytes sender ID, 8 bytes target ID, then the game's packet as it gave it to sendP2PPacket
##   MSG_CHAT  8 bytes sender ID, then the text (UTF-8)
## Voice (voice.gd) goes over a second, unordered channel without resends ("bdv", id 2), so a late or lost voice frame
## never holds up the game:
##   MSG_VOICE 8 bytes sender ID, 2 bytes sequence number, then one encoded voice frame
## Voice is only sent to a peer that said it understands it (hello/welcome "voice"), so older versions never see it.
## Everything from a peer is checked before use: sizes, rates, the game packet's decompressed size, member IDs.

signal lobby_created(ok: bool, lobby_id: int)
signal lobby_joined(lobby_id: int, response: int)              # response: Steam's CHAT_ROOM_ENTER_RESPONSE_* values
signal member_changed(lobby_id: int, member_id: int, state: int)  # state: Steam's CHAT_MEMBER_STATE_CHANGE_* values
signal lobby_list(lobby_ids: Array)
signal chat_received(sender_id: int, text: String)
signal voice_received(sender_id: int, seq: int, frame: PackedByteArray)

const PROTOCOL := 1
const DISCOVERY_PORT := 47610
const HOST_PORT := 47611
const ANNOUNCE_EVERY := 1.0
const JOIN_TIMEOUT := 8.0
const HEARTBEAT_EVERY := 2.0
const PEER_TIMEOUT := 60.0          # silence limit; loading a match can freeze a game for many seconds
const MAX_GAME_PACKET := 64 * 1024        # compressed, as the game sends it
const MAX_GAME_UNPACKED := 1024 * 1024    # what it may decompress to (the game decompresses without a limit)
const MAX_PACKETS_PER_SEC := 240
const MAX_BYTES_PER_SEC := 1024 * 1024
const MAX_CHAT := 200
const MSG_CTL := 1
const MSG_GAME := 2
const MSG_CHAT := 3
const MSG_VOICE := 4
const MAX_VOICE_FRAME := 512
const MAX_VOICE_PACKETS_PER_SEC := 200    # per peer; the host receives every member's voice from that member only
const STUN := ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"]
const STUN_WAIT := 6.0            # longest wait for the STUN servers' addresses before connecting without them
const OFFER_RETRY := 4.0
const REJOIN_GRACE := 20.0        # a dropped connection gets this long to come back before the game hears "left"
const MAX_QUEUE := 512            # game messages held for a member while its connection comes back
const ROOM_JOIN_TIMEOUT := 30.0   # the host may be in another app for a moment (sharing the code); Android pauses it
const RELAY_AFTER := 8.0          # no direct path this long after the host answered: go through the room servers
const RELAY_JOIN_TIMEOUT := 15.0  # the host's welcome must arrive over the relay within this
const RELAY_HEARTBEAT := 5.0
const RoomSignal := preload("res://buckdroid/net/room_signal.gd")
const RelayLink := preload("res://buckdroid/net/relay_link.gd")

# Steam enum values (the same as steam_stub.gd)
const ENTER_SUCCESS := 1
const ENTER_DOESNT_EXIST := 2
const ENTER_NOT_ALLOWED := 3
const ENTER_FULL := 4
const ENTER_ERROR := 5
const STATE_ENTERED := 1
const STATE_LEFT := 2
const STATE_KICKED := 8

var available := false            # the WebRTC GDExtension is loaded
var my_id := 0
var my_name := "Player"
var lobby_id := 0
var owner_id := 0
var is_host := false
var member_limit := 4
var joinable := true
var members: Array = []           # [{id, name}] in join order, host first
var lobby_data := {}
var game_version := ""

# --- latency ------------------------------------------------------------------------------------------------------
# The game reads one packet per frame (MP_PacketManager._process). When an action sends several at once they would
# wait a frame each (16 ms at 60 fps, 25 ms at 40); with read_backlog on, the rest are handed to the game's own
# read_p2p_packet() later in the same frame, up to its PACKET_READ_LIMIT (the game's own read-everything routine uses
# the same limit). On Android the low-latency Wi-Fi mode is held while in a lobby (NetLatency.java).
const _AfterGame := preload("res://buckdroid/net/after_game.gd")
var _read_backlog := true
var _packet_manager: Node
var _wifi = null
var _wifi_on := false
var queue_packets := 0           # game packets read so far, and how many frames they waited in _inbox (latency stats)
var queue_waited_frames := 0
var queue_max_wait := 0
var _inbox: Array = []            # [[sender_id, PackedByteArray]] game packets for readP2PPacket
var _peers := {}                  # host: peer key -> Peer;   member: one entry, key 0 (the host)
var _server: TCPServer
var _announce: PacketPeerUDP
var _listen: PacketPeerUDP
var _announce_timer := 0.0
var _found := {}                  # lobby_id -> {ip, port, name, members, limit, seen}
var _stun := {}                   # STUN url -> {host, port, rid, ip, state: 0 looking up, 1 found, 2 failed}
var _stun_started := -1.0
var _joining := 0
var _join_started := 0.0
var _join_peer: Peer
var _next_key := 1
var _direct_host := ""            # dev and tests: --bd-net-host=ip:port skips discovery
var _no_lan := false              # tests: --bd-net-no-lan forces the internet path
var _no_direct := false           # tests: --bd-net-no-direct acts like a network without any direct path
var _lose_first := false          # tests: --bd-net-lose-first drops the first offer or answer and its candidates
var _relayed := false             # member: this lobby needed the relay (a reconnect goes straight to it)
var _early := {}                  # room: candidates that arrived before their offer or answer, by session ID
var _kicked: Array[int] = []
var _room: RefCounted             # RoomSignal while hosting (new members) or joining (until welcomed)
var _held := {}                   # host: member ID -> {since, queue} for members whose connection dropped
var _rejoining := false           # member: the connection to the host dropped, reconnecting
var _rejoin_until := 0.0
var _outq: Array = []             # member: messages for the host held while reconnecting


class Peer:
	var key := 0
	var id := 0                   # the member's player ID, after hello
	var name := ""
	var tcp: StreamPeerTCP        # signalling over the local network, closed once the channel is open
	var room_sid := ""            # signalling through the room: the other side's session ID ("" = not known yet)
	var via_room := false
	var pc: WebRTCPeerConnection
	var ch: WebRTCDataChannel
	var open := false
	var last_heard := 0.0
	var window_start := 0.0
	var window_packets := 0
	var window_bytes := 0
	var started := 0.0
	var rtt := -1.0               # round trip in ms, smoothed (heartbeat ping/pong); -1 = not measured yet
	var vch: WebRTCDataChannel    # voice: unordered, no resends
	var voice := false            # the other side understands voice
	var voice_window := 0.0
	var voice_packets := 0
	var link: RefCounted          # RelayLink: the room servers carry this connection, pc is closed
	var relay_ok := false         # the other side's version can use the relay
	var cands := PackedStringArray()   # our candidates so far, repeated with a repeated offer or answer


func _ready() -> void:
	available = ClassDB.class_exists("WebRTCPeerConnection") and ClassDB.can_instantiate("WebRTCPeerConnection")
	_load_identity()
	# Latency: receive before any game script runs this frame, so a packet that arrived is read in the same frame.
	process_priority = -1000
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	_read_backlog = settings == null or settings.get_value("multiplayer", "read_backlog") != "off"
	var late := Node.new()
	late.name = "AfterGame"
	late.process_priority = 1000
	late.set_script(_AfterGame)
	add_child(late)
	if OS.get_name() == "Android" and ClassDB.class_exists("JavaClassWrapper"):
		_wifi = JavaClassWrapper.wrap("com.buckdroid.roulette.NetLatency")
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bd-net-host="):
			_direct_host = arg.trim_prefix("--bd-net-host=")
		elif arg == "--bd-net-no-lan":
			_no_lan = true
		elif arg == "--bd-net-no-direct":
			_no_direct = true
		elif arg == "--bd-net-lose-first":
			_lose_first = true
	var vf := FileAccess.open("res://buckdroid/versions.json", FileAccess.READ)
	if vf:
		var v = JSON.parse_string(vf.get_as_text())
		if v is Dictionary and v.get("versions") is Array and not v.versions.is_empty():
			game_version = str(v.versions[0].get("name", ""))
	print("[buckdroid] multiplayer: %s, player %s (%d)" % ["available" if available else "not available", my_name, my_id])


# --- identity: a random player ID kept on this device and the nickname from the settings ---------------------------
func _load_identity() -> void:
	var name_arg := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bd-player="):
			name_arg = arg.trim_prefix("--bd-player=")
	if name_arg != "":               # tests: several copies on one machine, each its own player
		my_name = name_arg
		my_id = _positive_id(name_arg.hash() * 2654435761)
		return
	var cfg := ConfigFile.new()
	var path := "user://buckdroid_player.cfg"
	cfg.load(path)
	my_id = int(cfg.get_value("player", "id", 0))
	if my_id <= 0:
		my_id = _random_id()
		cfg.set_value("player", "id", my_id)
		cfg.save(path)
	my_name = "Player %04d" % (my_id % 10000)
	var settings := get_node_or_null(^"/root/BuckdroidSettings")
	if settings and settings.has_method("get_value"):
		var n = settings.get_value("multiplayer", "nickname")
		if n is String and n.strip_edges() != "":
			my_name = _clean_name(n)


static func _random_id() -> int:
	var c := Crypto.new()
	var b := c.generate_random_bytes(8)
	return _positive_id(b.decode_s64(0))


static func _positive_id(v: int) -> int:
	v = v & 0x0FFFFFFFFFFFFFFF     # positive, and far from Steam's ID range
	return v if v > 0 else 1


static func _clean_name(s: String) -> String:
	var out := ""
	for c in s.strip_edges():
		if c.unicode_at(0) >= 32 and c not in "[]<>":
			out += c
	return out.substr(0, 24) if out != "" else "Player"


# --- lobby: create, join, leave ------------------------------------------------------------------------------------
func create_lobby(limit: int) -> void:
	leave_lobby()
	if not available:
		lobby_created.emit.call_deferred(false, 0)
		return
	_server = TCPServer.new()
	# A fixed port when free (lets a test machine connect with --bd-net-host), any free port otherwise.
	if _server.listen(HOST_PORT) != OK and _server.listen(0) != OK:
		_server = null
		lobby_created.emit.call_deferred(false, 0)
		return
	if not _no_lan:
		_announce = PacketPeerUDP.new()
		_announce.set_broadcast_enabled(true)
	lobby_id = _new_lobby_id()
	owner_id = my_id
	is_host = true
	member_limit = clampi(limit, 2, 4)
	joinable = true
	members = [{"id": my_id, "name": my_name}]
	lobby_data = {}
	_kicked.clear()
	_resolve_stun()
	_start_room(lobby_id)
	print("[buckdroid] lobby hosted (local port %d, internet room on)" % _server.get_local_port())
	lobby_created.emit.call_deferred(true, lobby_id)
	lobby_joined.emit.call_deferred(lobby_id, ENTER_SUCCESS)


static func _new_lobby_id() -> int:
	# 18 digits (about 59 bits): the room code for internet play, so it must not be guessable. Exactly 18 because the
	# game's "join with pasted ID" only accepts 18 characters (the length of a Steam lobby ID).
	var c := Crypto.new()
	var b := c.generate_random_bytes(8)
	return 100000000000000000 + absi(b.decode_s64(0)) % 900000000000000000


func join_lobby(id: int) -> void:
	leave_lobby()
	if not available:
		lobby_joined.emit.call_deferred(id, ENTER_ERROR)
		return
	_joining = id
	_relayed = false
	_join_started = _now()
	print("[buckdroid] joining a lobby (local network and internet room)")
	_resolve_stun()
	_start_listening()
	_start_room(id)
	if _direct_host != "":
		var p := _direct_host.split(":")
		if p.size() == 2:
			_connect_to_host(p[0], int(p[1]))


func leave_lobby() -> void:
	for key in _peers.keys():
		if _peers[key].open:
			_send_ctl(_peers[key], {"t": "bye"})     # leaving on purpose: no reconnect grace on the other side
		_close_peer(_peers[key], false)
	_held.clear()
	_rejoining = false
	_outq.clear()
	_peers.clear()
	if _server:
		_server.stop()
		_server = null
	_announce = null
	if _room:
		_room.stop()
		_room = null
	_join_peer = null
	_joining = 0
	lobby_id = 0
	owner_id = 0
	is_host = false
	members.clear()
	lobby_data.clear()
	_inbox.clear()


func request_lobby_list() -> void:
	_start_listening()
	await get_tree().create_timer(ANNOUNCE_EVERY * 2.5).timeout
	var ids := []
	for id in _found:
		if _now() - _found[id].seen < ANNOUNCE_EVERY * 4:
			ids.append(id)
	lobby_list.emit(ids)


func found_lobby(id: int) -> Dictionary:
	return _found.get(id, {})


func set_data(key: String, value: String) -> void:
	if not is_host:
		return
	lobby_data[key] = value
	_broadcast_ctl({"t": "data", "k": key, "v": value})


func set_limit(limit: int) -> void:
	if is_host:
		member_limit = clampi(limit, 2, 4)


func member_name(id: int) -> String:
	for m in members:
		if m.id == id:
			return m.name
	if id == my_id:
		return my_name
	return "Player"


# --- game packets ----------------------------------------------------------------------------------------------------
func send_game(target: int, data: PackedByteArray) -> bool:
	if lobby_id == 0 or data.size() > MAX_GAME_PACKET:
		return false
	var msg := PackedByteArray([MSG_GAME])
	msg.resize(17)
	msg.encode_s64(1, my_id)
	msg.encode_s64(9, target)
	msg.append_array(data)
	if is_host:
		return _send_to_member(target, msg)
	var host: Peer = _peers.get(0)
	if _rejoining or host == null or not host.open:
		if _rejoining and _outq.size() < MAX_QUEUE:
			_outq.append(msg)
			return true
		return false
	return _send(host, msg)


## Host: send to a member, or hold the message while that member's connection comes back.
func _send_to_member(id: int, msg: PackedByteArray) -> bool:
	var p := _peer_by_id(id)
	if p != null and p.open:
		return _send(p, msg)
	if _held.has(id) and _held[id].queue.size() < MAX_QUEUE:
		_held[id].queue.append(msg)
		return true
	return false


func available_packet_size() -> int:
	return _inbox[0][1].size() if not _inbox.is_empty() else 0


func read_packet() -> Dictionary:
	if _inbox.is_empty():
		return {}
	var item = _inbox.pop_front()
	var waited: int = Engine.get_process_frames() - int(item[2]) if item.size() > 2 else 0
	queue_packets += 1
	queue_waited_frames += waited
	queue_max_wait = maxi(queue_max_wait, waited)
	return {"data": item[1], "steam_id_remote": item[0], "size": item[1].size()}


## Host: hands a member's packet to the game, which reads it with readP2PPacket.
func deliver_game(sender: int, data: PackedByteArray) -> void:
	_inbox.append([sender, data, Engine.get_process_frames()])


## Round trip to the other players in ms (the slowest connection), -1 when not measured yet.
func ping_ms() -> int:
	var worst := -1.0
	for p in _peers.values():
		if p.open and p.rtt >= 0.0:
			worst = maxf(worst, p.rtt)
	return int(round(worst))


## Called by the AfterGame child once the game's scripts have run this frame.
func _after_game() -> void:
	var want := lobby_id != 0
	if _wifi != null and want != _wifi_on:
		_wifi_on = want
		print("[buckdroid] low-latency Wi-Fi: %s" % _wifi.setActive(want))
	if not _read_backlog or _inbox.is_empty():
		return
	if _packet_manager == null or not is_instance_valid(_packet_manager) or not _packet_manager.is_inside_tree():
		_packet_manager = _find_script_node(get_tree().current_scene, "MP_PacketManager.gd")
		if _packet_manager == null:
			return
	var gs := get_node_or_null(^"/root/GlobalSteam")
	var limit: int = clampi(int(gs.get("PACKET_READ_LIMIT")) if gs and gs.get("PACKET_READ_LIMIT") != null else 32, 1, 64)
	var n := 1                          # the game already read one this frame
	while not _inbox.is_empty() and n < limit and lobby_id != 0:
		_packet_manager.read_p2p_packet()
		n += 1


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


func send_chat(text: String) -> void:
	text = text.strip_edges().substr(0, MAX_CHAT)
	if text == "" or lobby_id == 0:
		return
	var msg := PackedByteArray([MSG_CHAT])
	msg.resize(9)
	msg.encode_s64(1, my_id)
	msg.append_array(text.to_utf8_buffer())
	if is_host:
		for p in _peers.values():
			if p.open:
				_send(p, msg)
	elif _peers.has(0):
		_send(_peers[0], msg)
	chat_received.emit(my_id, text)


# --- voice -----------------------------------------------------------------------------------------------------------
## Sends one encoded voice frame (voice.gd) to everyone in the lobby: a member sends it to the host, the host to all.
func send_voice(seq: int, frame: PackedByteArray) -> void:
	if lobby_id == 0 or frame.is_empty() or frame.size() > MAX_VOICE_FRAME:
		return
	var msg := PackedByteArray([MSG_VOICE])
	msg.resize(11)
	msg.encode_s64(1, my_id)
	msg.encode_u16(9, seq & 0xFFFF)
	msg.append_array(frame)
	if is_host:
		for p in _peers.values():
			_send_voice(p, msg)
	elif _peers.has(0) and not _rejoining:
		_send_voice(_peers[0], msg)


func _send_voice(p: Peer, msg: PackedByteArray) -> void:
	if p.open and p.voice and p.id != 0 and p.vch and p.vch.get_ready_state() == WebRTCDataChannel.STATE_OPEN:
		p.vch.put_packet(msg)


func _voice_rate_ok(p: Peer) -> bool:
	var now := _now()
	if now - p.voice_window >= 1.0:
		p.voice_window = now
		p.voice_packets = 0
	p.voice_packets += 1
	return p.voice_packets <= MAX_VOICE_PACKETS_PER_SEC


func _receive_voice(p: Peer, raw: PackedByteArray) -> void:
	if raw.size() < 12 or raw.size() > 11 + MAX_VOICE_FRAME or raw[0] != MSG_VOICE or p.id == 0:
		return
	var sender := raw.decode_s64(1)
	if is_host:
		if sender != p.id:
			return                      # members can only speak for themselves
		for q in _peers.values():
			if q != p:
				_send_voice(q, raw)
	elif not _is_member(sender) or sender == my_id:
		return
	voice_received.emit(sender, raw.decode_u16(9), raw.slice(11))


# --- every frame -----------------------------------------------------------------------------------------------------
func _process(delta: float) -> void:
	if not available:
		return
	_poll_stun()
	_poll_discovery(delta)
	if _room:
		_room.poll()
		_poll_room_join()
	if _server:
		while _server.is_connection_available():
			_accept(_server.take_connection())
	var room_waiting := _join_peer != null and _join_peer.via_room and _join_peer.room_sid == ""
	if _joining != 0 and (_join_peer == null or room_waiting):
		var f: Dictionary = _found.get(_joining, {})
		if not f.is_empty():
			_connect_to_host(f.ip, f.port)       # on the same network: the direct local path wins
		elif not _rejoining and _now() - _join_started > ROOM_JOIN_TIMEOUT:
			if _join_peer:
				_close_peer(_join_peer, false)
				_peers.erase(0)
				_join_peer = null
			var id := _joining
			_joining = 0
			print("[buckdroid] join failed: no answer from a host in %d s (room servers connected: %d of %d)" % [
					int(ROOM_JOIN_TIMEOUT), _room.connected_count() if _room else 0, RoomSignal.BROKERS.size()])
			lobby_joined.emit(id, ENTER_DOESNT_EXIST)
	for key in _peers.keys():
		var p: Peer = _peers.get(key)
		if p:
			_poll_peer(p)
	var now := _now()
	if is_host:
		for id in _held.keys():
			if now - _held[id].since > REJOIN_GRACE:
				print("[buckdroid] member did not come back in time")
				_held.erase(id)
				if _remove_member(id):
					_broadcast_ctl({"t": "left", "id": id, "kicked": false})
					member_changed.emit(lobby_id, id, STATE_LEFT)
	elif _rejoining and now > _rejoin_until:
		print("[buckdroid] could not reconnect to the host")
		_give_up_host()


func _poll_discovery(delta: float) -> void:
	if is_host and _announce and joinable:
		_announce_timer -= delta
		if _announce_timer <= 0.0:
			_announce_timer = ANNOUNCE_EVERY
			var msg := JSON.stringify({"bd": PROTOCOL, "lobby": lobby_id, "port": _server.get_local_port(),
					"name": my_name, "members": members.size(), "limit": member_limit})
			_announce.set_dest_address("255.255.255.255", DISCOVERY_PORT)
			_announce.put_packet(msg.to_utf8_buffer())
	if _listen:
		while _listen.get_available_packet_count() > 0:
			var raw := _listen.get_packet()
			var ip := _listen.get_packet_ip()
			if raw.size() > 512:
				continue
			var m = JSON.parse_string(raw.get_string_from_utf8())
			if not (m is Dictionary) or int(m.get("bd", 0)) != PROTOCOL:
				continue
			var id := int(m.get("lobby", 0))
			if id <= 0 or id == lobby_id:
				continue
			_found[id] = {"ip": ip, "port": int(m.get("port", 0)), "name": _clean_name(str(m.get("name", ""))),
					"members": int(m.get("members", 0)), "limit": int(m.get("limit", 4)), "seen": _now()}


func _start_listening() -> void:
	if _listen or _no_lan:
		return
	_listen = PacketPeerUDP.new()
	if _listen.bind(DISCOVERY_PORT) != OK:
		push_warning("[buckdroid] lobby discovery port %d is busy" % DISCOVERY_PORT)


# --- connections -----------------------------------------------------------------------------------------------------
func _new_peer(via_room := false) -> Peer:
	var p := Peer.new()
	p.via_room = via_room
	p.pc = WebRTCPeerConnection.new()
	# Over the internet, public STUN servers tell each side its public address (local network: not needed). They are
	# given as addresses, not names: the WebRTC library looks a name up with a blocking lookup on the game's thread
	# when the connection starts, and on networks where that lookup hangs the game froze (tester report, 1.0.3).
	var urls := _stun_urls()
	p.pc.initialize({"iceServers": [{"urls": urls}] if via_room and not urls.is_empty() else []})
	p.ch = p.pc.create_data_channel("bd", {"negotiated": true, "id": 1})
	p.vch = p.pc.create_data_channel("bdv", {"negotiated": true, "id": 2, "ordered": false, "maxRetransmits": 0})
	p.pc.session_description_created.connect(func(type: String, sdp: String) -> void:
		p.pc.set_local_description(type, sdp)
		_signal(p, {"t": "sdp", "type": type, "sdp": sdp}))
	p.pc.ice_candidate_created.connect(func(media: String, index: int, cand: String) -> void:
		_signal(p, {"t": "cand", "media": media, "index": index, "name": cand}))
	p.started = _now()
	p.last_heard = _now()
	return p


func _connect_to_host(ip: String, port: int) -> void:
	if _join_peer != null and _join_peer.via_room and _join_peer.room_sid != "":
		return                           # already talking to the host through the room
	if _join_peer != null:
		_close_peer(_join_peer, false)
		_peers.erase(0)
	var p := _new_peer()
	p.key = 0
	p.tcp = StreamPeerTCP.new()
	if p.tcp.connect_to_host(ip, port) != OK:
		return
	_join_peer = p
	_peers[0] = p


func _accept(tcp: StreamPeerTCP) -> void:
	if _peers.size() >= member_limit - 1 or not (joinable or not _held.is_empty()):
		tcp.disconnect_from_host()
		return
	var p := _new_peer()
	p.key = _next_key
	_next_key += 1
	p.tcp = tcp
	_peers[p.key] = p


func _signal(p: Peer, msg: Dictionary) -> void:
	if p.tcp and p.tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		p.tcp.put_var(msg)
	elif p.via_room and _room:
		if msg.get("t") == "cand":
			if _no_direct or not _may_share(str(msg.get("name", ""))):
				return                   # never send this device's local network addresses over the internet
			p.cands.append(str(msg.name))
		if msg.get("t") == "sdp":
			msg = msg.duplicate()
			msg["sdp"] = _strip_private_candidates(str(msg.sdp))
			msg["relay"] = 1             # this version can fall back to the relay
			p.set_meta("sdp", msg)
			p.set_meta("sdp_at", _now())
		if not _lose_first:
			_room.send(p.room_sid, msg)


## Sends the offer or answer again, now with every candidate found since: the first one, and the candidates that
## followed it, may have gone out before the other side was listening (the host in another app, sharing the code).
func _resend_sdp(p: Peer) -> void:
	if not p.has_meta("sdp") or _now() - float(p.get_meta("sdp_at")) < OFFER_RETRY * 0.5:
		return
	p.set_meta("sdp_at", _now())
	var msg: Dictionary = p.get_meta("sdp").duplicate()
	var sdp := str(msg.sdp)
	if not sdp.ends_with("\n"):
		sdp += "\r\n"
	for c in p.cands:
		var line := "a=" + c.trim_prefix("a=").strip_edges()
		if not line in sdp:
			sdp += line + "\r\n"
	msg["sdp"] = sdp
	_room.send(p.room_sid, msg)


## Whether a candidate may leave this network. Addresses of this device ("typ host") stay private, except a public IPv6
## address: like the public IPv4 address from the STUN server it is what any server on the internet sees, and on mobile
## networks (shared IPv4, own IPv6) it is often the only direct path.
static func _may_share(cand: String) -> bool:
	if not " typ host" in cand:
		return true
	var f := cand.strip_edges().split(" ", false)
	if f.size() < 5 or not ":" in f[4]:
		return false
	var parts := f[4].split(":")
	if parts[0].length() != 4 or not parts[0].is_valid_hex_number():
		return false
	var first := parts[0].hex_to_int()
	if first == 0x2002 or (first == 0x2001 and parts[1] in ["", "0", "0000"]):
		return false                     # 6to4 and Teredo: tunnels made from the IPv4 address
	return first >= 0x2000 and first <= 0x3FFF


func _strip_private_candidates(sdp: String) -> String:
	var out := PackedStringArray()
	for line in sdp.split("\n"):
		if line.begins_with("a=candidate:") and (_no_direct or not _may_share(line)):
			continue
		out.append(line)
	return "\n".join(out)


# --- STUN server addresses, looked up in the background ----------------------------------------------------------------
func _resolve_stun() -> void:
	if _stun_started >= 0.0 and (not _stun_urls().is_empty() or _now() - _stun_started < 60.0):
		return                           # found already (or tried less than a minute ago)
	_stun_started = _now()
	for u in STUN:
		var rest: String = u.trim_prefix("stun:")
		var host := rest.get_slice(":", 0)
		_stun[u] = {"host": host, "port": rest.get_slice(":", 1), "ip": "", "state": 0,
				"rid": IP.resolve_hostname_queue_item(host, IP.TYPE_IPV4)}


func _poll_stun() -> void:
	for u in _stun:
		var e: Dictionary = _stun[u]
		if e.state != 0:
			continue
		var st := IP.get_resolve_item_status(e.rid)
		if st == IP.RESOLVER_STATUS_WAITING and _now() - _stun_started < STUN_WAIT:
			continue
		if st == IP.RESOLVER_STATUS_DONE:
			e.ip = str(IP.get_resolve_item_address(e.rid))
		e.state = 1 if e.ip != "" else 2
		IP.erase_resolve_item(e.rid)
		print("[buckdroid] STUN server %s: %s" % [e.host, "found" if e.state == 1 else "could not be looked up"])


## True once a STUN address is known, every lookup has ended, or the wait is over: connections can start.
func _stun_done() -> bool:
	if not _stun_urls().is_empty() or _now() - _stun_started >= STUN_WAIT:
		return true
	for u in _stun:
		if _stun[u].state == 0:
			return false
	return true


func _stun_urls() -> Array:
	var out := []
	for u in STUN:
		var e: Dictionary = _stun.get(u, {})
		if e.get("state", 0) == 1:
			out.append("stun:%s:%s" % [e.ip, e.port])
	return out


# --- the internet room ------------------------------------------------------------------------------------------------
func _start_room(id: int) -> void:
	if _room:
		_room.stop()
	_early.clear()
	_room = RoomSignal.new(str(id))
	_room.message.connect(_on_room)
	_room.start()


## Joining through the room: once a broker is connected, make one peer and send its offer to the room (to everyone:
## only the host answers). Resent until answered, since brokers deliver at most once.
func _poll_room_join() -> void:
	if is_host or _joining == 0 or _room == null or _room.connected_count() == 0 or not _stun_done():
		return
	if _join_peer == null:
		# Logged before the WebRTC calls: if one of them ever hangs, the log shows which (1.0.3 tester freeze).
		print("[buckdroid] room: starting the connection (STUN %d)" % _stun_urls().size())
		var p := _new_peer(true)
		p.key = 0
		_join_peer = p
		_peers[0] = p
		p.pc.create_offer()
		print("[buckdroid] room: asking the host to connect (%d room servers)" % _room.connected_count())
		return
	var jp := _join_peer
	if jp.via_room and not jp.open and jp.room_sid == "" and jp.has_meta("sdp") and _now() - float(jp.get_meta("sdp_at")) > OFFER_RETRY:
		_resend_sdp(jp)


func _on_room(from: String, m: Dictionary) -> void:
	var t := str(m.get("t", ""))
	var p: Peer = null
	for q in _peers.values():
		if q.via_room and q.room_sid == from:
			p = q
	if t == "rl":
		if p != null and p.link == null and is_host and p.id == 0:
			_start_relay(p)             # the joiner found no direct path
		if p != null and p.link != null:
			p.link.receive(m)
		return
	if t == "cand" and (p == null or (not is_host and p.room_sid == "")):
		if not _early.has(from) and _early.size() < 16:
			_early[from] = []
		if _early.has(from) and _early[from].size() < 16:
			_early[from].append(m)
		return
	if is_host:
		if p == null:
			if not _stun_done():
				return                  # the joiner sends its offer again every few seconds
			if t != "sdp" or str(m.get("type", "")) != "offer" or not (joinable or not _held.is_empty()) 					or _peers.size() >= member_limit - 1:
				return
			print("[buckdroid] room: a player asks to connect (STUN %d)" % _stun_urls().size())
			p = _new_peer(true)
			p.key = _next_key
			_next_key += 1
			p.room_sid = from
			p.relay_ok = int(m.get("relay", 0)) == 1
			_peers[p.key] = p
			p.pc.set_remote_description("offer", str(m.get("sdp", "")))
			_add_early(p)
			print("[buckdroid] room: a player is connecting")
			return
		if t == "sdp" and not p.open:
			_resend_sdp(p)              # the same offer again: our answer got lost
			return
	else:
		var jp := _join_peer
		if jp == null or not jp.via_room or _joining == 0:
			return
		if jp.room_sid == "":
			if t != "sdp" or str(m.get("type", "")) != "answer":
				return
			jp.room_sid = from          # the host
			jp.relay_ok = int(m.get("relay", 0)) == 1
			jp.started = _now()         # the time limit counts from here, not from the first time we asked
			jp.pc.set_remote_description("answer", str(m.get("sdp", "")))
			_add_early(jp)
			print("[buckdroid] room: the host answered, connecting directly")
			return
		p = jp
	if p and t == "cand" and p.link == null:
		p.pc.add_ice_candidate(str(m.get("media", "")), int(m.get("index", 0)), str(m.get("name", "")))


func _add_early(p: Peer) -> void:
	for m in _early.get(p.room_sid, []):
		p.pc.add_ice_candidate(str(m.get("media", "")), int(m.get("index", 0)), str(m.get("name", "")))
	_early.erase(p.room_sid)


# --- relay: the connection goes through the room servers ----------------------------------------------------------------
func _start_relay(p: Peer) -> void:
	p.link = RelayLink.new(_room, p.room_sid)
	p.pc.close()
	p.open = true
	p.voice = false
	p.started = _now()
	p.last_heard = _now()
	print("[buckdroid] no direct path, connecting through the room servers")


func _poll_relay(p: Peer) -> void:
	p.link.poll()
	for raw in p.link.take():
		if not _rate_ok(p, raw.size()):
			_drop(p, true, "sends too much")
			return
		_receive(p, raw)
		if _peers.get(p.key) != p:
			return
	var now := _now()
	if p.link.broken != "":
		_drop(p, false, p.link.broken)
		return
	if now - p.last_heard > (PEER_TIMEOUT if p.id != 0 else RELAY_JOIN_TIMEOUT):
		if not is_host and _joining != 0 and not _rejoining:
			print("[buckdroid] the room servers did not carry the connection either")
			_join_failed(p, "Could not connect to the host. Try again, or another network.")
		else:
			_drop(p, false, "silent for %d s" % int(now - p.last_heard))
		return
	if not p.has_meta("hb") or now - float(p.get_meta("hb")) > RELAY_HEARTBEAT:
		p.set_meta("hb", now)
		_send_ctl(p, {"t": "ping", "ms": Time.get_ticks_msec()})


func _say_hello(p: Peer) -> void:
	_send_ctl(p, {"t": "hello", "proto": PROTOCOL, "ver": game_version, "id": my_id, "name": my_name, "voice": 1})


func _join_failed(p: Peer, text: String) -> void:
	var id := _joining
	_joining = 0
	_close_peer(p, false)
	_peers.erase(0)
	_join_peer = null
	if p.via_room:
		_toast(text)
	lobby_joined.emit(id, ENTER_ERROR)


func _poll_peer(p: Peer) -> void:
	if p.link != null:
		_poll_relay(p)
		return
	if p.tcp:
		p.tcp.poll()
		var st := p.tcp.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			if not is_host and p.pc.get_signaling_state() == WebRTCPeerConnection.SIGNALING_STATE_STABLE \
					and not p.open and not p.has_meta("offered"):
				p.set_meta("offered", true)
				p.pc.create_offer()
			while p.tcp.get_available_bytes() > 0:
				if p.tcp.get_available_bytes() > 256 * 1024:
					_close_peer(p, true)
					return
				var m = p.tcp.get_var(false)
				if not (m is Dictionary):
					break
				if m.get("t") == "sdp" and m.get("type") in ["offer", "answer"]:
					p.pc.set_remote_description(str(m.type), str(m.sdp))
				elif m.get("t") == "cand":
					p.pc.add_ice_candidate(str(m.get("media", "")), int(m.get("index", 0)), str(m.get("name", "")))
	p.pc.poll()
	if not p.open:
		if p.ch.get_ready_state() == WebRTCDataChannel.STATE_OPEN:
			p.open = true
			p.last_heard = _now()
			print("[buckdroid] connected %s in %.1f s" % ["over the internet" if p.via_room else "on the local network",
					_now() - p.started])
			if not is_host:
				_say_hello(p)
		elif not is_host and p.relay_ok and p.room_sid != "" and (_now() - p.started > RELAY_AFTER
				or (_rejoining and _relayed) or p.pc.get_connection_state() == WebRTCPeerConnection.STATE_FAILED):
			_relayed = true
			_start_relay(p)
			_say_hello(p)
		elif _now() - p.started > (JOIN_TIMEOUT * (3 if p.relay_ok else 2) if p.via_room else JOIN_TIMEOUT):
			if not (p.via_room and p.room_sid == "" and not is_host):
				print("[buckdroid] direct connection failed (%s, connection state %d, gathering state %d)" % [
						"internet" if p.via_room else "local network", p.pc.get_connection_state(),
						p.pc.get_gathering_state()])
			if not is_host and _joining != 0:
				if p.via_room and p.room_sid == "":
					return                       # nobody answered yet: the lobby timeout above decides
				if _rejoining:
					_close_peer(p, false)        # this attempt failed; the next one starts on the next frame
					_peers.erase(0)
					_join_peer = null
					return
				# The host answered, no direct path got through, and its version is too old for the relay.
				_join_failed(p, "Could not connect. Ask the host to update Buckdroid Roulette, or use the same Wi-Fi.")
			else:
				_close_peer(p, false)
				_peers.erase(p.key)
		return
	if p.tcp and p.id != 0:
		p.tcp.disconnect_from_host()   # signalling done
		p.tcp = null
	while p.ch.get_available_packet_count() > 0:
		var raw := p.ch.get_packet()
		if not _rate_ok(p, raw.size()):
			_drop(p, true, "sends too much")
			return
		_receive(p, raw)
		if not _peers.has(p.key):
			return
	if p.vch:
		while p.vch.get_available_packet_count() > 0:
			var vraw := p.vch.get_packet()
			if p.voice and _voice_rate_ok(p):
				_receive_voice(p, vraw)
	var now := _now()
	var cs := p.pc.get_connection_state()
	var why := ""
	if cs == WebRTCPeerConnection.STATE_FAILED:
		why = "connection failed"
	elif cs == WebRTCPeerConnection.STATE_CLOSED:
		why = "connection closed"
	elif p.ch.get_ready_state() == WebRTCDataChannel.STATE_CLOSED:
		why = "data channel closed"
	elif now - p.last_heard > PEER_TIMEOUT:
		why = "silent for %d s" % int(now - p.last_heard)
	if why != "":
		_drop(p, false, why)
		return
	if not p.has_meta("hb") or now - float(p.get_meta("hb")) > HEARTBEAT_EVERY:
		p.set_meta("hb", now)
		_send_ctl(p, {"t": "ping", "ms": Time.get_ticks_msec()})


func _rate_ok(p: Peer, size: int) -> bool:
	var now := _now()
	if now - p.window_start >= 1.0:
		p.window_start = now
		p.window_packets = 0
		p.window_bytes = 0
	p.window_packets += 1
	p.window_bytes += size
	return p.window_packets <= MAX_PACKETS_PER_SEC and p.window_bytes <= MAX_BYTES_PER_SEC


func _receive(p: Peer, raw: PackedByteArray) -> void:
	if raw.is_empty():
		return
	p.last_heard = _now()
	match raw[0]:
		MSG_CTL:
			if raw.size() > 16 * 1024:
				return
			var m = bytes_to_var(raw.slice(1))
			if m is Dictionary:
				_on_ctl(p, m)
		MSG_GAME:
			if raw.size() < 17 or p.id == 0 and is_host:
				return
			var sender := raw.decode_s64(1)
			var target := raw.decode_s64(9)
			var data := raw.slice(17)
			if not _game_packet_ok(data):
				return
			if is_host:
				if sender != p.id:
					return                  # members can only speak for themselves
				if target == my_id:
					var guard := get_node_or_null(^"/root/BuckdroidMatchGuard")
					if guard == null or not guard.keep(sender, data):   # (kept: a request the match isn't ready for yet)
						deliver_game(sender, data)
				else:
					_send_to_member(target, raw)   # forwarded unchanged: the target sees the real sender
			else:
				if _is_member(sender):
					_inbox.append([sender, data, Engine.get_process_frames()])
		MSG_CHAT:
			if raw.size() < 9 or raw.size() > 9 + MAX_CHAT * 4:
				return
			var sender := raw.decode_s64(1)
			if is_host:
				if sender != p.id:
					return
				for q in _peers.values():
					if q != p and q.open:
						_send(q, raw)
			elif not _is_member(sender):
				return
			var text := raw.slice(9).get_string_from_utf8().substr(0, MAX_CHAT)
			chat_received.emit(sender, text)


## The game decompresses packets with no size limit: refuse anything that would unpack to more than MAX_GAME_UNPACKED.
func _game_packet_ok(data: PackedByteArray) -> bool:
	if data.is_empty() or data.size() > MAX_GAME_PACKET:
		return false
	var out := data.decompress_dynamic(MAX_GAME_UNPACKED, FileAccess.COMPRESSION_GZIP)
	return not out.is_empty() and out.size() < MAX_GAME_UNPACKED


func _on_ctl(p: Peer, m: Dictionary) -> void:
	var t := str(m.get("t", ""))
	if t == "ping":
		_send_ctl(p, {"t": "pong", "ms": int(m.get("ms", 0))})
		return
	if t == "pong":
		var sent := int(m.get("ms", 0))
		var r := float(Time.get_ticks_msec() - sent)
		if sent > 0 and r >= 0.0 and r < 10000.0:
			p.rtt = r if p.rtt < 0.0 else p.rtt * 0.7 + r * 0.3
		return
	if t == "bye":
		p.set_meta("bye", true)
		_drop(p, false, "left")
		return
	if t == "lost" and is_host and p.link:
		_drop(p, false, "its relay connection was lost")
		return
	if is_host:
		if t == "hello" and p.id == 0 and _held.has(int(m.get("id", 0))):
			# A member whose connection dropped is back: same seat, and what was held for it goes out now.
			var rid := int(m.get("id", 0))
			p.id = rid
			p.name = member_name(rid)
			p.voice = int(m.get("voice", 0)) == 1 and p.link == null
			_send_ctl(p, {"t": "welcome", "lobby": lobby_id, "owner": my_id, "members": members, "data": lobby_data,
					"limit": member_limit, "rejoin": true, "voice": 1})
			for msg in _held[rid].queue:
				_send(p, msg)
			print("[buckdroid] member reconnected after %.1f s (%d held messages)" % [_now() - _held[rid].since, _held[rid].queue.size()])
			_held.erase(rid)
			return
		if t == "hello" and p.id == 0:
			var id := int(m.get("id", 0))
			var deny := 0
			if int(m.get("proto", 0)) != PROTOCOL:
				deny = ENTER_ERROR
			elif str(m.get("ver", "")) != game_version:
				deny = ENTER_NOT_ALLOWED
			elif id <= 0 or _is_member(id) or id in _kicked or not joinable:
				deny = ENTER_NOT_ALLOWED       # (not joinable: the match has started; only held seats come back)
			elif members.size() >= member_limit:
				deny = ENTER_FULL
			if deny != 0:
				_send_ctl(p, {"t": "deny", "code": deny})
				_close_peer(p, false)
				_peers.erase(p.key)
				return
			p.id = id
			p.name = _clean_name(str(m.get("name", "")))
			p.voice = int(m.get("voice", 0)) == 1 and p.link == null
			members.append({"id": id, "name": p.name})
			_send_ctl(p, {"t": "welcome", "lobby": lobby_id, "owner": my_id, "members": members, "data": lobby_data,
					"limit": member_limit, "voice": 1})
			for q in _peers.values():
				if q != p and q.open and q.id != 0:
					_send_ctl(q, {"t": "joined", "id": id, "name": p.name})
			member_changed.emit(lobby_id, id, STATE_ENTERED)
		return
	# member side
	match t:
		"welcome":
			p.voice = int(m.get("voice", 0)) == 1 and p.link == null
			if _rejoining:
				_finish_rejoin(p, m)
				return
			var id := _joining
			_joining = 0
			lobby_id = int(m.get("lobby", id))
			owner_id = int(m.get("owner", 0))
			member_limit = int(m.get("limit", 4))
			members.clear()
			for e in m.get("members", []):
				if e is Dictionary:
					members.append({"id": int(e.get("id", 0)), "name": _clean_name(str(e.get("name", "")))})
			lobby_data = {}
			var d = m.get("data", {})
			if d is Dictionary:
				for k in d:
					lobby_data[str(k)] = str(d[k])
			p.id = owner_id
			p.name = member_name(owner_id)
			if p.link != null:
				print("[buckdroid] connected through the room servers in %.1f s" % (_now() - p.started))
				_toast("Connected through a relay. Voice chat is off for you in this lobby.")
			elif _room:
				_room.stop()
				_room = null
			lobby_joined.emit(lobby_id, ENTER_SUCCESS)
		"deny":
			if _rejoining:
				_close_peer(p, false)
				_peers.erase(0)
				_give_up_host()
				return
			var id := _joining
			_joining = 0
			_close_peer(p, false)
			_peers.erase(0)
			_join_peer = null
			var code := int(m.get("code", ENTER_ERROR))
			lobby_joined.emit(id, code if code in [ENTER_DOESNT_EXIST, ENTER_NOT_ALLOWED, ENTER_FULL] else ENTER_ERROR)
		"joined":
			var id := int(m.get("id", 0))
			if id > 0 and not _is_member(id):
				members.append({"id": id, "name": _clean_name(str(m.get("name", "")))})
				member_changed.emit(lobby_id, id, STATE_ENTERED)
		"left":
			var id := int(m.get("id", 0))
			_remove_member(id)
			member_changed.emit(lobby_id, id, STATE_KICKED if m.get("kicked", false) else STATE_LEFT)
		"data":
			lobby_data[str(m.get("k", ""))] = str(m.get("v", ""))


func _drop(p: Peer, kicked: bool, why := "") -> void:
	var id := p.id
	var on_purpose := kicked or p.has_meta("bye")
	if kicked and p.link:
		_send_ctl(p, {"t": "bye"})       # a closed direct connection tells the player; a relay has to say it
	if p.link and not is_host and not on_purpose:
		_send_ctl(p, {"t": "lost"})      # the host holds the seat at once instead of waiting out the silence
	_close_peer(p, false)
	_peers.erase(p.key)
	if is_host:
		if id == 0 or not _is_member(id):
			return
		if not on_purpose:
			# Keep the seat: the member's game reconnects through the room (mobile networks drop connections).
			print("[buckdroid] lost a member (%s), holding its seat for %d s" % [why, int(REJOIN_GRACE)])
			_held[id] = {"since": _now(), "queue": []}
			return
		print("[buckdroid] member gone (%s)" % why)
		_remove_member(id)
		if kicked:
			_kicked.append(id)
		_broadcast_ctl({"t": "left", "id": id, "kicked": kicked})
		member_changed.emit(lobby_id, id, STATE_KICKED if kicked else STATE_LEFT)
	elif lobby_id != 0:
		if on_purpose or _rejoining:
			print("[buckdroid] the host is gone (%s)" % why)
			_give_up_host()
			return
		# Reconnect through the room (and the local network) to the same host; the game does not notice.
		print("[buckdroid] lost the connection to the host (%s), reconnecting" % why)
		_rejoining = true
		_rejoin_until = _now() + REJOIN_GRACE
		_join_peer = null
		_joining = lobby_id
		_join_started = _now()
		_start_listening()
		_start_room(lobby_id)


## Member: the host could not be reached again. The lobby ends: tell the game every other member left.
func _give_up_host() -> void:
	_rejoining = false
	_outq.clear()
	_joining = 0
	if _room:
		_room.stop()
		_room = null
	for mm in members.duplicate():
		if mm.id != my_id:
			_remove_member(mm.id)
			member_changed.emit(lobby_id, mm.id, STATE_LEFT)
	owner_id = my_id


## Member: back in after a dropped connection. Catch up on members that came or went, then send what was held.
func _finish_rejoin(p: Peer, m: Dictionary) -> void:
	var before := {}
	for mm in members:
		before[mm.id] = mm.name
	members.clear()
	for e in m.get("members", []):
		if e is Dictionary:
			members.append({"id": int(e.get("id", 0)), "name": _clean_name(str(e.get("name", "")))})
	for mm in members:
		if not before.has(mm.id):
			member_changed.emit(lobby_id, mm.id, STATE_ENTERED)
		before.erase(mm.id)
	for gone in before:
		member_changed.emit(lobby_id, gone, STATE_LEFT)
	p.id = owner_id
	p.name = member_name(owner_id)
	_joining = 0
	_rejoining = false
	if _room and p.link == null:
		_room.stop()
		_room = null
	print("[buckdroid] reconnected to the host (%d held messages)" % _outq.size())
	for msg in _outq:
		_send(p, msg)
	_outq.clear()


func kick(id: int) -> void:
	if is_host:
		var p := _peer_by_id(id)
		if p:
			_drop(p, true)


func _close_peer(p: Peer, _rude: bool) -> void:
	if p.tcp:
		p.tcp.disconnect_from_host()
		p.tcp = null
	if p.link:
		p.link.flush()                   # a goodbye or a refusal still goes out
		print("[buckdroid] relay closed: %d messages, %d KB sent, %d repeated" % [p.link.sent_messages,
				p.link.sent_bytes / 1024, p.link.resent])
		p.link = null
		p.open = false
	if p.pc:
		p.pc.close()


func _send(p: Peer, msg: PackedByteArray) -> bool:
	if p.link:
		return p.link.put(msg)
	return p.open and p.ch.get_ready_state() == WebRTCDataChannel.STATE_OPEN and p.ch.put_packet(msg) == OK


func _send_ctl(p: Peer, m: Dictionary) -> void:
	var msg := PackedByteArray([MSG_CTL])
	msg.append_array(var_to_bytes(m))
	_send(p, msg)


func _broadcast_ctl(m: Dictionary) -> void:
	for p in _peers.values():
		if p.open and p.id != 0:
			_send_ctl(p, m)


func _peer_by_id(id: int) -> Peer:
	for p in _peers.values():
		if p.id == id:
			return p
	return null


func _is_member(id: int) -> bool:
	for m in members:
		if m.id == id:
			return true
	return false


func _remove_member(id: int) -> bool:
	for i in members.size():
		if members[i].id == id:
			members.remove_at(i)
			return true
	return false


func _toast(text: String) -> void:
	var t := get_node_or_null(^"/root/BuckdroidToast")
	if t and t.has_method("show_text"):
		t.show_text(text, 5.0)


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
