# Sprint Burst: Screen-Display Integration into the Stream Button
**Date:** 2026-07-17
**Status:** 🟡 Partially built by `4f508bf`, but the loop is **non-functional**
— it reports success on both ends while transmitting no media URL. See §3.1.
**Resolves:** Stage E of `sprint_burst_display_streaming_garage_20260708.md`,
which was left "deferred/undecided" between (a) browser-pull, (b) app-to-app
discovery + pull, (c) sender push. **This sprint takes (c) sender push**, for
the reason in §2: the transport it needs is already built and proven.

---

## 1. Goal

Make the Stream/Play button *do something with the paired display*. Today the
Setup row **reports** pairing but **gates nothing** — Play always opens the
file locally via `OpenFile.open`, whether or not a display is connected. This
sprint makes Play route the stream to a paired display.

## 2. Why sender-push (option c) rather than (a) or (b)

The hard part of pushing a stream is transport, and it already exists and is
already tested:

- The sender serves any completed download over HTTP at
  `GET /api/v1/torrents/{id}/download`, with real Range/206 support, chunked
  off disk, memory-flat regardless of file size
  (`_torrentServeFile`, built in `sprint_burst_torrent_download_flow_20260701.md`
  Follow-up #6). It was built to survive dropped connections and resume — which
  is exactly what a remote player needs.
- The sender already knows the display's IP: `_displayClientIp`, captured from
  the `/share` handshake (`sprint_burst_display_streaming_garage_20260708.md` §4).
- The display already runs the same app, so it already has a microserver on
  :8440 and a media player path.

So (c) needs no new transport — only wiring. (a) proves nothing new; (b)
requires the filtered Display-Bot discovery that remains unbuilt.

## 3. Verified current state (re-checked against `4f508bf`, 2026-07-17)

`4f508bf "attempting integrating bot display mode"` landed after this spec's
first draft and builds most of the wiring. Re-verified line by line below.
See also `sprint_burst_20260717.md` (pattern audit) for the discovery inventory.

**Real and working:**
- `_torrentServeFile` — `GET /api/v1/torrents/{id}/download`, Range-capable.
- `/share` handshake + `_shareSession`; `_displayPaired` / `_displayClientIp`.
- `DeviceRole.isDisplayBot()` + `DisplayKiosk` routed from `main.dart:206`.
- `DisplayCommandBus` — sender POST reaches the kiosk widget on the display.
  The **signalling path is genuinely connected end to end.**

### 3.1 🔴 BLOCKER — the loop reports success but moves no media

The chain completes and *both ends claim success*, yet nothing plays. This is
worse than a visible failure, because it looks like it works:

1. **Sender never sends a media URL.** `_streamToDisplay` (`page3.dart`) posts
   `{infoHash, fileIndex, mimeType}`. `infoHash` is
   `download?.torrentId?.toString()` — the **sender's local libtorrent session
   ID** (an int like `"3"`), not an info-hash, and meaningless on another
   device. No `stream_url`, no magnet, no address of any kind is transmitted.
   The display is told to play something it has no way to locate.
2. **The display echoes a null.** `_displayPlay` returns
   `{'stream_url': data['stream_url']}` — but the sender never sent that key,
   so it echoes `null`, and still returns `success: true`. HTTP 200.
3. **The kiosk plays nothing.** `DisplayKiosk._playExternal()` only does
   `setState(_currentStage = 'playing / pause')` — a label change. No player,
   no `ACTION_VIEW` intent, no video surface. The command payload is received
   and discarded.
4. **The sender then reports success** — green "Streaming to display..."
   SnackBar on HTTP 200, which step 2 always returns.

Net: sender says streaming, display says playing, **zero bytes move**.

**Fix is small, because the transport already exists.** `_torrentServeFile`
already serves the completed file over Range-capable HTTP. Required:
- Sender: send `stream_url =
  http://<sender-LAN-ip>:8440/api/v1/torrents/{torrentId}/download`.
  Use the LAN IP (`NetworkInterface.list`, as the Setup sheet already does) —
  `localhost` resolves to the *display* on the display.
- Display: `DisplayKiosk` must actually open `stream_url` (ACTION_VIEW +
  mimeType). No FileProvider needed — it's a URL, not a local file.
- Only then does `success: true` mean anything.

### 3.2 Remaining stubs

- `GET /api/v1/display/status` → **hardcoded** `{ready: true, current_stage:
  "connected"}` regardless of reality. ⚠️ Nothing may gate on this until it
  reports real state, or callers will believe a display is ready when none is.
- `POST /api/v1/display/wake` → logs, returns success, wakes nothing. Real
  foreground takeover needs Device Owner / kiosk work (out of scope, Phase 5).
- `DisplayKiosk`'s dock buttons (Play/Pause/Stop/Vol) are decorative — no
  `onPressed`. Its stage bar advances only via `_playExternal`.
- Filtered Display-Bot discovery still unbuilt (`bot_mode` is broadcast,
  nothing filters on it).

## 4. Design — what the button becomes

`_remoteState`'s `completed` case currently returns a single action:
`(label: 'Play', onPressed: _playDownload)`. It gains a paired branch:

| Condition | Label | Action |
|---|---|---|
| completed, no display paired | `Play` | `_playDownload` — local, unchanged |
| completed, display paired | `Play on display` | push to display (below) |
| completed, paired, push failed | `Play` + error surfaced | fall back to local |

**Deliberately not a second button.** Figma's card carries exactly one action
(`sprint_burst_display_streaming_garage_20260708.md` and the Figma node
`1843:153` both show a single undivided button). The label mutates; the
anatomy doesn't grow.

**Push sequence (sender side):**
1. Resolve own LAN IP (already done for the Setup sheet via
   `NetworkInterface.list`) → build
   `http://<sender-ip>:8440/api/v1/torrents/{torrentId}/download`.
   Must be the LAN IP, never `localhost` — the URL is consumed on another device.
2. `POST http://<display-ip>:8440/api/v1/display/play`
   with `{"stream_url": "...", "title": "<item name>", "mime": "<inferred>"}`.
3. On success → button reflects "Playing on display".
   On failure/timeout → surface the error and fall back to local playback.

**Receive sequence (display side)** — this is what `_displayPlay` must
actually gain:
1. Parse `stream_url`.
2. Hand it to a player. Simplest first cut: `OpenFile`-equivalent for a URL,
   i.e. an `ACTION_VIEW` intent with the URL + MIME so VLC/MX handles it. This
   reuses the FileProvider/MIME lessons from `d206cd5` — but note a URL needs
   **no** FileProvider, since nothing local is being shared.
3. Report real state back via `/display/status`.

## 5. Phases

| # | Work | Est. | Blocked by |
|---|---|---|---|
| 1 | 🔴 Sender: send `stream_url` (LAN IP + `/torrents/{id}/download`) instead of the meaningless local `torrentId` — see §3.1 | S | — |
| 2 | 🔴 Display: `DisplayKiosk` must actually open `stream_url` (ACTION_VIEW + mime) rather than only flipping a label | S | 1 |
| 2b | `_displayStatus` to report real state instead of hardcoded `ready: true` | M | 2 |
| 3 | Error/fallback UX: push failure → local playback + clear message | S | 1, 2 |
| 4 | Two-device test per 20260708 Stage A–D, then push a real file | M | 1–3 |
| 5 | `/display/wake` real implementation (kiosk foreground) | L | Device Owner / kiosk work — out of scope |

## 6. Known constraints & risks

- **Pairing signal is garage-mode-only today.** `_shareSessionTimer` only runs
  when `AppConfig.isGarageMode`, so `_displayPaired` is always `false` in prod.
  Phase 1 must either lift that gate or accept the feature is garage-only for now.
  The build is currently on `MODE='prod'`.
- **"Paired" is still a proxy** — it means "someone completed the /share
  handshake", not "a Display Bot is ready to receive" (20260708 §3). With
  `/display/status` hardcoded, there is currently *no* honest readiness signal.
  Phase 2 is what makes the gate trustworthy.
- **`_shareSession` is in-memory** — sender restart drops pairing.
- **No auth** — anyone on the hotspot who completes the handshake counts as
  the display, and any device can POST `/display/play`.
- **Single display** — `_shareSession` is one slot; last handshake wins.
- **Sender must stay awake** — it *is* the file server for the duration of
  playback. Foreground service exists (`flutter_foreground_task`), but a long
  playback holding the sender online is a real-world constraint worth testing.

## 7. Open questions

- Should Play-on-display also keep playing locally, or is it exclusive?
- If the display is paired but the file isn't downloaded yet, does Start imply
  "download then push", or stay two steps?
- Should the sender show playback progress *of the display*, or is fire-and-forget
  acceptable for this sprint? (`/display/status` would have to be real either way.)
- Does `/display/play` need to survive the sender's app being backgrounded?
