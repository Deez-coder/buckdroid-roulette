extends RefCounted
## RelayLink - carries one player's connection through the room servers when no direct path exists (strict mobile or
## router NAT on both sides). Original code, part of Buckdroid Roulette (GPL-3.0-or-later). See docs/MULTIPLAYER.md.
##
## The room (room_signal.gd) encrypts and authenticates every message, but its brokers may lose, repeat or reorder them.
## This makes a reliable, ordered link out of that, like the WebRTC data channel it replaces: messages go into one byte
## stream (4 bytes length, then the message), the stream is cut into numbered chunks, the receiver confirms the next
## number it expects, and chunks that are not confirmed in time are sent again.
##   {"t": "rl", "s": chunk number, "a": next number expected, "d": base64}    a confirmation alone has no "s" and "d"
## Kept light for the public servers: small messages are gathered for a moment, and a chunk first goes through one server
## only (the one the other side's messages arrive from first); only a repeat goes through all of them.

const CHUNK := 8 * 1024
const MAX_IN_FLIGHT := 16
const MAX_AHEAD := 64
const MAX_QUEUED := 2 * 1024 * 1024
const MAX_MESSAGE := 128 * 1024
const GATHER := 0.03
const ACK_DELAY := 0.15
const RESEND_AFTER := 1.5
const RESEND_MAX := 6.0

var broken := ""                  # why the link can't go on ("" = fine)
var sent_messages := 0            # statistics for the log
var sent_bytes := 0
var resent := 0

var _room: RefCounted
var _to := ""
var _stream := PackedByteArray()  # waiting to be cut into chunks
var _stream_since := -1.0
var _flight: Array = []           # [{s, d, at, tries}] sent, not confirmed yet
var _next_out := 0
var _next_in := 0
var _ahead := {}                  # chunks that arrived early: number -> bytes
var _in := PackedByteArray()
var _ack_at := -1.0


func _init(room: RefCounted, to: String) -> void:
	_room = room
	_to = to


func put(msg: PackedByteArray) -> bool:
	if broken != "" or msg.size() > MAX_MESSAGE:
		return false
	if _stream.size() + msg.size() > MAX_QUEUED:
		broken = "too much waiting to be sent"
		return false
	var head := PackedByteArray()
	head.resize(4)
	head.encode_u32(0, msg.size())
	_stream.append_array(head)
	_stream.append_array(msg)
	if _stream_since < 0.0:
		_stream_since = _now()
	return true


## A room message for this link.
func receive(m: Dictionary) -> void:
	var acked := int(m.get("a", 0))
	while not _flight.is_empty() and int(_flight[0].s) < acked:
		_flight.pop_front()
	if not m.has("s"):
		return
	var s := int(m.s)
	if _ack_at < 0.0:
		_ack_at = _now() + ACK_DELAY
	if s < _next_in or s >= _next_in + MAX_AHEAD or _ahead.has(s):
		return                        # a repeat: confirmed again above
	_ahead[s] = Marshalls.base64_to_raw(str(m.get("d", "")))
	while _ahead.has(_next_in):
		_in.append_array(_ahead[_next_in])
		_ahead.erase(_next_in)
		_next_in += 1


## The complete messages that arrived, in order.
func take() -> Array[PackedByteArray]:
	var out: Array[PackedByteArray] = []
	var at := 0
	while _in.size() - at >= 4:
		var size := _in.decode_u32(at)
		if size > MAX_MESSAGE:
			broken = "unreadable data"
			break
		if _in.size() - at - 4 < size:
			break
		out.append(_in.slice(at + 4, at + 4 + size))
		at += 4 + size
	if at > 0:
		_in = _in.slice(at)
	return out


func poll() -> void:
	var now := _now()
	if _stream_since >= 0.0 and now - _stream_since >= GATHER:
		flush()
	if _room.connected_count() > 0:       # no server right now: the room reconnects by itself, keep everything
		for c in _flight.slice(0, 4):
			if now - c.at > minf(RESEND_MAX, RESEND_AFTER * (1 + c.tries)):
				c.at = now
				c.tries += 1
				resent += 1
				_send_chunk(c, true)
	if _ack_at >= 0.0 and now >= _ack_at:
		_ack_at = -1.0
		_room.send(_to, {"t": "rl", "a": _next_in}, true)


## Sends what is waiting right away (also called before the link closes, so a goodbye gets out).
func flush() -> void:
	while not _stream.is_empty() and _flight.size() < MAX_IN_FLIGHT:
		var c := {"s": _next_out, "d": Marshalls.raw_to_base64(_stream.slice(0, CHUNK)), "at": _now(), "tries": 0}
		_stream = _stream.slice(CHUNK)
		_next_out += 1
		_flight.append(c)
		_send_chunk(c, false)
	if _stream.is_empty():
		_stream_since = -1.0


func _send_chunk(c: Dictionary, everywhere: bool) -> void:
	_ack_at = -1.0                        # every chunk carries the confirmation too
	sent_messages += 1
	sent_bytes += str(c.d).length()
	_room.send(_to, {"t": "rl", "s": c.s, "a": _next_in, "d": c.d}, not everywhere)


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
