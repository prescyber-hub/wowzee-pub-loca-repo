# Sprint Burst: Pattern Audit — Screen Display Mode & Staged Protocol Initialization
**Date:** 2026-07-17
**Status:** 🔍 Discovery — findings documented below; new feature request scoped below.

---

## 1. Goal

Perform a codebase-wide audit for two target patterns:
- **Screen display mode** references (kiosk, full-screen, wake/replace, display bot UI states).
- **Staged network protocol updates** intended to initialize the first prototype (protocol handshake, session bootstrap, stage-gated initialization).

Document every match with exact file paths and line numbers so the next sprint can pick up from concrete anchors rather than re-searching.

---

## 2. Findings

### 2.1 Screen Display Mode

| # | Pattern / Keyword | File | Line | Context |
|---|-------------------|------|------|---------|
| 1 | `full-screen display mode` | `MD files/sprint_burst_torrent_20260521.md` | 631 | 3rd press (while connected): TV is in sleep / non-main-display state → sends a "wake" command to bring the Display Bot back to its main kiosk interface (full-screen display mode). |
| 2 | `is_display_bot` detection | `lib/utils/device_role.dart` | 10, 12, 13 | `DeviceRole.isDisplayBot()` — detects Android TV / Leanback or large physical screen (>35" diagonal) via `device_info_plus` + `WidgetsBinding` metrics; result cached in `SharedPreferences` under `_prefsKey = 'is_display_bot'`. Returns `'BOT_DISPLAY_MODE'` or `'STANDARD'` via `getBotMode()`. |
| 3 | `DisplayKiosk` widget | `lib/widgets/display_kiosk.dart` | 3–163 | Minimalist embedded Display Bot kiosk UI: soft beige background, black screen area with thick orange border, green status light, orange control dock with 5-stage indicator bar (`scanning → connecting → connected → media loaded → playing / pause`) and Play/Pause/Stop/Vol buttons. |
| 4 | Wake command endpoint | `lib/micro-server.dart` | 4685–4699 | `_displayWake(HttpRequest)` — POST-only handler registered at `/api/v1/display/wake`; logs `🖥️ [DISPLAY] Wake command received - forcing kiosk to foreground (MVP)` and returns JSON stub `{'success': true, 'message': 'Display woken (MVP stub)'}`. |
| 5 | Wake trigger (sender side) | `lib/page1.dart` | 360–368 | 3rd press while connected shows SnackBar "Waking Display Bot..." and fires `http.post(Uri.parse('http://localhost:8440/api/v1/display/wake'))`. |
| 6 | Device role logging at startup | `lib/main.dart` | 6, 53–54 | Imports `widgets/display_kiosk.dart` and `utils/device_role.dart`; on startup calls `DeviceRole.isDisplayBot()` and logs `DISPLAY BOT (exclusive kiosk + BOT_DISPLAY_MODE)` or `STANDARD`. |

**Summary:** Screen display mode is **partially implemented** in `lib/`:
- Detection logic (`device_role.dart`) and kiosk UI (`display_kiosk.dart`) exist.
- Wake endpoint (`micro-server.dart`) and sender-side trigger (`page1.dart`) exist as MVP stubs.
- Missing: actual kiosk-to-foreground enforcement on the display device (the endpoint currently returns a stub; no `Activity` / `Intent` bring-to-front on the Android side), multi-display support, and any `/api/v1/display/*` receiver endpoints beyond `/wake`.

---

### 2.2 Staged Network Protocols / First Prototype Initialization

| # | Pattern / Keyword | File | Line | Context |
|---|-------------------|------|------|---------|
| 1 | `Ensure AppConfig is initialized first` | `lib/services/connection_service.dart` | 41 | Comment indicating ordering prerequisite before connection setup. |
| 2 | `repeatable, staged, with per-stage success criteria` | `MD files/sprint_burst_display_streaming_garage_20260708.md` | 23 | Test scenario design pattern — staged A/B/C/D/E with explicit pass/fail per stage. |
| 3 | `initializeSession(deviceId)` — Creates new 15-day session for first-time device | `MD files/chain_functionality_analysis_20260511.md` | 24 | Chain session bootstrap for first-time device activation. |
| 4 | Self-activation — initializes 15-day session (`first_time`) or 7-day session (`re_activation`) | `MD files/chain_functionality_analysis_20260511.md` | 362 | Session initialization logic with stage gating by device state. |
| 5 | Gossip protocols | `P2P_MARKETPLACE_ARCHITECTURE.md` | 345 | Swarm-based partial mesh + gossip protocols to replace full mesh beyond ~20-50 peers. |
| 6 | UPnP/DLNA, SSDP protocol | `MD files/torrent_integration_integrity_report.md` | 344 | `UPnPMediaRenderer` — standalone SSDP/UPnP protocol implementation, pending DLNA/Chromecast enhancement. |
| 7 | MSE/PE protocol | `MD files/torrent_integration_integrity_report.md` | 328 | `EncryptionHandler` encapsulates MSE/PE protocol inside `TorrentEngine`. |
| 8 | Handshake protocol | `MD files/TORRENT_UNINSTALL.md` | 18 | `lib/torrent/peer_connector.dart` — peer connection establishment, handshake protocol (now removed). |
| 9 | Protocol mismatch | `DISCOVERY_ISSUES.md` | 5 | Fundamental protocol mismatch between Python client and Dart micro-server, plus missing UDP response functionality. |

**Summary:** No single code path explicitly documents a "staged network protocols update to initialize first prototype" as a linear, gated sequence. The closest analogs are:
- The **garage-mode sprint** (`sprint_burst_display_streaming_garage_20260708.md`) which defines a repeatable staged test scenario (A/B/C/D/E) with per-stage success criteria — this is the closest existing template for "staged initialization."
- The **chain functionality analysis** (`chain_functionality_analysis_20260511.md`) which defines `initializeSession` gated by `first_time` vs `re_activation` — this is the closest existing template for "protocol-level first-prototype initialization."
- The **P2P architecture** doc sketches gossip protocols as a future staged upgrade path beyond a basic mesh.

---

## 3. Gaps Identified

| Gap | Evidence | Implication |
|-----|----------|-------------|
| Partial screen display mode implementation | Detection (`device_role.dart`) and kiosk UI (`display_kiosk.dart`) exist; wake endpoint (`micro-server.dart`) and sender trigger (`page1.dart`) are MVP stubs | Android-side foreground enforcement and `/api/v1/display/*` receiver endpoints still missing. |
| No staged protocol init sequence | No file chains multiple protocol steps into a gated "first prototype" initialization flow | Next sprint must define the stage order (e.g., AppConfig → discovery → session bootstrap → pairing). |
| Discovery protocol mismatch unresolved | `DISCOVERY_ISSUES.md:5` flags fundamental client/server protocol mismatch | UDP scan/scan-full reliability is blocked until protocol alignment is fixed. |
| Stream action button missing | Torrent download flow is completed; sender has no UI to push media to a paired display | New `POST /api/v1/display/play` endpoint + `page1.dart` Stream button + kiosk stage advance needed (§5). |

---

## 4. Recommended Next Actions

1. **Adopt the garage-mode staged template** (`sprint_burst_display_streaming_garage_20260708.md` §2) as the canonical format for any "initialize first prototype" sprint — stages A/B/C/D with explicit pass/fail per stage.
2. **Complete screen display mode implementation** — detection (`device_role.dart`) and kiosk UI (`display_kiosk.dart`) are in place; wake endpoint (`micro-server.dart`) and sender trigger (`page1.dart`) are MVP stubs. Remaining: Android `Activity`/`Intent` bring-to-foreground on the display device, full `/api/v1/display/*` receiver endpoints (`/ready`, `/play`, `/status`, `/stop`), and filtered "Display Bots only" discovery per `sprint_burst_torrent_20260521.md`.
3. **Implement Stream action button (§5)** — sender-side button in `page1.dart` gated on completed torrent + paired display; new `POST /api/v1/display/play` handler in `micro-server.dart`; display-side kiosk stage advance in `display_kiosk.dart`.
4. **Resolve discovery protocol mismatch** (`DISCOVERY_ISSUES.md`) before any prototype initialization that depends on reliable device discovery.

---

## 5. New Feature Request: Stream Action Button (Connected + Screen Mode)

**Observation:** The torrent download flow has been completed. In connected mode with a paired display device, the sender should expose a **"Stream"** action button that pushes the downloaded media to an already-running screen mode app on the big screen.

### 5.1 Requirements

| Requirement | Description |
|-------------|-------------|
| Trigger | Torrent download completes on sender device while a display is paired/connected (Setup row shows `Connected ✓`). |
| UI | A new **Stream** action button appears on the completed torrent item (or in the Streaming page's garage list), gated on: (a) download state = completed, (b) display status = paired. |
| Behavior | Tapping **Stream** sends the media to the already-opened screen mode app on the big screen via the local micro-server (`/api/v1/display/play` or equivalent). |
| Display side | The big-screen app (already in kiosk / screen mode) receives the stream command and begins playback in its `media loaded` / `playing` stage. |
| Fallback | If the display app is not running or the `/play` endpoint is unreachable, surface an error state on the sender (SnackBar / row status) rather than silently dropping. |

### 5.2 Proposed Endpoint Shape

```
POST /api/v1/display/play
Body: {
  "infoHash": "<torrent info hash>",
  "fileIndex": 0,            // which file in the torrent to stream
  "mimeType": "video/mp4"    // optional, derived from file extension
}
Response (stub today):
{ "success": true, "message": "Stream started (MVP stub)" }
```

### 5.3 Affected Files (Known Anchors)

| File | Role |
|------|------|
| `lib/page1.dart` | Add Stream button to garage list / completed torrent row; gate on paired display. |
| `lib/micro-server.dart` | Add `_displayPlay(HttpRequest)` handler for `/api/v1/display/play`. |
| `lib/widgets/display_kiosk.dart` | Advance `_currentStage` from `media loaded` → `playing / pause` when stream command received. |
| `lib/utils/device_role.dart` | No change; reuse `is_display_bot` / `getBotMode()` for receiver-side routing. |

### 5.4 Success Criteria

- [ ] Sender shows **Stream** button only when: torrent is completed AND display is paired.
- [ ] Tapping **Stream** calls `POST http://<sender-ip>:8440/api/v1/display/play` with `infoHash` + `fileIndex`.
- [ ] Display device (big screen) receives the command and advances kiosk stage to `playing / pause`.
- [ ] If display is unreachable, sender surfaces an error instead of silently failing.
