# Sprint Burst: Display Pairing Truth + Dedicated Streaming Service

**Date:** 2026-09-11\
**Status:** In progress\
**Scope:** Smartphone to Android TV / kiosk pairing, then app-to-app media streaming.

**Update:** The phone-side PIN entry now mirrors the entered code in a centered circular display. Android TV's native PIN remains owned by the TV system.

## 1. Outcome

Make the smartphone and TV flows honest and deterministic:

1. Discover the target TV or kiosk.
2. Complete the correct pairing protocol.
3. Connect to the TV remote channel only after pairing succeeds.
4. Treat the same Loca V6 app on both devices as a shared application capability, not as proof that Android TV Remote pairing has completed.
5. Move media playback behind a dedicated display-streaming service instead of keeping playback state and transport logic spread across `page3.dart`, `micro-server.dart`, and `DisplayKiosk`.

The same APK on both devices makes the app-to-app protocol available on both ends. It does **not** bypass Google's Android TV Remote security handshake when we use the remote-control channel: that channel still requires the TV's PIN, a client certificate, and a successful TLS session.

## 2. Current diagnosis

### 2.1 Confirmed smartphone UI defect

`TvStage.label` used `_wowzee._tcp` kiosk discovery to show **Launch app** even when `TvRemoteService.isConnected` was false. The action then opened the scan / pair flow, so the user saw a state transition that the action could not fulfil.

**Fixed in this sprint:**

- `lib/services/tv_stage.dart`
- Remote connection is checked first.
- The label remains **Scan** until the Android TV Remote connection reports `connected`.
- A kiosk advertisement is only used as evidence that the app is already running after the remote connection is established.

### 2.2 Pairing is a separate protocol

The current remote path has two distinct TLS sockets:

| Purpose | Port | Implementation |
| --- | --- | --- |
| Pairing and PIN exchange | 6467 | `TvRemotePairing` |
| Remote control after pairing | 6466 | `TvRemoteConnection` |

The expected sequence is:

`discover -> connect 6467 -> pairing request -> options -> configuration -> TV shows PIN -> submit PIN -> secret ack -> connect 6466`

A successful mDNS scan only proves that a service was advertised. It does not prove that the PIN exchange, certificate registration, or control connection succeeded.

### 2.3 App-to-app kiosk discovery is different

`_wowzee._tcp` discovery finds a Loca V6 kiosk advertising its HTTP service on port 8440. This is useful for streaming and can work on displays that do not expose Android TV Remote. It is not equivalent to Android TV Remote pairing.

The `/share` handshake is also not equivalent to either protocol. It currently provides a session-local display IP and installation flow, but not a durable, authenticated playback session.

## 3. End-to-end flow

The remote-control path and the streaming path share discovery, but they do not share the same proof of readiness. Remote pairing is needed to control the TV and automate installation. Streaming needs the Loca V6 kiosk service and a valid app-level display session.

```mermaid
flowchart TD
  P[Phone: open Display] --> S[Scan local network]
  S --> D{What is discovered?}

  D -->|Android TV Remote| R1[Connect TLS to TV:6467]
  R1 --> R2[Pairing request / options / configuration]
  R2 --> PIN[TV displays native 6-character PIN]
  PIN --> ENTER[Phone enters PIN in centered circle]
  ENTER --> CHECK{PIN accepted?}
  CHECK -->|No| FAIL[Show pairing error; stay at Scan]
  CHECK -->|Yes| ACK[TV returns secret_ack]
  ACK --> R3[Connect remote channel:6466]
  R3 --> INSTALL[Phone sends reachable /share URL]
  INSTALL --> TVAPP[TV installs and launches Loca V6]

  D -->|Loca V6 kiosk already running| KIOSK
  TVAPP --> KIOSK[TV advertises _wowzee._tcp on HTTP service]
  KIOSK --> DISCOVER[Phone discovers kiosk host]
  DISCOVER --> SESSION[Create app-level display session]

  SESSION --> READY{Display session valid?}
  READY -->|No| UNAVAILABLE[Display unavailable]
  READY -->|Yes| DOWNLOAD[Phone completes torrent download]
  DOWNLOAD --> SERVE[Phone torrent server exposes Range URL]
  SERVE --> COMMAND[Phone sends play command to display service]
  COMMAND --> VALIDATE[Display validates session and stream URL]
  VALIDATE -->|Invalid| STREAMERROR[Display reports error]
  VALIDATE -->|Valid| FETCH[TV player fetches URL from phone]
  FETCH --> STATE[Display service reports media loaded / playing]
  STATE --> CONTROLS[Phone sends play / pause / stop / seek]
  CONTROLS --> STATE

  classDef discovery fill:#D9EAF7,stroke:#1D5D8F,color:#12344D,stroke-width:2px;
  classDef pairing fill:#FFF0C2,stroke:#B7791F,color:#5F370E,stroke-width:2px;
  classDef install fill:#E8DDF8,stroke:#6B46C1,color:#32205F,stroke-width:2px;
  classDef streaming fill:#D8F3DC,stroke:#2F855A,color:#17452B,stroke-width:2px;
  classDef success fill:#B7E4C7,stroke:#1B7F4B,color:#103D27,stroke-width:2px;
  classDef failure fill:#FFD6D6,stroke:#C53030,color:#63171B,stroke-width:2px;
  class P,S,D,KIOSK,DISCOVER discovery;
  class R1,R2,PIN,ENTER,CHECK,ACK,R3 pairing;
  class INSTALL,TVAPP install;
  class SESSION,READY,DOWNLOAD,SERVE,COMMAND,VALIDATE,FETCH,CONTROLS streaming;
  class STATE success;
  class FAIL,UNAVAILABLE,STREAMERROR failure;
```

### Flow invariants

- **Scan** means only that a device or service was found.
- **Paired** means the Android TV PIN exchange returned `secret_ack`.
- **Connected** means the phone completed the remote-control TLS connection on `6466`.
- **Installed** means the TV reports the Loca V6 package in the foreground.
- **Stream-ready** means kiosk discovery plus a valid app-level display session.
- **Playing** means the display reports a real player state, not merely HTTP `200` from the play command.
- The torrent bytes flow from the **phone's torrent server to the TV player**; the display service sends commands and status but does not copy the file.

## 4. Exact pairing fixes

### P1. Keep state machines separate

Use separate state names and UI evidence for:

- `remoteDiscovered`
- `remotePairingInProgress`
- `remotePairingCodeRequired`
- `remotePaired`
- `remoteConnected`
- `kioskDiscovered`
- `shareSessionReady`
- `streamSessionReady`

Do not derive `remoteConnected` from kiosk discovery, `/share-session`, or a successful HTTP request.

### P2. Make native pairing failures observable

`TvRemotePlugin` must emit structured failure information for each stage:

- TLS socket creation / handshake
- pairing request acknowledgement
- options acknowledgement
- configuration acknowledgement
- PIN validation
- secret acknowledgement
- control-channel connection

The Dart sheet should show the last stage and preserve the native error. A failed pairing must never leave the button in a paired or launchable state.

### P3. Verify the PIN exchange contract

Test the native implementation against a real Android TV and record:

- selected host and advertised service port
- actual pairing socket port (`6467`)
- whether the TV emits `configuration_ack`
- whether the PIN is hexadecimal and six characters
- whether the TV returns `secret_ack`
- whether the subsequent `6466` TLS connection succeeds

The client certificate must remain stable for the device, because the TV stores that certificate after pairing. Clearing the Android app data intentionally resets this identity and requires pairing again.

### P4. Make connection ownership explicit

Only `TvRemoteService` owns the remote connection. `TvStage` reads its state; widgets do not infer connection success from labels, HTTP status, or discovery. On disconnect, clear the connected state and require a new connection or a known valid stored pairing identity.

### P5. Center the phone-side PIN and continue to install

**Implemented in this sprint:**

- `lib/widgets/tv_connect_flow.dart` displays the entered PIN in the center of a circular orange-accented control.
- The text field remains the input source and updates the circle live.
- On `secret_ack`, the pairing sheet closes and the remote connection starts on port `6466`.
- The streaming page then exposes **Install app**. That action sends the phone's reachable `http://<phone-ip>:8440/share` URL to the TV browser.
- After the TV reports the Loca V6 package in the foreground, the action becomes **Launch app**.

### P6. Keep the same-app shortcut app-level

When both devices run Loca V6, use the kiosk advertisement plus an application handshake for streaming. Do not force Android TV Remote pairing merely to play media. Use Android TV Remote only for TV navigation, browser launch, and foreground-app control where that capability is available.

## 5. Dedicated display-streaming service

### 4.1 Responsibility

Create `DisplayStreamingService` as the single app-level owner of:

- display capability discovery
- display session identity
- sender-to-display play commands
- playback status
- play/pause/stop/seek/volume transport
- stream URL validation
- session expiry and disconnect handling

`Page3` should choose a display and request playback. It should not construct URLs, know endpoint paths, poll raw HTTP responses, or own display session state.

### 4.2 Sender and display responsibilities

**Sender:**

- Keeps the completed torrent file available through the existing Range-capable torrent endpoint.
- Creates a reachable LAN URL, never `localhost`.
- Sends a play command containing `stream_url`, title, MIME type, and a session id.
- Keeps serving the file for the duration of playback.

**Display:**

- Runs `DisplayStreamingService` alongside the kiosk UI.
- Validates the sender/session before accepting a command.
- Opens the URL with the selected media player or in-app player.
- Reports real stages: `idle`, `connecting`, `media loaded`, `playing`, `paused`, `stopped`, `error`.
- Owns playback controls and exposes status from the actual player state.

### 4.3 Proposed service contract

Keep the general microserver for existing APIs, but move display behavior behind one service boundary. The first implementation may register these routes on the existing HTTP server; a separate listening port is optional and should only be introduced if isolation is required.

| Method | Route | Purpose |
| --- | --- | --- |
| `POST` | `/api/v1/display/session` | Create or refresh a display session |
| `GET` | `/api/v1/display/status` | Return real player and session state |
| `POST` | `/api/v1/display/play` | Accept a validated stream command |
| `POST` | `/api/v1/display/control` | Play, pause, stop, seek, volume |
| `DELETE` | `/api/v1/display/session` | End the session and stop playback |

The existing `8441/control` and `8441/status` paths should become compatibility routes only, then be removed after callers migrate. The sender's torrent file URL remains on the sender's torrent server; it is not copied into the display service.

### 4.4 Minimal command shape

```json
{
  "session_id": "stable-session-id",
  "stream_url": "http://192.168.1.20:8440/api/v1/torrents/3/download",
  "title": "Big Buck Bunny",
  "mime_type": "video/mp4"
}
```

A successful HTTP response means only that the command was accepted. The UI may report **Playing on display** only after status reports `playing` or `media loaded`.

## 6. Implementation order

1. **Done:** fix the false `Launch app` state in `tv_stage.dart`.
2. Add structured native pairing stage/error events.
3. Add a real pairing test log for one Android TV model and one failure case.
4. Separate remote-pairing state from kiosk/share state in `TvRemoteService`.
5. Add `DisplayStreamingService` and move raw display HTTP calls out of `page3.dart`.
6. Route `DisplayKiosk` playback and controls through that service.
7. Add session validation and real status reporting.
8. Retire the legacy `8441` display control paths after two-device testing.

### 6.1 Completeness through step 8

| Step | Work item | Status | Completeness | Current evidence / remaining work |
| --- | --- | --- | --- | --- |
| 1 | Fix false **Launch app** state | **Complete** | 100% | `lib/services/tv_stage.dart` now requires `isConnected` before showing **Launch app**. |
| 2 | Structured native pairing stage/error events | **Complete** | 100% | Native pairing emits TLS, request, options, configuration, PIN, secret, paired, and failure stages through the Flutter event channel. |
| 3 | Real Android TV pairing test log | **Blocked on hardware** | 0% | Instrumentation is ready, but a committed success/failure log still requires a real Android TV run with ports `6467`/`6466`. |
| 4 | Separate remote-pairing and kiosk/share state | **Mostly complete** | 85% | `TvRemoteService` now exposes `remotePaired`, `isConnected`, `pairingStage`, and `kioskDiscovered`; share readiness remains page-level state until session ownership is fully consolidated. |
| 5 | Add `DisplayStreamingService`; remove raw display HTTP from `page3.dart` | **Mostly complete** | 85% | New service owns display session, play, status, and controls; `page3.dart` still constructs the sender torrent URL and retains UI polling state. |
| 6 | Route `DisplayKiosk` playback and controls through the service | **Mostly complete** | 80% | Kiosk consumes validated play/control commands through the bus and reports real player state; final service injection and player lifecycle cleanup remain. |
| 7 | Session validation and real status reporting | **Complete** | 100% | Display sessions are created, validated on play/control/status, ended explicitly, and status comes from the kiosk playback bus. |
| 8 | Retire legacy `8441` display control paths after two-device testing | **Code migration complete; test pending** | 80% | `page3.dart` no longer calls `/control` or `/status` on `8441`; physical two-device verification and final compatibility cleanup remain. |

**Overall implementation completeness:** approximately **79%** by the eight planned steps, weighted equally. The code path is implemented through session-validated streaming; the remaining gap is physical Android TV verification and final consolidation of URL construction/player ownership.

## 6.2 Local CLI completeness precursor

Two standard-library-only Python CLIs now provide a repeatable local protocol test without changing GitHub Actions or the APK workflow:

| CLI | Role | Simulates |
| --- | --- | --- |
| `android_tv_cli/cli_tv_simulator.py` | Adjacent TV/protocol server terminal | Real TLS/protobuf Android TV Remote v2 pairing on `6467`, remote/D-pad/app-link server on `6466`, plus kiosk HTTP session, stream fetch, playback status and controls |
| `android_tv_cli/cli_phone_simulator.py` | Real-TV test driver | Mandatory `androidtvremote2` TLS/protobuf pairing, remote connection, D-pad navigation, app launch, downloaded-torrent HTTP source with Range support, display session, play/status/control/expiry checks |

The phone CLI uses the actual Android TV/APK ports:

| Capability | Local CLI port | APK/device port |
| --- | --- | --- |
| Display HTTP service | `8440` | `8440` |
| Pairing channel | `6467` | `6467` |
| Remote/D-pad channel | `6466` | `6466` |
| Discovery broadcast | `8441` | `8441` |
| Phone torrent fixture | `18442` | sender's `8440` torrent endpoint |

Run the real remote test from the repository root:

```text
python -m pip install androidtvremote2
cd android_tv_cli
python phone_cli.py --tv-host 192.168.1.42 --force-pair --media-advertised-host 192.168.1.20
```

The first run prompts for the PIN and stores the client identity under `.cli-state/`; later runs reuse that certificate. The phone CLI is intended to run against `android_tv_cli/cli_tv_simulator.py` for a local protocol transition test. Both sides use the generated protobuf classes, TLS certificates, length-delimited framing, PIN digest, feature negotiation, D-pad messages, and app-link messages. The local server does not render a physical TV screen, but it validates the wire contract before APK hardware testing.

The TV terminal logs the adjacent device's discovery probe and broadcast, pairing stages, PIN result, remote connection, every D-pad key, app launch, session lifecycle, HTTP responses, byte count fetched from the torrent fixture, and playback controls. The phone terminal logs and asserts the same stages, prints the precursor table, and exits non-zero on the first failed protocol assertion.

### CLI precursor table

| Stage | CLI assertion | APK translation target | CLI status |
| --- | --- | --- | --- |
| 1 | Display discovery | `_wowzee._tcp` / display capability is found before pairing | Supplied real TV host plus HTTP capability probe |
| 2 | Pairing request reaches PIN | `TvRemotePairing` reaches `pin_required` | `androidtvremote2` |
| 3 | PIN returns `secret_ack` | Native TV pairing completes | Automated against local TLS/protobuf server; physical TV still required |
| 4 | Remote channel connects | `TvRemoteConnection` on `6466` | Automated against local TLS/protobuf server; physical TV still required |
| 5 | `up/down/left/right/center/back` acknowledged | Android TV D-pad commands | Automated protobuf messages; visual TV navigation still required |
| 6 | Launch-app command acknowledged | TV foregrounds Loca V6 | Automated app-link protobuf; physical TV still required |
| 7 | Range torrent fixture served and fetched | Sender torrent server to display player | Automated at HTTP level |
| 8 | Display session created and validated | `/api/v1/display/session` contract | Automated |
| 9 | Play reports bytes and `playing` | Kiosk player reports real playback | Automated as protocol state; video rendering pending |
| 10 | Pause/play/seek/stop controls work | Display transport controls | Automated in simulator; real player pending |
| 11 | Expired session rejected | Session security and disconnect behavior | Automated |

This precursor is sufficient to catch endpoint, payload, ordering, session, and network regressions before committing. It is **not** sufficient to certify APK efficacy by itself: it does not execute Flutter rendering, Android MethodChannels, Android TV's TLS/protobuf implementation, `video_player`, permissions, lifecycle, or hardware D-pad behavior. The final confidence gate remains the existing APK build plus a real emulator/TV run.

## 7. Acceptance test

### Remote-control path

- Phone discovers the TV.
- TV displays a six-character PIN.
- Phone submits the PIN.
- TV returns `secret_ack`.
- Phone connects on `6466`.
- Button changes from **Scan** to **Install app** or **Launch app** only after the connection event.
- A wrong PIN returns a visible failure and leaves the button at **Scan**.

### Same-app streaming path

- TV launches the Loca V6 kiosk and advertises `_wowzee._tcp`.
- Phone discovers the kiosk without requiring Android TV Remote pairing.
- Phone creates a display session.
- Phone sends a reachable Range-capable `stream_url`.
- Kiosk reports actual playback state.
- Play/pause/stop and disconnect are reflected on both devices.
- A sender restart or expired session is reported as unavailable, never as successfully playing.

## 9. Local protocol run log - 2026-09-11 17:41

The first real two-terminal run completed the Android TV Remote v2 portion:

| Stage | Result | Evidence |
| --- | --- | --- |
| Dependency setup | Pass | `androidtvremote2 0.3.2`, `cryptography 50.0.1`, `protobuf 7.36.1` installed in `.venv`. |
| TLS pairing | Pass | Phone received the TV PIN `683456`; TV returned `secret_ack`. |
| Remote channel | Pass | Phone connected to `6466` using the persisted client certificate. |
| D-pad | Pass | `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT`, `DPAD_CENTER`, and `BACK` were received as protobuf messages. |
| App launch | Pass | TV received `market://launch?id=com.example.loca_v6`. |
| Display discovery | Pass | `GET /api/status` returned `DISPLAY BOT` on port `8440`. |
| Display session | Pass | `/api/v1/display/session` created session `YsAVUjyfbZeasCiY3OECeZK-`. |
| Stream command | Fixed after run | TV returned `WinError 10061` while fetching `192.168.100.252:18442`. |

### Streaming failure and fix

The phone advertised its LAN address for the torrent fixture but bound the fixture HTTP server to `127.0.0.1`. The TV therefore attempted a LAN connection to a port that was not listening and correctly returned HTTP `502`.

`refresh.bat` now launches the phone CLI with:

```text
--media-host 0.0.0.0 --media-advertised-host %LOCAL_IP%
```

The first flag makes the fixture reachable from the TV; the second keeps the URL usable by the remote device. Re-run the launcher to complete the streaming, control, and expired-session checks.

## 9.1 Local protocol run log - successful rerun - 2026-09-11 17:49-17:50

The corrected two-terminal run completed the entire local protocol precursor:

| Stage | Result | Evidence |
| --- | --- | --- |
| Dependency setup | Pass | `androidtvremote2 0.3.2`, `cryptography 50.0.1`, `protobuf 7.36.1` already installed. |
| TLS pairing | Pass | PIN `683456` accepted; TV returned `secret_ack`. |
| Remote connection | Pass | TLS/protobuf remote channel connected on `6466`. |
| D-pad navigation | Pass | `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT`, `DPAD_CENTER`, `BACK`. |
| App launch | Pass | TV received `market://launch?id=com.example.loca_v6`. |
| Display discovery | Pass | `/api/status` returned `DISPLAY BOT` on `8440`. |
| Display session | Pass | Session `h9ilvTUFGEsKeLyzA9YBg2ok` created. |
| Torrent serving | Pass | Phone served `2,293,760` bytes on the LAN fixture endpoint. |
| Range fetch | Pass | TV fetched `1,048,576` bytes with HTTP `206`. |
| Play/status | Pass | Display reported `playing` with the stream URL and byte count. |
| Controls | Pass | `pause`, `play`, `seek`, and `stop` all returned HTTP `200`. |
| Session expiry | Pass | Deleted session; subsequent status request returned HTTP `401` with `invalid_display_session`. |

**CLI precursor result: 31/31 checks passed.** This is the first complete local end-to-end run across the real Remote v2 TLS/protobuf protocol and the Loca V6 display streaming HTTP contract. Remaining APK risk is limited to Flutter/ Android integration, actual media rendering, permissions, lifecycle, and physical TV behavior.

## 9.2 APK UI component map and transitions

The tested APK path is primarily the second horizontal page of the wallet
interface: the **Streaming** page. The APK also seeds test media so the
download-to-display path can be exercised without waiting for a production
catalog item.

| UI component / page | APK surface | State represented | Transition after this update |
|---|---|---|---|
| Wallet page shell | `lib/page3.dart` `PageView` | Regular page and Streaming page | Swipe to page 2; entertainment transactions stay isolated from the Regular page. |
| Streaming wallet card | `WalletStatusCard` with streaming slot overrides | Downloading and Completed counts | Balance remains centered while side statistics become streaming-specific. |
| TV process button | `TvStage.label` / `_tvButtonAction()` | `Scan`, `Install app`, `Launch app` | Starts at **Scan**; becomes **Install app** after remote connection; becomes **Launch app** after the TV reports the package in foreground. |
| TV connect sheet | `showTvConnectFlow` / `_TvScanSheet` | Discovery and selected TV | Opens from **Scan**, shows discovered TVs and diagnostics, then blocks duplicate pairing taps while busy. |
| PIN dialog | `_askForCode()` in `tv_connect_flow.dart` | `pin_required` on `6467` | TV owns the native PIN; the phone mirrors the typed six-character code in a centered circle. Wrong PIN returns a visible failure. |
| Pairing events | `TvRemoteService.pairingEvents` | TLS, options, configuration, PIN, secret, paired, failure | `secret_ack` closes pairing and starts the `6466` connection. |
| Install action | `TvStage.act()` -> `openUrl()` | Reachable `/share` URL | Sends `http://<phone-ip>:8440/share` to the TV browser, never `localhost`. |
| Launch action | `TvStage.act()` -> `launchApp()` | App-link launch | Sends `market://launch?id=com.example.loca_v6`, matching `androidtvremote2`. |
| Trackpad | `TvTrackpad` replacing the Streaming page card slot | D-pad, center, Back, Home | When connected, it replaces the `WalletStatusCard` at the exact 160px card dimensions and spacing; it no longer appears below the action area. Touch sends the same key values validated by the CLI. |
| Streaming transaction list | `_buildFilteredTransactionList(entTxns)` | ENT movies and TV shows | Shows seeded/test or real content; cards reflect download state and available actions. |
| Test media seed | `kTestMovieName` / `_seedTestMovieDownload()` | Big Buck Bunny test torrent | Creates a stable test transaction/download record for the completed-file stream path. |
| Download action | `_remoteState()` / `TorrentDownloadService` | Start -> Downloading -> Completed | Only a completed file exposes the remote playback action. |
| Remote playback action | `_streamToDisplay()` -> `DisplayStreamingService` | Session -> play -> status | Creates `/display/session`, sends a LAN Range URL to `/display/play`, and waits for real status. |
| Display session owner | `DisplayStreamingService` | Target host, `session_id`, errors, expiry | Owns session creation, play, status, control, and close; page code no longer uses legacy `8441` transport routes. |
| Display kiosk shell | `DisplayKiosk` | Scanning, connected, media loaded, playing, error | TV starts with a rotating stage ring, then advances to the video surface after a valid play command. |
| Kiosk player | `VideoPlayerController` + `PlaybackCacheService` | Range fetch, buffering, playhead, playback | Fetches the phone-hosted torrent URL into bounded cache, initializes the player, and reports actual state. |
| Kiosk transport | `DisplayCommandBus` -> `_handleTransport()` | Play, pause, seek, stop | Phone commands update the player and status; Stop disposes player/cache and returns to connected presentation. |
| Playback HUD | `DisplayKiosk._buildVideoSurface()` | Title and watched/buffered ranges | Video becomes the primary TV surface with title and progress ring retained. |
| Error state | `DisplayCommandBus.statusSnapshot()` plus phone SnackBar | Invalid session, unreachable URL, player error | UI reports rejection/error instead of treating HTTP acceptance as playback success. |

### UI transition sequence

1. **Open Streaming:** swipe from Regular to page 2. The wallet card keeps its
  balance but replaces side slots with Downloading and Completed counts.
2. **Scan:** the button reads **Scan**. Tap opens the dark TV sheet with live
  discovery/probe diagnostics.
3. **Pair:** selecting a TV starts the `6467` handshake. The TV shows its PIN;
  the phone's circular control mirrors input. `secret_ack` closes the sheet and
  the phone connects on `6466`.
4. **Install:** the button becomes **Install app** and sends the phone's
  reachable `/share` URL to the TV browser.
5. **Launch:** after the TV reports Loca V6 in foreground, the button becomes
  **Launch app**. While the remote connection is active, the Streaming page
  replaces the wallet status card with the same-sized orange touchpad; the
  touch surface becomes the primary card interaction.
6. **Prepare media:** the list shows seeded Big Buck Bunny or a real ENT item;
  download state moves from Downloading to Completed.
7. **Play on display:** the completed card action creates a display session,
  sends a reachable `stream_url`, and the kiosk fetches the first Range chunk.
8. **Playing:** the kiosk ring advances to the video surface; the phone waits
  for `media loaded` or `playing` before showing success.
9. **Control:** pause, play, seek, and stop update the TV player and status.
10. **End:** closing the display session clears identity; later status/control
   calls receive `invalid_display_session` instead of a false connected state.

### Trackpad touch-to-D-pad mapping

`TvTrackpad` is a gesture-to-command adapter, not a coordinate protocol:

| Touch gesture | Remote command |
|---|---|
| Horizontal drag right/left past threshold | `DPAD_RIGHT` / `DPAD_LEFT` |
| Vertical drag down/up past threshold | `DPAD_DOWN` / `DPAD_UP` |
| Single tap | `DPAD_CENTER` |
| Double tap | `BACK` |
| Long press | `HOME` |

The widget accumulates drag distance and emits at most one directional key per
threshold crossing. It sends commands through `TvRemoteService.sendKey()`,
which reaches the Kotlin `TvRemoteConnection` and the same protobuf key
messages validated by the local CLI.

### APK alignment after the 31/31 run

The Android implementation was checked against the passing CLI contract:

- `TvRemotePairing` uses the same `polo.proto` sequence, certificate-bound PIN digest, `secret_ack`, and port `6467`.
- `TvRemoteConnection` uses the same `remotemessage.proto` framing, feature value `622`, port `6466`, D-pad key values, and keepalive handling.
- Bare app IDs now match `androidtvremote2`: Kotlin sends `market://launch?id=<package>` while HTTP URLs and deep links pass unchanged.
- `DisplayStreamingService` uses the same session, play, status, control, and expiry contract validated by the CLI's `31/31` run.

The remaining validation is on-device: actual APK rendering/player output, Android lifecycle and permissions, and visual foregrounding on physical TV hardware. No protocol mismatch remains between the CLI reference and Kotlin remote implementation for the tested stages.

## 10. Known boundaries

- Android TV Remote pairing is vendor/protocol dependent and requires a real TV test; same-app installation alone cannot validate it.
- `/share-session` is currently in-memory and session-local.
- The sender must remain reachable while the display consumes the stream.
- The current wake endpoint is still an MVP stub and is outside the first streaming-service milestone.