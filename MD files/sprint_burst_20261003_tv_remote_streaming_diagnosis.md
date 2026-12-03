# Sprint Burst — 2026-10-03 — TV Remote & Display Streaming Diagnosis (to do, not started)

Three symptoms reported from real-device testing: the surface pad not
working, a mismatch in the scan→pair→install→launch→stream flow (specifically
around install-via-share-route), and the display stream running slower than
expected. This is a diagnosis + scope entry — nothing below has been
implemented yet.

## Findings, with evidence

### 1. Surface pad not working
`lib/widgets/tv_trackpad.dart:82` — `final active = tv.isConnected;` every
gesture handler (`onPanUpdate`, `onTap`, `onDoubleTap`, `onLongPress`) is
wired to `null` unless `active` is true. The pad is correctly implemented;
it's gated on the full Remote v2 (port 6466) handshake succeeding, which in
turn needs a TV-side Remote v2 **server**. Per
`MD files/mechanism_androidtvremote2_symmetric_20260914.md`, that server
(`TvRemoteServerHost`) is marked `⬜ planned`, not built — the protocol was
only validated against a Python CLI simulator
(`cli_tv_simulator.py`), not from the APK's own server role. Streaming
(8440, HTTP) is a fully separate channel that can work while this one never
connects — explains "the tech works" (partially) while the pad doesn't.

### 2. Install/pair mismatch via the share route
`lib/micro-server.dart` `/share` → `_serveShareHandshakePage` serves a real
"Download Wowzee APK" webpage to the TV's browser, linking to
`./download-apk`. This is a genuine sideload: requires "install unknown
apps" enabled for that TV's browser, then a human navigating Android's
system install-confirmation dialog via D-pad (not part of our UI, can't be
reliably driven by our remote). Separately, the signal that would move the
flow from Install → Launch (`_appSeenOnTv`, set in
`lib/services/tv_stage.dart` on a matching `current_app` event) is flagged
in the same doc as `0911 §7 ... (MVP stub)`. Net effect: even a successful
manual install can leave the flow stuck with no automatic "it worked" signal.
Doc already names this exact blocker: *"0914 carry: physical two-device
streaming verification ... 🟡 blocked on TV app install."*

### 3. Display streaming slower — libtorrent hypothesis ruled out
Initially suspected the plugin's piece-priority/sequential-download handling
(`libtorrent_flutter` 1.8.5, confirmed via pubspec.lock; researched the
plugin's `startStream()` / `set_piece_deadline` mechanism, which replaced the
old `sequential_download` toggle in 1.7.4). **Ruled out by evidence**:
`lib/page3.dart:3822` gates casting to the display on
`download.state == DownloadState.completed` — by the time a cast is allowed,
the file is already 100% on disk; `startStream()` and all piece-priority
logic never run for this path at all. Read the actual serving code in full
(`_torrentServeFile`, `lib/micro-server.dart:4485-4583`): a clean, standard
Range implementation — proper `Content-Range`/partial-content handling,
bounded chunked reads via `file.openRead().pipe(response)`, no throttling,
no bug found. **No code-level cause identified.** Remaining candidates are
environmental: phone↔TV WiFi throughput/latency, signal/band, or how
`media_kit` on the TV requests ranges (small chunky requests vs long
sequential reads) — none diagnosable by reading more source. The 2026-09-14
doc itself notes physical two-device streaming has never actually been
verified on real hardware (blocked on install) — this may be the first real
data point, not a regression.

## Decision (agreed this session)

- **Skip Install/Launch as app-tracked flow stages.** Stop investing in
  `_appSeenOnTv` stub improvements or auto-detection of "app now on TV."
  The human already knows when they've tapped install on the TV's side;
  no need to re-detect it.
- **Keep the `/share` browser-sideload route as-is** for getting the APK
  onto the TV — don't replace it.
- **Put the real engineering effort into `TvRemoteServerHost`** (the
  planned Kotlin server port, §6 of the Sep-14 doc) so `tv.isConnected`
  actually goes true on real hardware — this is what unblocks the pad, and
  is the actual value-add of "remote experience," not install automation.
- **Streaming: no code action yet.** Needs a live field data point first —
  file size, time-to-first-frame, and whether stutter is startup-only or
  sustained throughout playback — before further diagnosis is possible.

## Next steps (not started)

1. Scope and build `TvRemoteServerHost` (ports 6467 pairing server + 6466
   remote server) so a real TV pairing against the loca_v6 APK itself
   succeeds, not just against the Python simulator.
2. Once (1) lands, re-test the surface pad — expect `tv.isConnected` to go
   true and gesture handlers to activate with no pad-specific changes needed.
3. Explicitly deprioritize/remove further stub work on `_appSeenOnTv` /
   Install→Launch auto-detection.
4. Gather a real-hardware streaming data point (file size, startup latency,
   stutter pattern) before deciding whether streaming slowness needs a code
   change or is a network/environment characteristic.
