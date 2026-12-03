# Sprint burst — 2026-10-18 — Play-on-display: watchdog self-kill + measurement

## Field symptom (BUILD 339, two runs)

Phone `192.168.0.101`, VITRON kiosk `192.168.0.117` — a plain router LAN, not the
hotspot. Pairing, scan and `/share` all succeed, so reachability was never the
fault.

| time (EAT) | signal |
|-----------|--------|
| 16:34:47 | monitor start; RECEIVER `:8441` refused (no cache session yet — expected) |
| 16:36 | Play pressed → "Loading 0%" |
| 16:36:27–16:37:11 | RECEIVER stops RSTing, switches to timeouts (TV stack busy) |
| **16:37:16–16:37:41** | **SENDER `:8440` unreachable — the phone's OWN server dies for ~25s** |
| 16:37 | phone banner: "The TV did not start playback (stage: buffering)" |
| 16:37 | TV: black screen + title overlay — kiosk player up, waiting on bytes |
| 16:38:05 | `:8440` back; RECEIVER refused again |

Stage reached `buffering` (vs `connected` the run before), so `_playExternal`
runs and the kiosk player opens. It never reaches `playing / pause`.

## Root cause — the phone kills its own server mid-prefill

`MicroServerHealth` probes `127.0.0.1:8440/api/status` every 5s on a 2s timeout
and rebinds after two misses:

```dart
await _server?.close(force: true);   // tears down IN-FLIGHT connections
```

`PlaybackCacheService.start(readyFraction: 0.30, readyMinBytes: 30MB)` saturates
`:8440`; the server can no longer answer its own loopback probe inside 2s; two
misses (~10s) later the watchdog force-closes it — **killing the very prefill it
was serving**. The cache never reaches 30%, the 50s timeout fires, `player.open`
lands on a server mid-rebind. Timing confirms it: play ≈16:36:2x + 50s ≈16:37:1x,
and the SENDER outage is 16:37:16–41.

Self-inflicted and transport-independent — which is why hotspot and WiFi fail
identically.

## Changes

**`lib/micro-server.dart`**
- `ensure()` treats bytes on the wire as liveness: a missed probe holds the
  socket while a kiosk was served within 20s. The watchdog still rebinds once a
  stream genuinely goes stale.
- `_countedServe` registers the client at stream-open (0 bytes) so the
  connect→first-chunk window — when starvation is most likely — also counts.
- Self-probe timeout 2s → 4s.

**`scripts/stream_monitor.py`**
- Each end now reports independently. Previously `if "_error" in s or "_error" in
  r: continue` suppressed the sender's byte counters whenever the receiver was
  down — and `:8441` only exists during a cache session, so on the fast-bail /
  direct-play path the monitor was **structurally incapable** of printing a data
  line. Two full field runs produced zero measurements because of this.
- Renders decode telemetry when present.

**Decode telemetry (`display_kiosk.dart` + `playback_cache_service.dart`)**
- Kiosk samples `hwdec-current`, `estimated-vf-fps`, `frame-drop-count`,
  `decoder-frame-drop-count` every 2s and publishes them on the cache proxy's
  `/status`; monitor prints `hw:… 17.4fps drop 912/88`.

## Why the telemetry, and the HTTP-vs-torrent call

Earlier builds *completed* playback but audio ran ahead of the frames. That is
what this config is built to do:

```dart
hwdec = mediacodec-copy   // HW decode, then copy EVERY frame back for the texture
video-sync = audio        // audio is the master clock
framedrop = vo            // late video frames are dropped
```

So the desync is **decode-bound, not transport-bound** — the same bytes reach the
same decoder whether delivered by HTTP range or torrent piece.

Decision: **persist with HTTP ranges.** The torrent engine is already on the TV
(`main.dart` starts the micro-server unconditionally; the role check is only
logged), so that part is free — but the piece-counting the design leaned on is
not available: the binding has no `have_pieces`, no piece priority, no
`set_piece_deadline`, and the existing sequential endpoint is a file-priority
stub noting *"Full support requires libtorrent_flutter API extension."* That
means a native C++/JNI fork to maintain, bought for a better-informed prefill —
and zero effect on the A/V ceiling.

## Next

1. Field run with the fixed monitor: `rx` climbing past ~16MB with the prefill
   completing = watchdog fix good.
2. Read the decode line. Rising drops + fps under source rate → decode-bound;
   next move is off copy-back (SurfaceView / Media3 platform view) or a
   lower-bitrate rendition. Flat drops + stalling rx → delivery, keep digging.

## Field retest (20:00) — watchdog fix holds, timing mismatch remains

The TV **played**: real Big Buck Bunny frames ("a blender institute
production") instead of the previous black screen with a bare title. The stream
is no longer being killed mid-flight, so the watchdog fix did its job.

The monitor produced nothing that run because the kiosk address was a
three-octet typo (`--kiosk 10.236.251`, TV is `10.236.89.251`) — every receiver
line was `[Errno 7] No address associated with hostname`, a DNS failure rather
than a connection failure, so it never contacted the TV at all.

What remained was timing, not transport. The ring showed 2% after ~60s: the
prefill could not reach its 30% / 30 MB gate inside the 45s deadline, burned the
whole budget, and only then fell back to direct play — by which point the
phone's status poll had given up and shown "the TV did not start playback
(stage: buffering)", even though direct play then worked.

**Throughput bail** added to `PlaybackCacheService.start`. The existing bail
only caught a box too small to *hold* the gate; it said nothing about a link too
slow to *fill* it. After 8s, once a batch has landed and the rate can be
measured honestly, the projected total over the remaining deadline is compared
against the gate, and the fallback throws immediately if it falls short.

Checked against the field numbers: 0.42 MB/s (the observed rate) bails at 8s
instead of 45s; 6 MB/s continues; break-even sits near 0.67 MB/s, which is the
honest arithmetic for 30 MB in 45s. A zero-progress link is unchanged — it still
falls to the existing `consecutiveFails` throw.
