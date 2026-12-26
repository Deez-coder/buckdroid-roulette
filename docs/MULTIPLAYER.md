# Multiplayer plan (recon 2026-11-24)

Goal (user decision): online multiplayer between phones, peer-to-peer, by room code, plus local Wi-Fi play and an in-game
chat. No Steam: Android has no Steam client, and this project never fakes or bypasses Steam logins, so play with PC Steam
players is out of scope.

## What the game asks for (recon of the game's own scripts, local only)

The game does **not** use Godot's high-level multiplayer (no `@rpc`, no MultiplayerPeer). Everything goes through
GodotSteam calls, almost all in four scripts:

| Area | Steam calls | Where |
| --- | --- | --- |
| Lobbies | `createLobby`, `joinLobby`, `leaveLobby`, `getNumLobbyMembers`, `getLobbyMemberByIndex`, `getLobbyOwner`, `setLobbyData`/`getLobbyData`, `setLobbyType`, `setLobbyJoinable`, `setLobbyMemberLimit`; signals `lobby_created`, `lobby_joined` (with Steam's enter-response codes), `lobby_chat_update` (entered / left / kicked) | MP_LobbyManager |
| Traffic | `sendP2PPacket(target, bytes, P2P_SEND_RELIABLE, channel)`, `getAvailableP2PPacketSize`, `readP2PPacket`, `acceptP2PSessionWithUser`, `closeP2PSessionWithUser`, `allowP2PPacketRelay`; signals `p2p_session_request`, `p2p_session_connect_fail` | MP_PacketManager |
| Public list | `requestLobbyList`, distance and count filters, `lobby_match_list` | MP_Matchmaking |
| Names, invites | `getFriendPersonaName`, `getPlayerAvatar` / `avatar_loaded`, `activateGameOverlayInviteDialog`, `join_requested`, `persona_state_change` | several |

How the game uses them:
- **Star around the host.** Clients send to the host (`send_p2p_packet_directly_to_host` / `_through_host`) and the host
  forwards to everyone. A client already drops packets that are not from the host, and everyone drops packets from
  kicked players (`USER_ID_LIST_TO_IGNORE`).
- **Packets** are `var_to_bytes(Dictionary)`, GZIP-compressed, sent reliable. The receiver decompresses with no size limit
  and decodes with `bytes_to_var` (objects not allowed, so no code can arrive this way).
- **Joining by code already exists:** the lobby screen has "copy lobby ID" and "join with pasted ID" (clipboard). A room
  code can therefore simply *be* the lobby ID the game shows and pastes.
- The game has its own version check between host and clients, and kicking by the host.
- Leaderboards and achievements are separate (single player) and stay stubbed.

**Consequence:** the whole network layer can live in our Steam replacement (`src/platform/steam_stub.gd` and new code
behind it). The game's scripts stay unchanged; the game "thinks" it is talking to Steam.

## Design

### Connections: direct, phone to phone
- **WebRTC data channels** (Godot's WebRTC API, with the official `webrtc-native` GDExtension, MIT, built from source
  for arm64 and added to the APK). One reliable, ordered channel for game packets (= `P2P_SEND_RELIABLE`), one for chat
  and our own control messages.
- **Topology:** every client connects to the host only (the game's own star). All game traffic travels directly between
  the phones, unless no direct path exists (see "Relay" at the end, 1.0.7).
- **Getting through routers:** ICE with public STUN servers (Google, Cloudflare). Works for most home Wi-Fi and many mobile
  networks. Where both sides sit behind strict carrier NAT, a direct path is impossible: since 1.0.7 the
  connection then goes through the room servers ("Relay" at the end). The TURN setting planned here was never built.

### Room codes and signalling (the only part that touches third parties)
- The host's lobby gets a **room code**: 10 characters of base32 (50 random bits), shown and copied by the game's own
  "copy lobby ID" button (the code encodes into the 64-bit lobby ID the game expects).
- To find each other, phones exchange a few messages (WebRTC offer and answer) through **public signalling points**,
  several at once for redundancy: public WebTorrent trackers (made for exactly this) and public MQTT brokers over
  secure WebSockets. Nothing to host or pay for.
- **The signalling points learn nothing useful:** the room is addressed by `SHA-256("buckdroid" + code)`, never the code,
  and every message is encrypted and authenticated with a key derived from the code (AES-256-CBC + HMAC-SHA-256,
  encrypt-then-MAC, from Godot's Crypto classes). A relay can drop messages but cannot read, forge or redirect them.
- **No man in the middle:** the WebRTC offer and answer carry each side's DTLS certificate fingerprint. Since those
  messages are authenticated with the room key, a connection only completes with someone who knows the code.

### Local Wi-Fi play
- Same lobby code flow, plus discovery: the host announces its lobby on the local network (UDP broadcast, port in the
  dynamic range), and the game's own lobby list (`requestLobbyList`) shows lobbies on this network. Signalling then runs
  directly over the local network, so local play works without internet.
- The internet lobby list stays empty (no public lobby directory: avoids strangers and abuse).

### Security and safety
- **Encrypted end to end:** WebRTC always encrypts (DTLS 1.2+, SRTP not used); signalling is encrypted as above.
- **Only invited players:** joining needs the room code; the host's game can kick (the game's own button), and a kicked
  player's ID is refused on reconnect for that lobby.
- **Untrusted input:** before handing a packet to the game, our layer checks size (max 64 KB compressed) and decompresses
  it itself with a limit (max 1 MB) so a hostile peer cannot send a GZIP bomb into the game's unlimited decompress.
  Per-peer rate limits (packets per second, bytes per second); a peer over the limit is dropped.
- **Identity:** each install gets a random 64-bit player ID (stored in the app folder) and the player's chosen nickname
  (launcher setting). No accounts, no phone numbers, no Steam data.
- **Keeping IP addresses hidden as far as a direct connection allows** (user request):
  - *Clients never see each other's address:* each client connects only to the host, and the host forwards. Only the
    host learns the clients' public addresses, and the clients learn only the host's.
  - *No private network addresses leak:* in room-code play our layer removes local (host) candidates from the offer and
    answer, so a phone's home-network or carrier-internal address is never sent; only the public address that the
    STUN server reports and, since 1.0.7, the phone's public IPv6 address (often the only direct path on mobile data). Local candidates are kept only in local Wi-Fi play, where everyone is on the same network anyway.
  - *Nothing on screen:* the game and our layer never show, log or put an address in the telemetry or chat; player IDs are
    random numbers unrelated to the address.
  - *Signalling points* see the address their WebSocket comes from (as any website does), but not the offer contents,
    which are encrypted.
  - *Full hiding needs a relay:* the host's public address can only be hidden from clients if traffic goes through a
    relay. The advanced TURN setting has a "Relay only" switch (ICE policy `relay`) that sends everything through the
    player's own relay, so no peer learns the player's address at all.
  - The app explains this in one line next to the multiplayer settings.
- Stays within the hard rules: our code only, no game assets, nothing about DRM.

### Consistency
- Reliable ordered channels match what the game expects from Steam reliable packets.
- Heartbeats every 2 s; a peer counts as gone when its WebRTC connection fails or after 60 s of silence (loading a match can freeze a game for several seconds), reported to the game as `lobby_chat_update` LEFT.
- Network changes (Wi-Fi to mobile data): ICE restart within a 15 s grace period before counting the peer as gone.
- Our handshake carries the protocol version and the converted game's version (from versions.json); mismatches are
  refused with a clear message before the game's own version check.
- Host leaves: Steam would pick a new owner; with a star the lobby ends cleanly for everyone, with a message. Host
  migration (clients reconnecting to a new host) is a later step.

### In-game chat
- Done (src/ui/chat.gd, BuckdroidChat): a CHAT button at the top right in the lobby and during a multiplayer match opens
  a chat box (last 40 messages kept, 9 shown, text field, SEND). The box lifts above the phone keyboard while typing.
  While it is closed, a new message shows for 4 s under the button and the button counts unread messages.
- Messages go to the host, which forwards them (same star). Plain text only (control characters removed, no BBCode),
  200 characters, 1 message per second per player, shown with the sender's nickname. The launcher's chat switch
  (multiplayer.ini chat) turns it off entirely.
- Taps on our own boxes are handled before the game sees them (BuckdroidChat.consume_tap, called by BuckdroidTouch), so
  they never also click the table or the lobby behind them. In Buttons mode the on-screen pad lets taps through on menu
  and lobby screens and on our boxes (TouchPad.setPassThrough / setPassRects).
- Later: per-player mute.

### Voice chat
- Done (src/net/voice.gd, BuckdroidVoice): a mic button left of the CHAT text (lobby and match, while in a lobby;
  multiplayer.ini voice). voice_mode toggle (default: tap switches the mic; a loudness gate, RMS 0.012 with 0.4 s hang,
  decides when frames go out) or hold (sent while held). The mic starts off in every lobby. Touch: BuckdroidTouch hands a
  finger that lands on the button to BuckdroidVoice.press_at/release in every control mode (so hold works in Trackpad
  and Buttons modes too); the button is also a registered overlay (pad pass rects, consume_tap).
- Capture: AudioServer.get_input_frames (no capture bus), averaged down to 16 kHz mono, 320-sample frames, IMA ADPCM
  with a per-frame header (163 bytes). Android: OS.request_permission("RECORD_AUDIO") first; the engine starts the
  input itself when the permission is granted, voice.gd then takes it over or stops it. Engine patch 46-0020 sets
  SL_ANDROID_RECORDING_PRESET_VOICE_COMMUNICATION on the OpenSL recorder (AEC/NS/AGC).
- Transport: MSG_VOICE (4) = sender s64, seq u16, frame, on a second negotiated data channel ("bdv", id 2,
  ordered false, maxRetransmits 0). Members send to the host; the host checks the sender is that peer, plays it and
  forwards to the other voice-capable peers. Peers say "voice": 1 in hello/welcome; nobody sends voice to a peer that
  did not (older versions would reset the unknown stream). Separate limit: 200 voice packets/s per peer.
- Playback: one AudioStreamGenerator (16 kHz) per speaker, frames ordered by seq, 3-frame start buffer, kept at most
  100 ms ahead, late frames dropped, a frame skipped every 0.25 s while more than 4 wait (hitch catch-up), freed after
  10 s of silence. Speaking = a frame in the last 0.3 s.
- Indicators: match name tags (MP_UserInstanceHandler.instance_property_array -> state_manager.nametag, a Label3D):
  a Sprite3D child with the label's billboard/no-depth settings, placed with its offset (follows the billboard) left
  of the measured text width, so it fits any name length. Lobby list (MP_LobbyUI.array_members, same order as
  GlobalSteam.LOBBY_MEMBERS): a TextureRect right of the measured name; your own shows while you are sent.
- The friend's icon is black/dark grey; voice.gd adds a white 8 px (one icon pixel) outline at load so it shows on dark
  screens, and tints it (green while sending / on the lobby list, red slash while the mic is off).
- Verified on PC (two copies over the internet room, a test tone via --bd-voice-tone): 50 frames/s delivered, none
  late, ping unchanged (20-30 ms), icons on the name tag and the lobby list.

### Lobby codes
- The lobby ID (18 digits, ~60 random bits) is shown, copied and typed as a 12-character Crockford base32 code
  (src/net/lobby_code.gd). The number itself is unchanged, so signalling, room lookup and its encryption keep the full
  randomness; the code is not shortened further for that reason. 18-digit IDs are still accepted everywhere.

### Latency
- The game reads one packet per frame; with multiplayer.ini read_backlog = on (default) the rest of a burst is handed to
  the game's own read_p2p_packet() in the same frame (up to the game's PACKET_READ_LIMIT). BuckdroidNet receives before
  the game's scripts run (process_priority -1000), its AfterGame child runs after them (1000).
- Android: the low-latency Wi-Fi lock (WIFI_MODE_FULL_LOW_LATENCY, API 29+) is held while in a lobby (NetLatency.java).
- The heartbeat measures the round trip; the performance overlay shows "ping" while in a lobby.

## Steps
1. **Spike:** build `webrtc-native` for Android arm64 and Windows, load it from our payload in the converted game, and
   connect the phone to the PC build over a local test (proves the GDExtension loads on 4.6 and the data channel works).
2. **Steam replacement, lobbies and packets:** emulate the calls above over a transport interface, first with a local
   loopback transport for tests (two game instances on the PC), then WebRTC.
3. **Local Wi-Fi:** discovery and local signalling. Test phone and PC on the same network.
4. **Room codes:** public signalling with encryption; test phone on mobile data with the PC on home Wi-Fi.
5. **Security limits, heartbeats, reconnects.**
6. **Chat.**
7. Launcher: nickname, chat on/off, optional TURN server; remove the current multiplayer lock in BuckdroidBoot.

## Open questions to verify during the spike
- `webrtc-native` on Godot 4.6 (GDExtension compatibility) and loading a GDExtension that is not in the APK's original
  extension list (it must be in `res://.godot/extension_list.cfg` of the converted pack and its `.so` in the APK).
- Whether the game's multiplayer scenes run on 4.6 as they are (the 4.6 adaptations relaxed some exports already).
- Terms of use of each public signalling service; keep the list configurable.

## Spike results (2026-11-24)
- `webrtc-native` 1.2.2 built from source with `native/build_webrtc.bat` (Windows and Android arm64; build fixes for this
  machine in `native/patches/godot-cpp-windows-host.patch`: use the vcvars environment for Visual Studio 2026, archive the
  Android static library through a response file; Android builds through space-free links in %TEMP%).
- Loads in Godot 4.6.3 on the PC and on the phone (S24 Ultra) from a pack with `res://.godot/extension_list.cfg`; the
  library is found by file name in the APK's native library folder.
- Phone (host) and PC (joiner) on the same Wi-Fi: data channel open 140 ms after signalling, round trip median 14 ms
  (max 62 ms, includes frame-paced polling), 1 MB at about 12 MB/s.
- The app now has the INTERNET and ACCESS_NETWORK_STATE permissions (engine patch 46-0011); both are normal permissions,
  granted at install without a prompt.
- Not yet checked: loading inside the full converted game, mobile data / NAT traversal (step 4).

## Steps 2 and 3 done (2026-11-24)
- `src/net/session.gd` (autoload BuckdroidNet, before Steam) runs the lobby: WebRTC data channel per member to the host,
  host forwards; local network discovery by UDP broadcast (port 47610), signalling over a short TCP connection to the
  host (port 47611 when free). Control messages, game packets and chat share one reliable ordered channel with a type
  byte. Game packets are checked (size, decompressed size, sender is a member, rate limits) before the game sees them.
- `steam_stub.gd` now answers lobbies and P2P through it; `loggedOn()` is true when the WebRTC extension is loaded, and
  BuckdroidBoot only greys out Multiplayer when it is not. Every converted pack lists the extension in
  `res://.godot/extension_list.cfg` (PC builder and the phone's Converter).
- Disconnects: a member counts as gone when its WebRTC connection fails or closes, or after 60 s of silence (a short
  timeout dropped players while a match loaded).
- Tests: two PC copies (test driver steps `callscript`, `savelobby`, `joinsaved`, `net`) hosted, joined, started a match
  and reached the first round. Phone (host, converted on the phone) and PC (joiner): lobby, match start, item grabbing
  and turns in sync, confirmed by the user.
- Next: room codes over the internet (step 4), nickname and chat settings, reconnects, chat.

## Step 4: room codes over the internet (2026-11-24)
- `src/net/room_signal.gd`: encrypted signalling through four public MQTT brokers over wss (EMQX, HiveMQ, Mosquitto, and since 1.0.3 shiftr.io on port 443
  public brokers), as designed above. Reconnects by itself (the game pauses while the player is in another app, e.g.
  sharing the code), alternates between the normal address and IPv4 (networks that resolve to unreachable IPv6), and
  notices dead connections through missed pings.
- `session.gd` tries the local network and the room at once; local addresses are stripped from everything sent through
  the room; STUN (Google, Cloudflare) for the direct path. Lobby IDs are 16 random digits (the room code). A joiner keeps
  trying for 30 s; if the host answered but no direct path got through, it gets a clear message.
- Tests: two PC copies with local discovery off; then the phone on mobile data (carrier NAT, IPv6 with 464XLAT) hosting
  and the PC on home Wi-Fi joining: direct connection, lobby joined.
- The lobby screen shows the lobby ID as text, in groups of four, in the lobby's own font (BuckdroidBoot; user request).
- `tools/refresh_payload.py` swaps our scripts into an already converted pack (developer testing on the own phone).

## Reconnects (2026-11-24)
- First long phone (mobile data) - PC match: both sides lost the direct connection after about 6.5 minutes at the same
  moment, neither app in the background; most likely the carrier's NAT reassigned the phone's public address/port.
- Now: a member whose connection drops keeps its seat for 20 s (`REJOIN_GRACE`); its game reconnects through the room
  (and the local network) to the same host, and messages for it are held (up to 512) and delivered when it is back. The
  game only hears "left" if it does not come back in time. Leaving on purpose sends "bye" (no grace). While a seat is
  held the host accepts connections even during a match (newcomers are still refused once the match has started).
  Every drop logs its reason (connection failed/closed, data channel closed, silence).
- Test: two PC copies over the internet path, joiner's connection cut mid-match (test driver `netcut`): reconnected in
  2.0 s, 1 held message delivered, the game did not notice.

## Relay through the room servers (1.0.7, 2026-12-17)
- For networks without any direct path. The offer and answer say `"relay": 1`; if the direct connection is not open 8 s
  after the answer (or ICE failed), the joiner closes it and sends its hello over the room; the host switches that peer
  to the relay when the first relay message arrives. A peer that already said hello is never switched.
- `relay_link.gd`: length-prefixed messages in one byte stream, 8 KB numbered chunks in room messages
  (`{"t": "rl", "s", "a", "d"}`), cumulative confirmations, repeats after 1.5 s (growing to 6 s), 16 chunks in flight.
  New chunks go through one broker (the one the other side's messages arrive through first), repeats through all.
- Everything above it is unchanged (hello/welcome, game packets with all their checks, chat, seat holding). Heartbeat
  5 s. No voice. The room stays open on a relayed member. A member giving up on the link says "lost" so the host holds the
  seat at once; a kick says "bye", since there is no channel whose closing the player would notice.
- **Security:** brokers see only encrypted messages. The key comes from the room code, so someone who has the code (a
  player at the table, or one who was kicked) could in theory read or disturb another player's relayed messages. Direct
  connections don't have this limit. Accepted for a game among invited friends.
- **Load on the public brokers:** measured on PC, 25 messages / 2-5 KB for lobby + match start, then a heartbeat every
  5 s and a few hundred bytes per action.
- **Tests** (two PC copies, internet room only): `--bd-net-no-direct` on both (no candidates at all): lobby, match,
  cut and reconnect in 0.8 s, leaving. `--bd-net-lose-first` on both: connects through the repeated offer and answer.
  New with old (1.0.6) both ways: direct works; without a direct path the joiner gets the "update" message. Link test with
  30% loss, 20% repeats and reordering: all messages in order.

## Requests that never got an answer (1.0.8, 2026-12-26)
- The game's flow: action -> cursor off -> request to the host -> the host's `VerifyPacket` -> answer to everyone. A refused
  request is only printed on the host ("verification: failed to verify client request packet"). The turn timers that would end the
  wait are off (`GlobalVariables.timeouts_enabled`).
- `match_guard.gd` (BuckdroidMatchGuard): `session.gd` asks `keep()` for each game packet of a member. Request IDs 10, 12, 17, 19,
  22, 24 that `VerifyPacket` would refuse now are held up to 8 s (`HOLD_MAX`), then go through `deliver_game()`. Second
  part: control given back after 11 s (`STUCK_AFTER`, longer than the hold, so a held request can't be doubled).
- Works with older versions: the host's part helps older joiners; the player's part helps with an older host.
- **Tests** (two PC copies; test driver `mpgrab`, `mpitemgun`, `mphitch`, `mpstall`, `mpplay`): host frozen 1 s while the other
  drinks a beer and then takes the shotgun: 1.0.7 stuck, 1.0.8 held it 0.63 s and went on. A lost shotgun request and a lost item
  grab: control back after 11 s. Two self-playing matches (4.5 min each, direct and relay, 25 shots): no false alarm, and one
  request that came 0.03 s early by itself was saved.
- **Still open:** two of Kein's matches stopped while items were taken, both with the same other player, who never sent a
  request. Cause unknown; that player's log is needed.
