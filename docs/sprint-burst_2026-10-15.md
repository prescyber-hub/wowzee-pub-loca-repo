# Sprint burst — 2026-10-15

## Scan/landing face: 1:1 reference eyes, mouth retired, thin terminal font

Requested: translate the landing animation's eyes to match the reference
bot (bstamps_shell's `bot_media` static frames) 1:1, matching eye scale to
screen size; drop the mouth; keep the download progress bar/line in the
scan+mobile path; switch the instructional font to something thin, like a
termux terminal.

### Root cause
`_poseFor()` let eye width *and* x-center drift per mood (0.18–0.36 wide,
0.28–0.34 x-center) instead of the reference's constant-width eyes pinned
at 25%/75% of the frame — eye scale didn't match. The caption font
(`jetBrainsMono`, w600/w500, 16/14px) read as bold/illustrative rather than
terminal-like, and was wide enough that the shared `http://<ip>:8440/share`
line wrapped mid-path. The mouth mark had the download progress bar baked
into its own paint path, which meant removing the mouth would've taken the
progress bar with it.

### Fix — DONE
- `page3.dart` — `_poseFor()`: eye width now fixed (`_eyeW = 0.22`), x-centers
  pinned at `_eyeCxL`/`_eyeCxR` (0.25/0.75) for every mood, matching the
  measured reference proportions (22px-wide eyes on a 240px frame, centered
  at 25%/75%). Mood personality now comes from height/rotation only.
- `_FacePainter`: no longer paints a mouth mark at all. The download
  progress bar is now its own independent draw (`_meterBar()`), gated on
  `showMeter` (true only for `_FaceMood.send`) — survives the mouth being
  gone.
- Both `_IdleGlass` and `_ScanFace` captions: `jetBrainsMono` dropped to
  `FontWeight.w300` and shrunk (16→13/11 landing, 16→12 scan/mobile) with
  slight negative letter-spacing.

### Test
- [ ] On-device: landing and scan/mobile cards both show eyes-only, no
      mouth, at every mood transition.
- [ ] Download progress bar still shows during an active scan/mobile
      transfer.
- [ ] The shared `http://<ip>:8440/share` line fits on one line on a
      typical phone width.

## Known issue: Play Protect flags install again (build 310) — INVESTIGATE

Earlier builds installed clean; 310 is flagged by Play Protect during install
again. Most likely cause is the remote-control code added in builds 306-307,
which matches classic malware/stalkerware heuristics:
- `LocalAdbInjector` — a network ADB client (RSA auth handshake to :5555 to
  inject `input keyevent`). Code that speaks ADB to inject input is the single
  strongest "remote access tool" signal, and it does NOT even work on the
  Vitron box (no 5555). Prime suspect + lowest value → first candidate to cut.
- `WowzeeAccessibilityService` — accessibility services are a common Play
  Protect trigger, especially combined with other signals.
- REQUEST_INSTALL_PACKAGES + native PackageInstaller (sideloads other apps).
Decision pending (see remote-solution discussion): likely drop LocalAdbInjector
entirely and make the transport the remote; keep accessibility only if
navigating the TV's own launcher from the phone is a real product need.

## Make the kiosk build UNMISSABLE (diagnostic)

The 10px/50%-opacity build tag was unreadable on a TV, so we kept being
unable to confirm whether the TV was actually on the build just shared to it
(phone was 310, TV showed "no label"). Now the kiosk idle screen shows a big
bold "BUILD <n>" badge (orange chip, 22px), and the during-video readout
(`req <title> · torrent <id>` + `kiosk vX.Y.Z+n`) is 13-16px, legible.

Decisive check on the TV, before casting:
- Badge reads the build you installed → TV is current; the slow/wrong-file/
  stop-doesn't-work/remote-drops bugs are real and get fixed next.
- No badge (just "Wowzee"), or a lower number → the TV kiosk did NOT update
  to the shared build; that deployment gap is the actual problem.

Note: /share serves the running app's own APK (TrueSelfDiscovery), named
`wowzee-build<n>.apk` with Cache-Control: no-store, so the delivery is
correct — if the TV stays old, the install on the TV didn't take (old cached
APK tapped, or install silently refused).

## Pending verification — clean retest on latest build (REVISIT)

Status: awaiting an on-device retest with BOTH ends on the current build —
clean phone install + the old TV kiosk removed and re-shared from the new
APK, so the TV is guaranteed current (stale TV kiosk read as "no change /
same as 4 builds back" for several builds).

Read back from the TV kiosk screen (bottom-right, faint):
- `kiosk vX.Y.Z+NNN` — confirms the TV's build.
- `req <title> · torrent <id>` while casting — the exact file opened.

Decision tree once those are known:
1. Kiosk build < phone build → TV was stale; reinstall, retest (hwdec /
   switching / codec fixes had never run on the TV).
2. Build matches, two titles share one `torrent <id>` → catalog issue: those
   titles use the same magnet (same file). Fix = distinct real magnets per
   title in the dashboard, not app code.
3. Build matches, torrent ids differ, still slow/wrong → kiosk playback path;
   needs a logcat to see whether MediaCodec (hwdec) is actually engaging.

Carrying into this retest (all shipped, unverified on a current TV):
hardware decode (hwdec=mediacodec-copy), software fallback, stale-frame clear,
surface-pad connection fix, cast timeouts, background transport routing,
accessibility system-nav + enable button, 4x hold-seek, untangle, resume-verify.

## Kiosk enable button + on-screen diagnostics (build 309)

### One-tap Enable Wowzee Remote — DONE (947b683)
- Focusable button on the kiosk idle screen (TV remote clicks it with OK),
  deep-links to the TV's Accessibility settings. Shows when the service is off
  and a phone remote is in use / a nav key failed; clears automatically once
  enabled (re-checked on the kiosk's 10s timer).

### On-screen diagnostics — DONE (523f7e0)
- Kiosk shows its own build (`kiosk vX.Y.Z+NNN`, bottom-right) so the TV's
  build is verifiable at a glance — the TV kiosk only updates when its APK is
  reinstalled, so a stale TV reads as "no change / same as N builds back".
- While casting, shows `req <title> · torrent <id>`: two titles with the same
  torrent id = shared magnet in the catalog (same file), not a switching bug.

## Next sprint — planned (not started)

Carefully revisit and update, for the product push:
1. Instruction copy pass — every on-screen line (landing 3-phase payment,
   scan/pair steps, surface-pad states, kiosk screen, update chip): plain,
   consistent, and honest about what the hardware can do.
2. Remote surface integration spec — transport when playing (phone + display),
   surface pad when idle, accessibility enable flow, background behaviour, and
   a capability matrix (real Android TV vs kiosk-only vs ADB vs accessibility).
3. Wallet transitions vs button-group morphs — map each screen state to its
   morph and verify transitions + geometry/labels are consistent: landing
   capture (number -> paste -> confirm), stream hero -> scan steps ->
   surface/transport, downloaded-row morph (Play / Play on display / Resuming
   / Restart / untangle).
Open scoping Qs: deliverable = written spec or direct code edits? Capability
language = "full remote where supported, playback everywhere" vs pad present
but gated until accessibility/ADB on?

## Background remote + accessibility nav + 4x hold-seek

### Keys reach our player even backgrounded — DONE
- The plugin was routing keys by foreground state: kiosk in front → our Dart
  player; backgrounded → ADB (dead on boxes with no 5555). But our media_kit
  player runs under the foreground service, so commanding it is in-process and
  needs no system rights. The plugin now ALWAYS hands keys to Dart; Dart acts
  on our own player when a title is playing (works backgrounded), and only
  treats a key as system-nav when nothing of ours is playing.

### Accessibility service for system nav — DONE
- New WowzeeAccessibilityService: performs HOME / BACK / RECENTS via
  performGlobalAction — the on-device way to navigate the TV from the phone
  without ADB, which these budget boxes don't expose. User enables it once in
  Settings › Accessibility (never reads the screen). systemKey routes to it
  first, falls back to adbd for D-pad / keys it can't do.
- When nothing can deliver a nav key, the TV shows "enable Wowzee Remote in
  Settings › Accessibility". Pair-step copy points there too.
- Honest limit: global actions cover Home/Back/Recents; full D-pad launcher
  focus movement still needs a vendor remote service or ADB.

### 4x hold-seek — DONE
- Holding the seek buttons covered ground too slowly. Same 300ms request
  cadence (so the display round-trip isn't flooded), 4x the jump
  (40s → 80s → 120s), on the phone buttons and the kiosk remote long-press.

### Test
- [ ] Play on display, send kiosk to background (Home) → pause/seek/stop from
      the phone still drive the title.
- [ ] Enable Wowzee Remote in the TV's Accessibility → phone Home/Back drive
      the TV with the kiosk backgrounded.
- [ ] Hold seek → moves ~4x faster than before.

## Surface pad no longer defeats the working transport

- The per-title transport morph (Pause on display / seek / Stop) already
  controls playback for both phone-local and play-on-display, and is
  independent of the pad lock. The pad/lock layered on top only duplicated
  it and pinned the user to the surface — defeating the controller that works.
- `remotePadLocksStream` no longer keys off a live display session: only an
  actual remote-navigation link (tv.isConnected, the pad's real purpose) pins
  the Streaming page now. Play-on-display leaves the user free to move; the
  transport stays the controller.
- Play-on-display no longer calls forcePadLock() on start.

## Play-on-display round: hardware decode, surface-pad connection, cast robustness

### Hardware decode (the big one) — DONE
- VLC plays the same content smoothly on the Mali-450 TV, so the box CAN
  hardware-decode it; our path wasn't. media_kit was letting mpv software-
  decode, which is slow AND pegs all 4 cores, starving the one Dart isolate
  that runs the kiosk HTTP server + command handling. That single fault gave
  us: slow start, "very very slow" control response, sluggish playback, and
  "Could not open codec".
- Fix: set mpv `hwdec=mediacodec-copy` + `hwdec-codecs=all` explicitly on the
  kiosk and the phone's internal player (the documented media_kit Android HW
  path, what VLC uses). Software-only retry (`hwdec=no`) stays as the
  fallback for codecs no HW supports.

### Surface pad showed "Not paired" after a good pair — DONE
- TvRemoteConnection marked itself connected the instant the TLS socket was
  up, before the control handshake (configure → set_active → start). So the
  UI entered the trackpad, then dropped to "Not paired" when the handshake
  finished/failed. Now isConnected = TLS up AND handshake complete; onConnected
  fires from markReady() after set_active/start, and resets on disconnect.

### "Plays the default title" / stale frame — DONE
- A cast whose codec failed to open left the PREVIOUS stream on screen, so it
  looked like every selection played Big Buck Bunny. A failed open (after the
  software retry) now disposes the player and shows the idle ring +
  "This video needs a format the TV can play". Serve-by-transaction and
  serve-by-torrent were already correct.

### Cast robustness — DONE
- A busy kiosk answers its HTTP slowly; the 5s session-create timed out with
  "Future not completed" and the first title stayed up. Session-create 5s→10s
  with one retry; play 8s→12s.

### Test
- [ ] Play on display: starts quickly, plays smoothly (HW), pause/seek respond
      within a beat.
- [ ] Select a different title → it actually switches (no stale Bunny).
- [ ] A codec the HW can't open → software retry plays it (slower), or a clear
      "needs a playable format" message, never the previous title.
- [ ] After pairing, the surface pad stays lit/connected and drives the TV.

## Build 304 field round: untangle display, resume-verify, codec fallback, honest ADB copy

### Untangle a dead display — DONE
- When a title's button is "Play on display" but the Wowzee kiosk TV won't
  come up, the user no longer has to drop Wi-Fi. The stream card chip becomes
  "Play on phone" (unlink); failed casts show a "Play here" snackbar action.
  While untangled, the passive re-adoption paths (mDNS advert, 15s kiosk
  probe, display-target listener) don't silently re-bind the dead kiosk;
  Scan or a fresh /share handshake re-enables it.

### Auto-resume no longer reads as "from scratch" — DONE
- Root cause: a forced restart (Stop from the notification) resets the
  libtorrent session. The resume re-adds the magnet, which must re-fetch
  metadata then re-hash the partial file; during that window the engine
  reports progress climbing from 0, which the client was writing over the
  saved %, so it looked restarted — and a slow recheck could trip the 90s
  stuck-detector into a real "Restart".
- Fix: detect the verify window (no metadata / state "checking") from the
  status payload, never regress the shown progress, hold off the stuck
  detector, and label it "Resuming…" on both the wallet row and the picker.

### VLC-like codec fallback — DONE
- "Could not open codec" from libmpv is almost always a hardware decoder
  that can't open the stream, not a missing codec. Phone player retries
  software-only on failure; the kiosk retries software-only when its error
  stream reports a codec/decoder failure (Mali-450 boards hit this).
  Normal-speed invariant kept (direct player.open(Media(streamUrl))).

### Honest ADB / developer-mode copy — DONE
- Budget boxes (Vitron "SMART_TV": Settings › Common / Accounts / System
  Info, no AOSP Developer options) have no "Build ×7" path. Dropped the
  prescriptive menu steps; probing now shows only true-for-any-box hints,
  and the pair line reads "Play on display works · full remote needs TV
  debugging" instead of telling the user to open a menu that isn't there.

### Boot resilience — DONE
- A render exception on the TV now paints a readable orange-on-dark message
  instead of a black screen (ErrorWidget.builder). MediaKit.ensureInitialized
  is non-fatal so a native init hiccup can't abort the whole bootstrap.

### Test
- [ ] Kiosk won't boot → "Play on phone" chip / "Play here" recovers without
      touching Wi-Fi.
- [ ] Download, Stop from the notification, reopen → row shows "Resuming…"
      and continues from the real %, never 0, never a false Restart.
- [ ] The title that threw "Could not open codec" now plays (software).
- [ ] Pair step copy no longer names a developer menu the TV lacks.

## Build 303 round: VLC-like phone player, update install fixed, restart help, picker cleanup

### Phone player: VLC-like — DONE
- A title failed with a PlatformException: video_player (ExoPlayer) only
  plays codecs the phone's MediaCodec has. The phone's local player now
  runs on libmpv (media_kit), the kiosk's engine: hardware decode first,
  software fallback per stream, so MKV/HEVC/AC3/DTS/... play.
- New `lib/services/mpv_video_controller.dart`: same surface the player
  code used (`value`, play/pause/seekTo, listeners).
- Received clips still use video_player.
- Fullscreen player seek buttons also hold-to-seek now.

### In-app update — DONE
- **Stall on "tap the icon to install":** the open_file hand-off failed
  silently when "install unknown apps" was off. Install now goes through a
  native PackageInstaller session (MainActivity, `loca_v6/installer`):
  - Opens the unknown-sources setting when needed, and the install resumes
    by itself on return.
  - The system confirm screen is started from PENDING_USER_ACTION.
  - Results (cancelled / conflict / failed) show on the card.
- **Re-download after clearing from RAM:** a verified APK is now kept in
  app support `updates/` with a `.sha256` marker written only after
  verification. check() restores "tap to install" from it. Everything else
  is deleted, and everything once this build is current.
- The landing card's update UX (build 303) is pinned by the guard.

### Restart help — DONE
- A purchased title stuck on Restart replaces the stream hero with an
  animated card naming the title. Three beats cycle: pull down, tap "Wowzee
  is running" → Stop → open Wowzee again. It can be closed per title.

### Episode picker — DONE
- Download / resume / restart removed. The picker shows status only
  (Owned · wallet, %, Paused · wallet, done, Restart in wallet). Downloads
  start from the matching wallet stream row.

### Dev rules as hooks — DONE
- Screen capture PAUSED: `MainActivity.SECURE_SCREEN = false` (DEV-PEG:
  set true before production).
- `check-apk-share.sh` fails if it is turned back on, or if the landing
  update UX is unwired.
- The guard runs in `.githooks/pre-commit` and the new `.githooks/pre-push`
  (`git config core.hooksPath .githooks`), in CI, and in the Claude Stop hook.

### Test
- [ ] The title that threw PlatformException plays on the phone.
- [ ] Update: download → tap → (allow unknown sources → back) → system
      installer appears. Clear the app from RAM after download → reopen →
      still "tap to install", no re-download.
- [ ] Force a failed download → help card names the title; fix works.
- [ ] Episode picker shows no Download button.
- [ ] Screenshots work in the app.

## Vitron round: kiosk cream, remote v2 for real, display chooser, 3-phase reload, hold-to-seek

### Kiosk — DONE
- Cream surface (#F5F0E6) all round the thin orange border; the black screen
  sits sunk inside it (`_RecessPainter`, pinned). Status light moved inside
  the screen, bottom-left.

### Remote v2 — DONE
- **STATUS_BAD_SECRET root cause:** `TvRemoteServerHost` checked the secret
  with `digestFor(pin)` (all 6 chars). The phone hashes only the 4-char tail
  (`code.substring(2)`), so a correct code could never match. Now
  `digestFor(suffix)`.
- **System-wide control:** new `LocalAdbInjector.kt`, a minimal ADB client
  (CNXN/AUTH/OPEN/WRTE/CLSE, RSA key kept in app storage) to the TV's own
  adbd at 127.0.0.1:5555, running `input keyevent`.
  - Kiosk in front: playback keys are handled in Dart; every other key
    (HOME, D-pad with nothing playing, volume, ...) goes to adbd.
  - Kiosk in the background: the plugin sends keys straight to adbd.
  - First connect shows "Allow USB debugging?" on the TV (accept once,
    Always allow). The kiosk shows "allow the debugging prompt", then
    "remote ready", and retries every 10s while developer mode is off.

### Display route — DONE
- Probing rotates the developer-mode steps: Settings › Device Preferences ›
  About › Build ×7 › Developer options › USB + Network debugging.
- Several screens found: "found N screens · tap the TV icon to switch". The
  chip cycles them, and the unit shows "name · i of N".
- Play on display: completed rows were hard-wired to phone Play ("TV path
  stubbed"). A known kiosk now makes them Play on display; a failed pairing
  no longer matters.

### Wallet reload, 3 phases — DONE (APK + chainz2 termux-eval)
1. Register number (typed).
2. No input: "Mpesa 0703103960, copy message and paste here". **Paste &
   load** reads the clipboard and submits.
3. Pending: "payment pending · confirming". Polls `/api/sms/resolve` every
   4s for about 2 min. While pending it calls `/api/sms/prompt`, which
   wakes the Termux loop to rescan 100 SMS. Credited → snackbar + wallet
   refresh. Timeout → **Check**.
- chainz2: two-way by M-Pesa ref. A pasted "sent" SMS is an `SmsClaim`;
  it credits only when a "received" SMS with the same ref arrives (amounts
  within 1 KSH), whichever comes first. Receiver-first SMS are now kept,
  not "ignored" forever. Confirmed claims accumulate to 100 KSH as before.
  New: `GET /api/sms/resolve`, `POST /api/sms/prompt`, `GET /api/sms/prompts`.

### Hold-to-seek — DONE
- In-app remote (display transport + transport row) and the in-app
  picture-in-picture controls: tap = 10s; hold = repeat every 300ms
  (10s → 20s → 30s steps).
- Kiosk chains rapid seeks off the pending target so steps add up.
- Remote long-press LEFT/RIGHT (START_LONG…END_LONG) does the same.
- Android's system PiP window buttons are tap-only (platform limit).

### Test
- [ ] Pair phone ↔ kiosk: code accepted (no STATUS_BAD_SECRET).
- [ ] TV developer mode on: kiosk raises the allow prompt; after it, HOME
      and D-pad from the phone work with the kiosk in the background.
- [ ] Two screens on the LAN: chip switches between them.
- [ ] After a failed pairing, downloaded rows still show Play on display.
- [ ] Reload: paste → pending → credited once Termux sees the received SMS.
      Receiver SMS first, then paste → credits at once.
- [ ] Hold forward/back on phone and in PiP: seeks keep going until release.

## Updates from Supabase, kiosk frame A (black), remote keys, ADB hint

### Updates — DONE
- New `lib/services/app_update_service.dart`: phones only (TV kiosks update
  via a phone's /share). Reads `catalog/apps/latest.json` from the public
  Supabase bucket anonymously -- no device id sent, nothing registered.
  Downloads each <=45 MiB part on one connection, checks each part's and the
  whole file's sha256, then opens the installer. Leftover
  `wowzee-update-*.apk` files are deleted on every check.
- Landing hero card: the chip shows update state (available → download,
  % while downloading, ready → install, failed → retry) and is tappable.
- `page1.dart`: the chainz2 `update_link` dialog is switched off.
- `REQUEST_INSTALL_PACKAGES` restored (the "invalid package" cause was the
  browser's corrupted download, not this permission).
- CI: `upload_apk_e2.py` publishes parts + `latest.json` (manifest last,
  no-cache). The chainz2 upload/activate step is removed. Needs the
  `E2_*` secrets.
- `micro-server.dart`: dead `_serveSharePage` deleted. It held a chainz2
  admin login and the chainz2 APK fallback.

### Wallet landing — DONE
- 'to 0703103960' → 'Mpesa 0703103960'.

### Kiosk — DONE
- Frame A, black throughout: no beige bezel. 2px #EC5D10 boundary, radius
  16, faint outer ring.
- PINNED: the screen reads as sunk into the panel behind the orange border
  (`_RecessPainter`: inset shadow from the top edge + faint border spill,
  painted over the content so it holds over video too).
- Recessed status light bottom-left (dark well, lit in the stage colour
  once a sender connects) replaces the bottom-right dot.
- Single PIN card: dark, orange border, orange code.
- Remote v2 keys from a paired phone now drive playback:
  - centre / play-pause → toggle
  - left / right → -/+10s
  - up → fullscreen
  - down → leave fullscreen
  - back → leave fullscreen, else stop
  Keys only arrive while the kiosk is in front. Background control would
  need system rights (Google's Remote Service, ADB or accessibility).
- Streaming speed untouched: still `player.open(Media(streamUrl))` direct,
  no PlaybackCacheService. The guard now enforces this.

### Display route: developer mode hint — DONE
- Pair step probes the TV's :5555 every 3s (TCP connect only, no ADB
  handshake, so no prompt on the TV). The instruction line reads
  "developer mode on · tap Pair to finish setup" or "developer mode off ·
  display plays, remote limited · tap Pair". Only network ADB on 5555 is
  detected (Android 11+ wireless debugging uses random ports).

### CI
- DEV-PEG: Supabase S3 values wired straight into the publish step as
  fallbacks after `secrets.E2_* ||` (dev, private repo). Each run using them
  shows a DEV-PEG warning. **Before production release:** set the `E2_*`
  repo secrets, delete the literals and the `DEV_PEG` line, rotate the keys.
- install-smoke: emulator boot timeout 1200s, `-no-snapshot`, default
  image. The build-300 failure there is unconfirmed without the step log.

### Test
- [ ] Phone on an older build: landing chip shows the download icon → %
      → install; the installer accepts the APK.
- [ ] Corrupt one part in the bucket → "update damaged in transit".
- [ ] TV kiosk: black frame, orange boundary, status light bottom-left,
      one PIN card.
- [ ] Trackpad tap/drag/double-tap drives play/seek/stop on the kiosk.
- [ ] Pair step: toggle the TV's network debugging and watch the line
      change within ~3s.
- [ ] Kiosk streams at normal speed (no regression).

## TV flows on the hero card; black scan sheet removed

Confirmed first: with Brave's parallel downloading disabled, the build-299
download matched CI's hash and installed — the browser was the corruption.

Reported on the next round of TV testing:
1. **Mobile → TV share**: the TV opens the download, but before its remote
   accepts the browser's "download?" prompt the phone shows failed while
   keeping Permit; a second Permit then completes.
2. **Display scan**: probe finds the TV, but the card jumps to an unpaired
   trackpad (Pair in the middle, bar says Launch); either opens the black
   scan sheet, which lists the TV and asks for the code shown on it — and
   after entering it the phone stays put while the TV drops back to its
   start screen. A loop.
3. Downloaded rows no longer switch to **Play on display**.
4. The TV shows the pairing code twice.

### Root causes
1. The TV browser's first connection drops while its prompt waits for the
   remote; the server called any drop with nothing else sending an error.
2. `_ScanStep.pair` "Surface" only flipped to the pad without pairing; real
   pairing lived in the modal sheet, which on success popped itself without
   moving this page on.
3. When a share session ended, `_pollShareSessionStatus` cleared the display
   target unless mDNS had also heard the kiosk — which many routers drop.
4. `display_kiosk.dart` rendered two identical PIN overlays.

### Fix — DONE
- **Share**: a dropped/unaccepted transfer returns the session to
  `permitted` (+ `note`), not `error`; the TV's button stays live and the
  phone shows "waiting for / paused · accept the download on the other
  device". No second Permit. `error` is kept for real failures.
- **Display route on the card** (`page3.dart`): Scan → Display probes
  (NSD + TvProbeService + direct kiosk HTTP check) → picks the TV (kiosk
  that's also a remote endpoint first) → **Pair** actually pairs →
  "type the code the TV shows" with the code entered on the card's centre
  line (same capture as the landing card) → **Send code** → paired →
  remote connects → trackpad ("drag to move · tap to select"). Every
  event and timeout (15s) moves the card and says why; a TV paired earlier
  this session reconnects without a new code. Nothing found → **Rescan**.
  Trackpad "Pair now" and Launch-without-remote return to the Pair card.
- **Black sheet removed**: `lib/widgets/tv_connect_flow.dart` deleted;
  `TvStage.act()`'s remaining sheet branches now point to Scan → Display.
  `test/widget_test.dart` reduced to the TvStage stage-walk test (the sheet
  tests can't exist without the sheet).
- **Play on display without scanning**: the last display host is persisted
  and, with any share client, asked directly (`:8440/api/status`, DISPLAY
  BOT) at startup, every 15s while unpaired, during the display probe, and
  before a share ending may clear the target. A hit registers like an mDNS
  advert, so downloaded rows morph to Play on display.
- **Kiosk**: duplicate PIN overlay removed.

### Open
- Manual "connect by IP" (the sheet's By IP) is not on the card yet.

### Test
- [ ] Mobile → TV: Permit, TV shows its download prompt, accept with the
      remote — phone goes waiting → MB → done, no "failed", one Permit.
- [ ] Display: Scan → Display → Pair → TV shows one code → type it on the
      card → Send code → trackpad live, remote navigates the TV.
- [ ] Wrong code / TV off: the card says so; Pair again works.
- [ ] Cold start with the TV kiosk running: downloaded rows show Play on
      display before any scan.

## "Package appears to be invalid" — build 299, from the GitHub release

Reported with a screenshot: `wowza-build299-main.apk` (CI, commit `fff0ca4`,
release `build-299` — so it compiled and passed apksigner) refused on the
phone: "App not installed as package appears to be invalid."

### What the screenshot rules out
- **Truncation / corruption in transit**: the dialog shows Wowzee's own name
  and icon, so the installer opened the zip and parsed manifest + resources.
  A cut-off APK has no central directory and fails before that.
- **Signature clash with an installed copy**: that reads "conflicts with an
  existing package" (STATUS_FAILURE_CONFLICT), not "invalid".
- **Downgrade**: no installed build can be newer than the latest CI build.
  (Downgrade IS a real cause on the `/share` route — see below — just not
  this one.)

What remains fails after the parse, under the installer's INVALID status:
a full-manifest rule (INSTALL_PARSE_FAILED_*), native-library packaging /
alignment (INSTALL_FAILED_INVALID_APK), dexopt, or the install-time digest
check. apksigner only covers the last.

### Why this keeps coming back
| Sprint | Cause found | Fix |
|---|---|---|
| 10-12 (b261) | random debug key per CI run | committed `ci-upload.jks` |
| 10-14 (b271–273) | sensitive permissions | dropped SMS/install/phone/Wi-Fi perms |
| 10-14 (b278) | x86_64 APK overwrote `latest.apk` | universal-only publish |
| 10-14 | chainz2 update row never activated | CI auto-activates |
| 10-14 (b284) | unpinned toolchain, weak apksigner check | pinned 3.47.7, strict apksigner |
| 10-15 | `/share` sends the sender's older build to a newer receiver | downgrade guard (below) |

Every row was an informed guess: no sprint ever had the installer's actual
`INSTALL_*` code (10-14 closed asking for a logcat that never came). Each
guess fixed a real problem — and the message came back from a different one.

### Fix — DONE (not yet confirmed as THE cause of b299)
- **Get the code automatically.** New `install-smoke` CI job: installs every
  build on a clean Android 14 emulator (`scripts/ci/emulator-install-smoke.sh`)
  and puts the exact `INSTALL_*` reason on the run as an annotation, with the
  PackageManager log. Runs after `build`, so it marks the run red without
  holding back the release.
- **Close two blind spots in "Verify APK integrity"**: `zipalign -c -p 4`
  (native-lib page alignment; apksigner never checks it) and
  `aapt2 dump badging` (full manifest parse; asserts versionCode = run number).
- **Downgrade guard on `/share`** (`micro-server.dart`): `/api/status` now
  reports `version_code`; Prepare probes the receiver's `:8440/api/status`
  and refuses with a plain reason when the receiver's build is newer. The
  share page shows the sender's build; `/share` now re-records `client_ip`
  for each new receiver (it stuck to the first). The phone's Prepare shows
  "receiver has a newer build" plus the reason.
- **The hook**: `scripts/ci/check-apk-share.sh` pins every source-checkable
  fix above (Content-Length, addStream, Range, no shared bind, downgrade
  guard, version_code, honest done, monotonic versionCode, stable key,
  apksigner + zipalign, universal-only latest). Runs:
  - in CI, as the first build step;
  - at commit time via `.githooks/pre-commit` (enable once:
    `git config core.hooksPath .githooks`);
  - at the end of every Claude Code session in this repo (`.claude/settings.json`
    Stop hook — blocks finishing until a violation is fixed).
  Negative-tested by reintroducing the old bugs in a scratch copy; caught
  a pipefail hole in the guard itself (a `grep -q` match read as failure)
  before it shipped.

### Confirmed on the phone (`pm install` via Termux ADB)
```
Failure [INSTALL_PARSE_FAILED_NO_CERTIFICATES: Failed to collect certificates
from /data/app/vmdl…tmp/base.apk using APK Signature Scheme v2: SHA-256 digest
of contents did not verify]
```
`dumpsys package com.example.loca_v6` empty: clean device, nothing installed.

So the file on the phone is not the file CI signed: the signing block and
central directory are intact (hence the name + icon in the dialog), bytes
in the body differ. CI ran `apksigner verify` on the exact file it then
published, and that check fails on precisely this. **The corruption is
after CI, on the way to the phone** — not in the code, the manifest, the
key, the permissions or the toolchain. That is why five build-side fixes
never held.

Checked the delivery paths' code: e2 upload (`upload_apk_e2.py`) reads `rb`
in one PUT; chainz2 `complete-upload` sorts chunks and writes `wb`;
`/uploads/<file>` serves via `send_file`. Nothing byte-unsafe found.

### Fix — DONE (delivery side)
- CI computes the sha256 of the verified APK, writes `<apk>.sha256`, and
  publishes both, with size and hash in the release notes.
- Guard check #10: the workflow must keep publishing that hash.

### Confirmed: the phone's browser download damaged it
| Copy | SHA-256 | Size |
|---|---|---|
| GitHub release asset (= the file CI apksigner-verified) | `a1d4434f2facd041…` | 206 MiB |
| Phone `/sdcard/Download/wowza-build299-main.apk` | `ee5f4acd23775f76…` | 216,407,516 B (= 206.4 MiB) |

Same length, different bytes: the build and GitHub's copy are good; the
browser's download (Brave, Chromium-based) produced a same-size wrong file —
the signature of a download fetched in parallel byte-range slices, or
resumed, and stitched back wrongly. Chromium does that whenever the server
advertises Range (GitHub does).

### `/share` consequence — DONE
The Range/ETag resume added earlier today would have enabled that same
multi-slice behaviour against our own server. Reversed: `/download-apk`
now serves the APK whole on ONE connection — `Accept-Ranges: none`, any
`Range` ignored (200, never 206), exact `Content-Length`, `addStream`
backpressure, `Cache-Control: no-store`. A broken transfer restarts whole
(~1 min on LAN) instead of being stitched. Also:
- Prepare fingerprints the APK (streamed SHA-256, cached per path/size/
  mtime); the share page shows size + hash, the response carries
  `X-Apk-Sha256`; file name is `wowzee-build<N>.apk`.
- "complete" waits until every connection has closed with the file's end
  delivered (browsers still open more than one GET: their own, then the
  download manager's).
- Phone Prepare timeout 8s → 30s (hashing ~200MB + receiver probe).
- Guard check #3 flipped: must send `Accept-Ranges: none`, must never 206.

### Getting build 299 onto the phone now
Re-fetch without the browser and check before installing — in Termux:
`gh release download build-299 -R garfieldotieno/loca_v6 -p '*.apk'`,
`sha256sum` must start `a1d4434f2facd041`, then
`adb push wowza-build299-main.apk /data/local/tmp/w.apk && adb shell pm install -r /data/local/tmp/w.apk`.
(Or in Brave: `brave://flags` → Parallel downloading → Disabled, re-download, check the hash.)

### Test
- [ ] Next CI run: Guard step green; Verify shows zipalign + badging lines.
- [ ] `install-smoke` job: either green (then the failure is Samsung-specific
      — Auto Blocker / OEM installer) or red with the exact `INSTALL_*` code.
- [ ] `/share` from an older phone to a newer one: Prepare refused with the
      build numbers, nothing downloaded.

## Hero card replaces the animated face (landing + streaming)

Requested: drop the eyes animation; adopt the reference "hero card" layout
in our colours; instruction text persists, centred and animated; input on
the same centre line; key data in the reference's stat row. Mocked up on
the "Wowzee hero cards" design canvas first, then approved with: landing
headline = transaction count, orange card, wording as drawn, and the
button bar's dimensions/stacking/morph kept exactly — colours only.

### Fix — DONE
- `page3.dart` new `_HeroCard` / `_HeroStat` / `_HeroRulePainter`, flat
  orange `#EC5D10`, ink `#140A04`, 192px (unchanged slot height):
  - top: figure (Poppins 36/700) + unit, white icon chip;
  - middle (44px): instruction in JetBrains Mono 300, centred, fade + 6px
    rise on change/replay, small shake on error; while capturing, the
    prompt sits above a centred mirror of the input with a caret (the real
    `TextField` stays offstage, as before, so multi-line SMS paste is
    unaffected);
  - dashed rule that fills as the meter (active download %, APK share
    bytes, full on done);
  - three centred stats.
- Landing: `N transactions` · Balance / Minimum load / Wallet (the wallet
  value keeps the auth + store dots).
- Streaming idle: running download's % + title (meter = its progress), else
  owned titles · Downloading / Completed / Display (Live/Paired/Set/None).
- Scan flow: figure = step (`1/3 Prepare`, `2/3 Permit`, live MB while
  sending, `Done`; `1/3 Scanning`, `2/3 Pair`), centre = `_scanLine`
  (copy unchanged), bottom row = that route's three steps (tick / … / —).
  Surface stays the trackpad.
- Button bar under the card: same geometry and Mobile|Display morph, now
  ink-black with beige type (`buttonPrimary`'s hard-coded black text
  overridden; disabled = 40% beige).
- Removed `_IdleGlass`, `_ScanFace`, `_FacePainter`, `_Pose`, `_Mark`,
  `_FaceMood` and their now-unused imports (scheduler, terminal_line).

### Test
- [ ] Landing: count + unit, stats, instruction rises in on swipe back.
- [ ] Process → number capture: prompt + centred digits + caret; bad number
      shakes; Save returns to idle. SMS paste still ingests multi-line text.
- [ ] Streaming idle with a download running: % + title, rule fills.
- [ ] Share flow: step figures, ticks, MB counter, rule fills to done.
- [ ] Button bar: same sizes/split as before, black with beige labels,
      disabled "Sending" visibly dimmed.

## Cascading failure: split-brain server, fake APK progress, one download at a time

Reported: multiple downloads still break (second one → Restart, never
recovers); APK share while a torrent runs slugs, stalls, and the phone asks
to close the app; a "successful" APK share fills the bar and says done, yet
the install always fails on the TV. Token badge inscription off-centre.

### Root cause 1 — two servers, two torrent engines (the cascade)
`HttpServer.bind(..., shared: true)` in both isolates that run the bootstrap
(UI isolate + foreground-service TaskHandler). On a cold start the UI
isolate started the foreground service, then spent seconds initialising
libtorrent before binding; the service isolate's probe found nothing on
:8440 and bootstrapped too. Both bound (shared), both started their OWN
libtorrent engine and their own copy of every server variable, and the VM
round-robined connections between them. So: a magnet added on engine A had
its `/status` polls land half the time on engine B (unknown id, or a
different torrent with the same int id) → stalled progress → 90s
stuck-detector → Restart; Restart landing on B added the same magnet a
second time — two sessions writing the same files on one radio;
Prepare/Permit/progress of the APK share split across two `_shareSession`
copies. The earlier `shared: true` was added to stop a two-watchdog rebind
race, which was later fixed separately (onRepeatEvent no longer rebinds).

### Root cause 2 — APK progress counted disk reads, not delivery
`handleDownloadApk` looped `response.add(chunk)` with no backpressure: the
whole 100MB+ APK went into the Dart heap in a second or two, and
`bytes_sent` counted that, so the phone said "download complete" while the
TV had barely started. No Content-Length (chunked), so when the transfer
then died part-way (sender left the "done" screen, memory pressure next to
the torrent engine — the "app isn't responding" prompt) the TV kept a
truncated APK as if whole, and the installer rejected it. No HEAD/Range, so
the system download manager's probe/resume got a fresh lengthless 200.

### Root cause 3 — "failed" torrents kept running
The stuck-detector and `_markFailed` only relabelled the row; the engine
torrent kept taking peers and bandwidth behind the Restart button. Resuming
a long-paused download also compared against the old progress timestamp and
flipped straight back to Restart. Cold start re-added every in-flight
download at once.

### Fix — DONE
- `micro-server.dart` `_claimHttpPort()`: exclusive bind (`shared: false`)
  — the port is now the mutex between isolates — and it runs BEFORE the
  foreground service and the torrent engine start, so the losing isolate
  backs off before it can start a second engine, and the UI isolate wins a
  cold start. UDP discovery failure made non-fatal.
- `handleDownloadApk`: exact Content-Length, HEAD, single-range 206,
  `addStream()` (reads only as fast as the socket drains), `complete` only
  after the last byte is flushed, `error` with the MB reached when a
  transfer dies (ignoring the browser's own deliberate abort while the
  download manager's connection continues).
- One download at a time, both layers: `TorrentDownloadService` refuses a
  second start/resume (and refuses while the APK share is live) with a
  snackbar via new `services/app_notices.dart` (wired into
  `MaterialApp.scaffoldMessengerKey`); handles the server's 409. Server
  pauses any other unfinished torrent on add/reuse/resume/share-prepare/
  APK transfer, and returns 409 for torrent add/resume while the share is
  permitted/sending.
- Failed/stalled downloads are paused in the engine; stuck clock resets on
  start/resume; cold start resumes the first in-flight download and parks
  the rest as paused.
- `page3.dart` share flow: Prepare refused while a torrent runs; done only
  on the server's `complete`; `error` returns to Permit
  ("interrupted · permit again"); leaving the scan resets the share session.
- Router `finally`: a client hanging up mid-stream no longer throws out of
  the async-void handler.
- `_badge()`: figure and "ST" on explicit centred lines, scaled down to the
  circle's inscribed square, even leading.

### Open
- After a TV reboot the foreground service (autoRunOnBoot) owns :8440 and
  its engine; opening Wowzee then leaves the UI isolate backed off, so
  display/play commands land on the service isolate's DisplayCommandBus and
  the kiosk UI never hears them. Pre-existing (unchanged by this fix);
  needs an ownership handover (service yields to the UI isolate).
- If an APK still fails on the TV after a real `complete`, the installer's
  exact message decides it (e.g. a signature conflict with an older install).

### Test
- [ ] Cold start, logcat: exactly ONE "libtorrent_flutter engine
      initialized" line; the service isolate logs it backed off.
- [ ] Download A running, tap Download on B → snackbar, B unchanged.
- [ ] Torrent running → Prepare refused with the item named. Share running
      → Download refused.
- [ ] APK share: phone MB counter tracks the TV's own progress; "done" only
      when the TV finishes; TV installs the file.
- [ ] Kill Wi-Fi mid-share → phone returns to Permit with "interrupted".
- [ ] Badges: "+1000 ST", "−50 ST", "Free" centred, nothing clipped.

## Eyes: circular, period

Follow-up: the earlier "match the eye scale" pass pinned eye *width* to
the reference but didn't guarantee a true circle — flagged back as
"eyes circular, period."

### Root cause
`_FacePainter._mark()` sized an eye's pixel width from `m.w * safe.width`
and its pixel height from `m.h * safe.height` — two different reference
axes, because the scan/landing card is wide and short (`safe.width` is
roughly 2.5–2.9x `safe.height`). Setting a mark's `w` and `h` fractions
equal does not cancel that out — it still renders as a flat oval
stretched by the card's own aspect ratio, not a circle.

### Fix — DONE
- `page3.dart` `_mark()`: for eye marks only, the pixel height is now
  derived from the eye's own resolved pixel width (`hh = ww * (1 -
  blink*0.86)`) instead of independently from `m.h * safe.height`. `m.h`
  is only still read for the mouth mark, which isn't painted anyway.
- This is a single shared-painter fix, so it applies to every eye drawn
  anywhere in the file — both `_ScanFace`'s mood poses and `_IdleGlass`'s
  idle/wake/error poses — without needing separate edits to either
  widget's pose tables.

### Test
- [ ] Eyes read as round, not oval, at rest and through every mood/blink
      on both the landing card and the scan/mobile card.
- [ ] `_IdleGlass`'s wake-up growth animation still reads as eyes opening
      (now growing uniformly instead of squashing vertically).

## Display scan route: Launch-fail branch + self-explanatory surface pad

Discussed first (display-scan Launch button failure handling, and why the
surface pad reads dead after a manual APK install), then built per the
agreed direction — explanatory pad over auto-redirect-into-pairing.

### Root cause
Two separate gaps:
- `_startDisplayScan()` always advanced `_scanStep` to `.pair` after the LAN
  probe, win or lose — finding nothing only changed the caption
  ("nothing on the lan") while still walking the user forward into
  Pair → Surface → Launch with nothing behind it. Tapping Launch there just
  called `TvStage.act()`, which either launches (if paired) or pops the
  connect sheet on top of the dead trackpad — never actually explains or
  recovers.
- `TvTrackpad`'s pad is inert whenever `TvRemoteService.isConnected` is
  false, which requires the separate Android-TV-remote TLS/PIN handshake
  (:6466/:6467) — not the :8440 microserver both devices already run. A
  manual sideload never runs that handshake, so the pad can sit dead even
  with the app installed and streaming fine otherwise, with nothing on
  screen saying why.

### Fix — DONE
- `page3.dart` `_startDisplayScan()`: finding nothing now stays on
  `.display` ("nothing on the lan") instead of advancing to `.pair`.
- `page3.dart` new `_handleLaunchTap()` (replaces the bare `_tvButtonAction()`
  call from the Surface card): connected → launch as before; not connected
  but `TvStage.appKnownOnTv` → straight into the Pair sheet instead of
  sitting on the dead pad; nothing known on the TV at all → drop back to
  `.display` and rescan.
- `tv_trackpad.dart`: the inactive pad now explains itself ("Not paired
  with a TV yet — installing isn't pairing") and offers a "Pair now" button
  (new `onPairNow` callback) instead of a bare "Not connected to a TV" —
  wired from page3 to `showTvConnectFlow()`.

### Test
- [ ] Display scan with nothing on the LAN stays on the scan card, doesn't
      silently advance to Pair/Surface.
- [ ] Reach Surface without pairing — pad shows the explanation + "Pair
      now" button, which opens the connect sheet.
- [ ] Sideload the APK manually (no in-flow install), reach Surface — same
      explanatory state, not a silent dead pad.
- [ ] Tap Launch while paired and connected — unchanged, launches as before.

## Per-episode pricing for TV shows (APK side)

See chainz2's `local_md/sprint-burst_2026-10-15.md` for the dashboard/meta
side of this — same change, split across both repos.

### Fix — DONE
- `page1_l3.dart` — `L3Episode` now carries an optional `price` (parsed
  from each episode's `meta` entry). Added `_epPrice(ep)` helper: uses the
  episode's own price if set, falls back to the show's `L3Item.price`
  otherwise (covers episodes saved before this change, which have no
  stored price).
- `_purchaseSelectedEpisodes()`: total and each episode's purchase
  transaction now use `_epPrice(ep)` instead of one shared `unitPrice` for
  every selected episode.
- Episode select screen: each row shows its own resolved price (was the
  show's flat price); the header subtitle shows a min–max range when
  episodes are priced differently (`$minPrice-$maxPrice ST per episode`),
  a single value when they're not; the total line sums actual selected
  prices instead of `count × unit`.

### Test
- [ ] Select episodes priced differently within the same show — total
      reflects the real sum, not count × one price.
- [ ] Each episode row shows its own price.
- [ ] A show with no per-episode prices stored still works exactly as
      before (every episode falls back to the show's price).

## Movie dedup guard: distinguish completed from in-flight

Requested: the "already own this" block should speak to the exact
(purchased AND downloaded) pair, not just "has any record".

### Fix — DONE
- `page1_l3.dart` — the movie-purchase dedup guard still blocks a repeat
  charge on ANY existing download record (never loosened — that'd reopen
  double-charging a failed/pending purchase found again via browse). What
  changed is the message: `DownloadState.completed` reads as "you already
  own this item"; any other state (not started / downloading / paused /
  failed) now reads as "you already purchased this — resume the download",
  instead of implying a finished download that isn't there.

### Test
- [ ] Purchase a movie, let the download fail, tap it again from browse —
      no second charge, message points at resuming, not "you own this".
- [ ] Purchase and fully download a movie, tap it again — "you already own
      this item" message, as before.

## Second concurrent download never starts (bug report)

Observed: start downloading item A (Big Buck Bunny), while it's still in
progress purchase and tap Download on item B. B flips straight to Restart,
and stays broken even after A finishes and Restart is tapped again.

### Root cause
`micro-server.dart`'s `_torrentAddMagnet()` adds the torrent, resumes it,
then fires an un-awaited step that waits for libtorrent metadata and only
*then* sets file priorities (without this, files sit at priority 0 --
`totalWanted` stays 0 and the engine reports "Seeding" with 0 bytes). That
wait can lose the race when a second torrent is added while another is
already pulling data (shared bandwidth/DHT lookups), leaving B's files at
priority 0 indefinitely -- which reads as 0% progress and eventually trips
the client's 90s stuck-detector (`checkStuck` in
`torrent_download_service.dart`), flipping it to `failed` (Restart).

The part that makes it permanent: `_reuseTorrent()` -- the function a
Restart tap routes through once a torrent is already known to the engine
-- only ever called `engine.resumeTorrent()`. It never re-ran the
metadata-wait-then-set-priorities step. So once a torrent's priorities
failed to get set the first time, no number of Restart taps could ever fix
it; every retry just re-resumed the same still-priority-0 torrent.

### Fix — DONE
- `micro-server.dart` -- extracted the metadata-wait + set-file-priorities
  + resume sequence into `_bringUpTorrent(engine, torrentId)`, with a 45s
  timeout so a dead/peerless magnet doesn't leave a dangling listener
  forever, and a small in-flight guard so repeated Restart taps don't stack
  redundant waits for the same torrent.
- Called from both the fresh-add path (replacing the old inline
  fire-and-forget block) **and** from `_reuseTorrent()` -- so Restart now
  actually retries bringing the torrent up, not just a bare resume.

### Open
Didn't chase the exact reason the metadata/priorities race is more likely
with two torrents active (couldn't pull the pinned `libtorrent_flutter`
1.8.5 package source in this environment to check its default session
config for a concurrency cap) -- this fix makes Restart actually self-heal
regardless of the underlying cause, but if it still reproduces, the next
step is on-device logcat around the "Set file priorities" / timeout log
lines for both torrents.

### Test
- [ ] Start downloading item A; while it's active, purchase and start
      downloading item B -- B should not flip to Restart purely from
      losing the metadata race, and if it ever does, tapping Restart
      should make it actually start this time (not stay stuck forever).
- [ ] Both A and B reach 100% and play correctly.

## Share-from-scan-interface still showing "APK not found on sender device"

Reported via a photo of the TV-side download page: "Error preparing app." /
"APK not found on sender device" -- the same symptom the cross-isolate APK
cache (earlier today's "mobile-share 'prepare failed' regression" entry)
was supposed to have already fixed.

### Root cause
Found by diffing against what "the original, working share interface"
actually was: `main.dart` has carried its own small, vestigial
`TrueSelfDiscovery` class since before today's fix existed -- a dummy
stub that just set `_installedAPKPath = 'assets/apps/app-release.apk'`
(a bundled-asset path, never actually verified to exist, unrelated to the
real on-device APK). Dart resolves an identifier to a library's *own*
top-level declaration before anything of the same name it imports, so
every reference to `TrueSelfDiscovery` written inside `main.dart` silently
bound to this local dummy, never to the real, cross-isolate-cache-aware
class in `micro-server.dart`.

That's exactly what broke the proactive warm-up added for today's earlier
fix: `_startMicroServer()`'s `await TrueSelfDiscovery.initialize();` call
lives in `main.dart`, so it was calling the dummy the whole time -- a
complete no-op against the real cache file. Without that warm-up actually
running, the cache only ever gets populated the first time a `/share-session`
prepare request happens to land on the UI isolate (the only one with the
real `package_info` MethodChannel) -- which `shared: true` makes roughly a
coin flip against the foreground-service isolate. Land on the wrong
isolate first and `_handleShareSession` reports "APK not found on sender
device", exactly as photographed.

### Fix — DONE
- `main.dart` -- deleted the vestigial dummy `TrueSelfDiscovery` class
  entirely. The file's own `TrueSelfDiscovery.initialize()` warm-up call
  now resolves (via the existing `import 'micro-server.dart'`) to the real
  class, so the cache is actually populated at startup as originally
  intended.

### Test
- [ ] Fresh cold start, then scan/share from the mobile side immediately
      (no prior share attempt this session) -- should prepare successfully
      on the first try, not just after a lucky isolate landing.
- [ ] Repeat a few times across app restarts to rule out the ~50% isolate
      coin-flip resurfacing.

## Token badge: another +20%

### Fix — DONE
- `page3.dart` `_badge()`: container 34.32 → 41.184 (another +20% on top of
  the two previous bumps).
- `app_text_styles.dart` `badgeSmall`: fontSize 9.24 → 11.088, to match.

## Build 313 field test — v2-in-kiosk clarified, pairing loop still unresolved

### Observations (2026-10-16, Vitron kiosk + phone, same LAN)
- **The box has no system v2 service.** `probe_box_remote.py --me` flagged
  `192.168.0.116` as "LIKELY a SYSTEM Android TV Remote v2 service" — that
  verdict is a hardcoded hint and is WRONG here. On the deep sweep the same
  host returned `All open ports: []`; on `--me` it showed `6466/6467 OPEN`.
  A real system service is always listening. These ports **flicker with the
  kiosk app's lifecycle**, so 6466/6467 on the box is **our own
  `TvRemoteServerHost`**, not a box service. Box is Cast/DIAL only (8008 DIAL
  / 8009 Cast, 426 Upgrade Required), confirming the 115 finding. The box's
  IP drifts (114 → 115 → 116) via DHCP; characterisation holds regardless.
- **What v2-in-kiosk actually delivers (the original design direction):** a
  private v2 channel between our two app instances. Inbound keys land in
  `TvRemoteServerHost.handleRemote → onKeyReceived → Dart kiosk`; they never
  reach Android input. So it can drive OUR player (playback-per-title — the
  locked foreground tier) and could launch apps via intent
  (`onAppLinkRequested`, not yet wired). It can NOT navigate the TV launcher
  or other apps — permanent ceiling for an unprivileged app.
- **The loop:** TV shows PIN (e.g. `53FB3E`), phone stays "Not paired with a
  TV yet". Pairing is two hops — 6467 pairs (PIN), then the phone must
  reconnect on 6466 to drive. The old PIN overlay set `_serverPin = null` the
  instant anything happened next (paired / failed / timeout), so the screen
  went blank with no indication which — total blindness on where the loop
  dies.

### Change — DONE (diagnostic, no pairing-logic change)
- `tv_remote_service.dart`: added `serverStage` (`idle` → `pin` → `paired` →
  `connected`, or `failed` / `dropped`) + `serverStageDetail`, set from the
  existing `server_*` events. `server_disconnected` only becomes `dropped` if
  a live session had been reached; otherwise the prior stage (e.g. `paired`)
  stays visible as the real stall point.
- `display_kiosk.dart`: PIN overlay replaced with a **stage overlay** that
  outlives the PIN — orange PIN while awaiting entry, loud "Paired ✓ waiting
  for phone to connect (6466)…" if 6467 succeeds, green "Remote connected ✓"
  when 6466 handshake completes, red "Pairing failed" / "Remote dropped" with
  reason. Shows the client fingerprint so cert identity across 6467→6466 is
  visible.

### What the next test tells us (read the TV overlay)
- Stops at **PIN** → phone never submitted / 6467 never completed.
- Sits on **Paired ✓ waiting…** and never goes green → phone's 6466 reconnect
  is rejected (cert not in `trusted`, `handleRemote` line 243) or never
  attempted. This is the most likely culprit; fix is cert-identity, not the
  handshake.
- **Pairing failed** (red) → bad/late secret; read the reason.
- Green **connected** then keys still don't act → routing in `_onRemoteKey`,
  not pairing.

### Remote architecture (still open, for discussion)
- Playback tier (v2-in-kiosk): keep — it's the right mechanism and the
  original design.
- Nav + "select apps" tier on THIS box: no standard path (no system v2, no
  ADB). Options unchanged: DIAL app-launch (clean), v2-CLIENT for real
  Android TVs, or reverse-engineer the box's proprietary remote (fragile).
- Play Protect: still recommend dropping `LocalAdbInjector` (dead on this
  box, the malware-signature flag). Note: this file changed on disk since
  last read — treat current on-disk state as intended.

## Build 314 — playback bug fixes + DIAL launch + drop ADB injector

User directive (2026-10-16): fix the real playback bugs, wire DIAL launch for
when the kiosk is backgrounded, drop the suggested (ADB) block, bake & push.

### Wrong media — display played the GIFTED file even when another title was
### selected (title read correctly). ROOT CAUSE + FIX — DONE
- Root cause: the stream URL keyed only on `torrent_id`
  (`…/api/v1/torrents/<id>/download`), and the serve endpoint resolves it with
  `getDownloadByTorrentId` (`limit:1`). torrent_id is NOT unique -- a gift and a
  bought title can share a magnet/torrent_id -- so the query returned whichever
  row sorted first (the gift), regardless of the selected purchase. The title
  was right (it comes from the txn), the bytes were the gift's.
- Fix: carry the unique `transaction_id` on the URL (`?tx=`) and resolve the
  file by it first in `_torrentServeFile`, falling back to torrent_id for older
  senders. `page3._streamToDisplay` appends `?tx=`; `micro-server._torrentServeFile`
  honours it. The served bytes now match the selected row's own filePath even
  under shared torrent_ids.

### Pause / seek "doesn't work / poorly responsive" + "very slow" — FIX — DONE
- Root cause: every transport call awaited a status poll, and `control()` itself
  awaited a second status GET internally. A held seek fires every 300ms, so each
  tick serialised ~3 network round-trips against the kiosk's (decode-busy)
  isolate -- pause felt dead, seek lurched.
- Fix: `page3._sendTransport` no longer awaits a poll for play/pause/seek/seek_by
  (optimistic UI already reflects them; the 1s playback poll catches up).
  `DisplayStreamingService.control` fires its status refresh in the background
  (unawaited) and skips it entirely for held seeks. hwdec (mediacodec-copy) stays
  the decode-side fix; this is the control-side fix.

### Hold-to-FF/rewind "doesn't work as should" — FIX — DONE
- Root cause: `_HoldSeek` wrapped a child button that carried its own onPressed,
  so the inner InkWell often won the gesture arena and the long-press
  acceleration never started (quick tap worked, hold didn't).
- Fix: `_HoldSeek` now owns both gestures (tap = one 10s step, long-press =
  accelerating 40/80/120s seek) and makes the child purely visual
  (`IgnorePointer`). No arena competition, no double-fire. Applies to all seek
  buttons (local player, display, surface).

### DIAL launch when the kiosk is backgrounded — NEW — DONE (first pass)
- `lib/services/dial_service.dart`: standard DIAL client -- SSDP discovery of the
  box's REST base (with a Cast-conventional `:8008` fallback on the known host),
  `launch(appName)`, `isAvailable`, `stop`. Permissionless plain HTTP; no Play
  Protect surface. Known apps: YouTube, Netflix, Prime Video, YouTube TV, Spotify.
- `TvTrackpad` gains an optional `onApps` chip ("TV apps"), shown when connected.
- `page3._showTvAppsSheet`: bottom sheet of launchable apps, using the paired
  kiosk/display host as the box address. This is the "select apps while the kiosk
  is in the background" tier for this Cast/DIAL box (it cannot D-pad the box's own
  launcher -- no system v2 -- so launch is the standard capability it exposes).
- First pass: DIAL app launch cannot be validated against the Vitron box from
  here; needs an on-box test. Mechanism + wiring are in.

### Drop the ADB injector (Play Protect) — DONE
- Deleted `LocalAdbInjector.kt`. Removed the adbd fallback from `systemKey`
  (accessibility-only now: returns 'accessibility' / 'no_a11y' / 'unsupported'),
  and the `injectKey` / `adbWarmUp` / `adbState` method channels + `adb_state`
  event. Removed `injectSystemKey` / `adbWarmUp` / `adbState` from
  `tv_remote_service.dart`, the adbd warm-up + retry + hint from `display_kiosk.dart`.
- The network-ADB client handshake was the signature Play Protect flags as a
  "remote access tool"; it was also dead on this box (5555 closed). System nav
  now goes exclusively through the user-enabled accessibility service.
- Left in place: `page3`'s bare TCP connect to :5555 (connect-only, no handshake)
  that only feeds the Pair-step hint line. Not a malware signature; can go next
  sprint if we want zero ADB mentions.

### Still needs the on-device pairing-stage overlay (build 313) to localise the
### pair loop; unchanged here.

## Display streaming "very low speed" — separate from control latency

Flagged that build 314 fixed control responsiveness but not the actual
*playback* being slow. Different layer: the control fix was the phone→kiosk
command path; this is mpv's handling of the LAN HTTP stream on the kiosk.

### Change — DONE (lib/widgets/display_kiosk.dart)
- mpv streaming tuning on the kiosk player (after hwdec): `cache=yes`,
  `cache-pause=no`, `cache-pause-initial=no`, `demuxer-readahead-secs=20`,
  `network-timeout=30`. The slowness pattern was mpv *pausing the picture*
  whenever its read-ahead cache dipped on a brief serve hiccup, and waiting to
  fill a large prebuffer before starting. Now it starts immediately and plays
  through momentary underruns with a bounded runway instead of freezing.
- Decode-mode readout on the kiosk diag: after open, query `hwdec-current`.
  Shows green `hw:<name>` when MediaCodec engaged, red `sw-decode` when it
  didn't. This is the decisive signal we were missing: if the box reads
  `sw-decode`, the "very low speed" is the SoC grinding frames on the CPU
  (the `-copy` HW path not engaging), NOT the network -- and the fix then is
  codec/container support, not more cache tuning.

### Honest note
- The `mediacodec-copy` HW path copies frames back to CPU for media_kit's
  texture render; on a weak SoC that copy is itself a cost, but it's required
  for media_kit's Video widget (direct `mediacodec`-to-surface would need a
  different render path). The on-screen `hw:` vs `sw-decode` readout tells us
  which regime we're in before we decide whether that render path change is
  worth it.
- Not yet touched: pausing the served torrent's seeding during display
  playback (frees phone CPU/radio) -- candidate if the readout shows HW decode
  is fine but throughput still stalls.
