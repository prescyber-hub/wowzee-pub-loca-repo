# Sprint burst — 2026-10-17 (main)

## Reload paste flow → Supabase outbox (shipped earlier today, 4849968)

`page3.dart` `_ingestSms` stopped POSTing to the dead `/api/sms/ingest`
(code.run) and now parses the payer's sent M-Pesa SMS locally (ref + Ksh) and
PUTs the claim via `E2AvailabilityService.putPaymentOutbox` to
`wallets/{uid}/outbox/payment_*.json` (anon + RLS). chainz2 drains it and runs
the two-sided match. `_startLandBalanceWatch` polls `refreshWallet` (~8s × 15)
so the credit surfaces in-app. Verified end-to-end on build 330: single 150 →
180 ST instant; multiple 4×30 → one 144 ST at the 100-KSH threshold.

## Transaction thumbnails per type (gift / load / sample media)

The transaction rows showed a Material fallback icon from `_getTransactionIcon`
(card_giftcard for gift, toll for load) whenever a row had no cached purchase
image. Replaced those with bundled image thumbnails for three cases:

- **Load** (`purchase_token`) → `assets/images/tx_load.png` (gold coin)
- **Gift** (`gift` / `credit`) → `assets/images/tx_gift.png` (silver coins)
- **Sample media** — the seeded Big Buck Bunny title (`txn.transactionId ==
  kTestMovieTxnId`, `ent.movies`, CC BY 3.0) → `assets/images/tx_sample.png`
  (carrot, operator-supplied)

Wiring:
- `_txnThumbAsset(Tx txn)`: returns the asset path for those three (sample
  matched by txn id first, then gift/load by type), else null.
- `_buildDesignCard` gained an optional `thumbAsset`, threaded into `_thumb`.
- `_thumb(imageUrl, fallbackIcon, [thumbAsset])` priority: bundled thumbAsset →
  purchased item's cached network image → Material fallback icon. thumbAsset is
  only set for the three mapped cases, so real purchases and every other row are
  unchanged.
- Assets are 144×144 PNGs (center-cropped square, BoxFit.cover in the 72px box).
  `assets/images/` is a pubspec glob, so no pubspec change.

Note on the third image: the originally-supplied bunny was Bugs Bunny
(watermarked WB IP) — not shippable; operator supplied a generic carrot
instead, which pairs with the (free, CC) Big Buck Bunny sample title.

Decisions (operator): gold→load, silver→gift, carrot→Big Buck Bunny sample;
supply the sample asset rather than an original bunny.

## Kiosk 30% preload — Option 3: robust transport + rewind/forward window

Decision (operator): of the three directions for the kiosk playback, take
**Option 3** — keep the bounded ring (low-storage boxes are a product feature;
full-file and torrent-on-TV were rejected), and fix the transport we have.
Option 1 (native libtorrent_flutter extension for bounded windowed torrenting)
is the real long-term target, scoped separately. Investigation confirmed the
phone keeps finished torrents seeding (not auto-paused/removed, LSD on) and the
plugin is magnet+stream level only (its own code: "Full support requires
libtorrent_flutter API extension"), so Option 1 is native work.

Changes (lib/services/playback_cache_service.dart):
- **Parallel Range prefill** — the sequential one-4MB-at-a-time prefill (the
  stall that left the ring empty and the bar near 0 behind a single slow Range
  request) now pulls segments in concurrent batches of 4. Deadline, fail-fast
  (no segments → throw → direct-stream fallback), and progress+time-floor all
  preserved.
- **Concurrent fetch-ahead** — the near window ahead of the playhead is filled
  in parallel, then opportunistic fill continues a batch at a time within
  budget, so the cache stays ahead and stops under-running mid-play.
- **Streaming I/O off the isolate** — segment fetch pipes the HTTP response
  straight to disk (no toBytes() 4MB heap buffer); the proxy serves via
  file.openRead(within, within+take) instead of readAsBytes()+sublist. Removes
  the per-fetch / per-serve 4MB buffers that were blocking the event loop and
  starving control + /status (the "circle works partially").
- **Window metric** — added bufferedBehindFraction (contiguous cached segments
  behind the playhead) and surfaced buffered_behind in the proxy /status.

Window UI (lib/page3.dart): the TV-display seek bar already paints played and
played+ahead (forward-available). Added a **rewind-available** band — the last
`behind` of the played track tinted lighter (white@0.28) via nested
FractionallySizedBox (outer centerLeft widthFactor played, inner centerRight
widthFactor behind/played) — so the user sees how far back a seek stays instant.
Both render sites (main control + _buildDisplayTransport) updated; `behind`
comes from _playbackStatus['buffered_behind'] (the whole kiosk snapshot is
already captured there).

CI invariants (scripts/ci/check-apk-share.sh) preserved: display_kiosk.dart
still uses PlaybackCacheService.instance.start( + readyFraction and
player.open(Media(; _torrentServeFile keeps partialContent/206.

NOT compiled here (no Flutter toolchain) — static-reviewed only. The nested-
FractionallySizedBox band geometry needs an eyeball on the next build.

## Wallet card — LED dot-matrix restyle (black + orange)

Operator ask: give the wallet card the lit dot-matrix watch look, in the
current palette — black background, orange fonts, true dot-matrix digits (not
just a glow).

_HeroCard (lib/page3.dart) restyled:
- Tokens flipped: _bg → near-black #080604, _ink → lit orange #EC5D10, _muted →
  dim orange #8A4A22 (labels), _rule → orange@16%, _chip → dark disc #17100A
  (orange ring + icon). Every element already keys off these tokens, so the
  flip cascades (figure, unit, instruction, caret, input underline, status
  dots, chip).
- True dot-matrix: the figure and the stat values now render in
  GoogleFonts.dotGothic16 (a real dot-matrix face, via the google_fonts package
  already used for poppins/jetBrainsMono — no bundled asset, no network beyond
  what poppins/jetBrainsMono already need). Labels stay poppins (dim orange) for
  legibility.
- LED bloom: _glow (orange blur shadows) on the figure + values; the card gets
  a 1px orange hairline border and a soft orange boxShadow for the lit-glass
  ambiance.

Scope: the wallet _HeroCard only. The sibling stream card (separate token block,
~line 7105) and WalletStatusCard/header were left as-is pending a go to unify.

NOT compiled here — static-reviewed. DotGothic16 glyph metrics + the glow need
an eyeball on the next build; google_fonts fetches the face on first online run
(same as the existing poppins/jetBrainsMono) then caches.

## Wallet card — LED alert/busy blinks

Operator: important notifications flash the card in reversed colours (short
blinks); continuous processes get a long slow blink.

_HeroCard (lib/page3.dart):
- Two controllers: _alertBlink (one-shot ~3 fast flashes, 620ms) and _busyBlink
  (slow 1100ms pulse, repeats while busy).
- The build is wrapped in a ColorFiltered(BlendMode.difference, orange@t) so a
  blink literally reverses the LED colours (black glass ↔ orange) — t = max of
  the alert flash (abs-sine, ~3 humps) and a gentler busy pulse (×0.45).
- All four important events self-detected from the card's own inputs (no new
  triggers threaded through page3): errorTrigger change, Balance stat rose
  (credit / reload confirmed), Wallet stat → 'Inactive', chip became tappable
  (update ready). An explicit alertTrigger is also accepted.
- busy (long blink) wired at the call site from _displayBuffering ||
  _landResolveTimer.isActive (TV buffering or a reload confirming).

NOT compiled here. The difference-blend invert + flash cadence want an eyeball
on the build.

## Pay — partial-payment count (source A: local tally, regex vs minimum)

Operator rule: "regex at phone for below minimum; if greater, post as single;
on post, first/last above-minimum-total." So the phone classifies each pasted
load by its regex-parsed amount against AppConfig.mintFloorKsh (100):
- amount >= minimum → a SINGLE payment (credits on its own); clears any partial
  tally.
- amount < minimum → a PARTIAL: _partialCount++ and _partialTotal += amount,
  persisted (SharedPreferences wallet_partial_count / wallet_partial_total).

Display: while partials are accumulating and total < minimum, the idle wallet
card instruction reads "N partial(s) · X/100 · send Y more" (balance stays the
anchor stat). The submit snackbar says "Single payment…" vs "N partials …".
"Single intelligently by count": one >= min load reads single; multiple sub-min
reads as the partial count. Every load is still PUT to the outbox regardless —
chainz2 does the real batch/credit; this is the phone's local view.

Reset: _startLandBalanceWatch captures the balance at submit and clears the
tally when the balance rises (credit landed → batch closed).

Chosen source A (local, offline, this-phone-only). Source B (chainz2 publishes
the open-batch count in client_device.json for cross-device accuracy) remains a
later option. Static-reviewed, not compiled.

## Pairing green banner — gentle fade (not persistent)

display_kiosk.dart: the green 'connected' banner only auto-hid when
_a11yEnabled, so without Accessibility it sat forever — and even then it
hard-cut. Ungated the fade (fires regardless of a11y), reset the hide flag when
the stage leaves 'connected' (so a re-pair shows again), and wrapped the banner
in a 900ms AnimatedOpacity + IgnorePointer so it fades gently out.

## Play-on-display flow — button morph + control group synced to the kiosk

Operator spec: on "Play on display", the pressed button loads (label between the
two states), % visible across three surfaces, and the control button group
appears at the same instant as the kiosk's streaming player.

page3.dart:
- _displayActiveTxnId tracks the txn streaming to the display; set in
  _streamToDisplay, cleared on the stop path.
- The Play-on-display button label morphs through the phases: 'Play on display'
  → 'Loading N%' (while buffering, from _displayBufferPct) → '● Playing', so the
  button is a third preload surface (alongside the card and the kiosk ring).
  _singleActionButton now wraps its label in an AnimatedSwitcher (fade) so the
  morph animates.
- Sync: the single (morphing) button is held until the KIOSK reports
  current_stage == 'playing / pause'; only then does isThisPlaying flip and the
  control housing (_displayPlayingActionButtons) appear — so controls arrive in
  sync with the TV player, not during buffering. Guarded by !_localPlayerActive
  so phone-local playback (which has no kiosk stage) is unaffected.

Note: during buffering the single button (Loading %) + kiosk ring carry the
preload; the dedicated loading sub-card (inside the control housing) shows once
controls appear. If the loading card should ALSO show in the single-button
phase, that's a small follow-up restructure.

FGS/battery: no change — battery-optimization exemption is already requested
(main.dart:242); the residual microserver kills are footprint/OOM + Samsung
sleeping-apps + the Android-15 dataSync cap (see streaming-monitor plan).

Static-reviewed, not compiled.

## Q1 streaming monitor — queryable endpoints + termux script

Decision (operator): "trust judgment, install the Q1 direction" — instrument the
HTTP path this iteration with a transport-agnostic monitor, so streaming tests
are measured and failed changes validate against the backlog (and the same
monitor validates a torrent relay later).

Sender (lib/micro-server.dart):
- _streamStats + _recordServed/_countedServe tally every byte served to each
  kiosk, wired into BOTH serve paths: _torrentServeFile (Range, the completed-
  download / play-on-display case) and _proxyToNativeStream (native stream).
- GET /api/v1/stream/stats → { phone_ips, is_hotspot_ap, active_streams:[{client_ip,
  bytes_served, started_at, last_served_at, path}], totals }. Routed before the
  /api/v1/stream/ prefix so "stats" isn't parsed as a stream id.

Receiver (lib/services/playback_cache_service.dart):
- Added _receivedTotal (cumulative, NOT the bounded cached_bytes) incremented in
  _fetchSegment, exposed as received_total in :8441/status, reset in stop().

Monitor (scripts/stream_monitor.py, termux, stdlib-only):
- Polls phone :8440/api/v1/stream/stats (sent) + kiosk :8441/status (received)
  every ~1s and logs: sent MB (+rate) | rx MB (+rate) | gap | buffer/total |
  ahead% | state, plus unreachable-end detection. Writes stream_monitor.log.
- Run: python stream_monitor.py --phone <ip> --kiosk <ip>
- The sent/received gap localizes a failure: nothing leaving phone = serve bug;
  leaving but not arriving = network/hotspot; arriving < bitrate = underrun.

Test backlog this validates: hotspot vs WiFi throughput · prefill reaches the
30% gate · steady sender-rate >= bitrate · seek refetch burst · phone
backgrounded (bytes keep flowing = FGS alive, stop = killed; cross-ref
logcat lmkd/tombstone to classify RAM-kill vs crash vs Samsung reap).

Static-reviewed, not compiled (Dart); stream_monitor.py parse-checked.

## Confirm + fix: start the micro-server from the landing (grey indicator)

Confirmed the reset instruction exists: _RestartHelpCard (page3) animates the
3-beat notification reset — "pull down · tap 'Wowzee is running' → tap Stop →
open Wowzee again" — but it's tied to a stuck download, and the notification
path can't work once the service is dead (no notification to tap).

Gap: the micro-server status (_buildMicroServerStatus, rendered on the landing
via page1) shows grey (Icons.flash_on, 'Micro-server offline') when
MicroServerHealth.alive == false, but was NOT tappable — so in the grey state
there was no way to start it.

Fix (page1 + page3 copies): in the grey/offline state the indicator becomes a
start control on the SAME landing interface — '⚡ Start' + tooltip 'Micro-server
offline — tap to start', tapping calls the existing
MicroServerHealth.instance.ensure() (restarts the server) with a 'Starting
Wowzee service…' snackbar. Active state unchanged (yellow tooltip). No
navigation needed; starting lives where the grey indicator is.

## Landing balance — decimal display

_HeroCard Balance stat now formats with toStringAsFixed(1) (e.g., 464.0 ST)
instead of _stAmount (which dropped the decimal for whole numbers), matching
the header readout.

Static-reviewed, not compiled.

## Flawless streaming on low-storage boxes + Enable Wowzee Remote fix

Two measured failures from the 8:59pm/9:01pm VITRON test, fixed together.

### 1. Streaming deadlock on the 1GB-storage VITRON (root cause, measured)

Diagnosed with stream_monitor.py, not guessed: phone sent 2861MB, kiosk rx
stuck at 16MB. PlaybackCacheService budget = min(25% free disk, 500MB devCap),
floored at segmentBytes×4 = 16MB. The VITRON's near-full 1GB internal store
collapses the budget to the 16MB floor. At 16MB with the playhead at 0, the
rewind margin protects every cached segment → nothing evictable → the ring
can't grow past 16MB → DEADLOCK. Playback never starts; the kiosk's prefill
loop then burns its single Dart HTTP isolate, so even the instant-ack
/display/session + /display/play endpoints stall and the phone's 20s/25s
send-timeouts fire as "display rejected the stream".

Fix — fast-bail (playback_cache_service.dart, in start() before _startProxy):
after the length probe, if _budgetBytes < min(_totalBytes, readyMinBytes)
[30MB] the cache can't even hold the ready gate, so throw immediately. The
kiosk's _playExternal try/catch (display_kiosk.dart) sets cacheOk=false and
plays the DIRECT phone URL into mpv's RAM cache. No proxy, no 45s prefill, no
isolate thrash → the ack endpoints stay responsive and the 20s/25s timeouts
are no longer tripped. Direct is viable here: the LAN far outruns the bitrate.
Small files (total < 30MB, budget >= total) still cache whole — no regression.

Direct-path mpv tuning (already hardened, confirmed) for the weak box:
cache=yes, cache-pause=no, cache-pause-initial=yes→no after open,
demuxer-readahead-secs=60, network-timeout=120, reconnect_streamed, framedrop
vo, plus a software-decode retry on codec/hwdec open failure.

### 2. "Enable Wowzee Remote" button did nothing on the VITRON

Traced: Flutter button → MethodChannel com.loca_v6/tv_remote →
TvRemotePlugin.openAccessibilitySettings → startActivity(
ACTION_ACCESSIBILITY_SETTINGS). VITRON firmware (SMART_TV, build 20230719)
doesn't resolve that intent → ActivityNotFoundException → result.error → the
Flutter layer swallowed it (fire-and-forget unawaited) → button looked dead.

Fix — native fallback chain + on-screen manual path:
- TvRemotePlugin.kt: openAccessibilitySettingsChain() attempts, in order,
  ACTION_ACCESSIBILITY_SETTINGS → ACTION_SETTINGS (each startActivity in a
  try/catch, since resolveActivity is unreliable under Android-11 package
  visibility), then getLaunchIntentForPackage(com.android.tv.settings /
  com.android.settings). Returns a tag: "accessibility" | "settings" |
  "settings_home" | "none".
- tv_remote_service.dart: openAccessibilitySettings() now returns that tag
  (Future<String>) instead of void; 'none' when the plugin is unavailable.
- display_kiosk.dart: the button awaits the tag, shows a spinner while the
  intent chain is in flight, and when it didn't land on the Accessibility list
  renders the manual path ON THE TV in orange — "Settings → Accessibility →
  Wowzee Remote → turn On" (or the full "open Settings from the TV's home"
  path when the firmware opened nothing). Re-checks accessibilityEnabled after,
  so if it's already on the hint is suppressed.

CI: check-apk-share invariants still hold (PlaybackCacheService.instance.start,
readyFraction, player.open(Media, 206/partialContent all intact).
Static-reviewed, not compiled (no Dart/Kotlin toolchain in this env).

## Wallet process flow also redeems Token Activation Codes (TAC)

The landing "process" flow (paste-to-load) now recognises a TAC alongside the
M-Pesa paste. A TAC is a bearer code chainz2 mints (TAC-XXXXXXXX) that credits
tokens directly.

Detection (page3, phase-2 of the paste handler):
- `_extractTac(s)` pulls `TAC-XXXXXXXX` (6–12 chars, dash optional) from typed
  OR pasted text, normalised upper-case.
- A TAC is only read from text that does NOT contain "confirmed", so a real
  M-Pesa message is never mistaken for one. M-Pesa path is unchanged.
- Safety guard at the top of `_ingestSms` routes a stray TAC to redeem too.

Redeem (`_redeemTac`) — **Supabase outbox, no backend URL** (same channel as
every other process action; Northflank URL stripped from this flow):
- `E2AvailabilityService.putTacOutbox(userId, code, lat, lon, countryIso)` PUTs
  `wallets/{uid}/outbox/tac_{code}.json` (Supabase Storage, anon + RLS).
- A Termux service (chainz2 e2_outbox_worker) drains it and consumes the local
  `/api/tac/redeem` (loopback); the credit lands on the balance.
- `country_iso` from the SIM (permission-free) + best-effort GPS lat/lon
  (geolocator, medium, 6s cap, only if granted) ride along; never block submit.
- After submit, `_startLandBalanceWatch(code)` polls the wallet for the credit,
  exactly like the M-Pesa reload flow.

Landing feedback: submit ok -> "Activating TAC-… — confirming…" then the
balance watch surfaces the credit; submit fail -> "could not submit TAC".

Server side (chainz2 termux-eval): model + loopback `/api/tac/redeem` + admin
dashboard + merged SIM/geocode location + `tac_` draining in e2_outbox_worker.
CI check-apk-share invariants still hold. Static-reviewed, not compiled.

## 2026-10-22 — TV season ids and live price

Admin stored compact ids (`S605`, `S204`) with no `E`. The APK parser only knew `S#E##`, so both fell back to `S1E01`. The cover said `Series · 3 eps` and still showed 50 ST after the admin price was set to 15.

### Id
- Compact form: last two digits are the episode, the rest is the season.
- `S605` → `S6E05`, `S204` → `S2E04`, `S1E06` stays `S1E06`.
- Same rule in chainz2 admin `formalEpisodeId` (blur/save).

### Cover
- `15 ST · Series · S1 S2 S6 · 3 eps`
- Total episode count stays. Seasons are the distinct ones on the show.

### Price
- Refresh now also reads live chainz (`baseUrl` and `localhost:8081`) and keeps the newer `updated_at` over the e2 snapshot, so an admin price edit shows without waiting for the publish cycle.

### Test
- [ ] Slow Horses cover lists S1 S2 S6 and 3 eps.
- [ ] Episode rows: S6E05 · Ep5, S2E04 · Ep4, S1E06 · Ep6.
- [ ] After admin price 15 and Refresh, cover and episode badges show 15 ST.
