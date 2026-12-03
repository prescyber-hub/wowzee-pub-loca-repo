# Mechanism: androidtvremote2 on BOTH apps — symmetric client + server

**Date:** 2026-09-14
**Status:** Design agreed; code partially landed
**Continues:** `sprint_burst_20260914_display_pairing_streaming_continuation.md`

## 1. The mechanism we are matching

The same Loca V6 APK runs on **both** the smartphone and the TV. Today that is
only half true for Android TV Remote v2:

| Role | Smartphone APK | TV APK | Reference server |
| --- | --- | --- | --- |
| Remote v2 **client** (pair 6467, control 6466) | ✅ `TvRemotePairing`, `TvRemoteConnection`, `TvRemoteCert`, `TvRemoteDiscovery` | ✅ same code (a TV can drive a phone that is advertising) | `androidtvremote2` pip package |
| Remote v2 **server** (pair 6467, control 6466) | ⬜ not in APK | ⬜ not in APK | ✅ `android_tv_cli/cli_tv_simulator.py` (`pairing_server`, `remote_server`) |
| Kiosk / display (HTTP 8440 + `_wowzee._tcp`) | ⬜ (available as sender only) | ✅ `micro-server.dart`, `TvRemoteAdvertiser`, `DisplayKiosk`, `DeviceRole.isDisplayBot()` → `BOT_DISPLAY_MODE` | ✅ CLI display HTTP service |

The missing half is the **server**: `cli_tv_simulator.py` proves the exact
mechanism the TV must run — TLS + length-delimited `polo.proto` on 6467
(`pairing_server`) and `remotemessage.proto` on 6466 (`remote_server`), with the
client certificate stored from the pairing secret as the TV's only trust anchor.

"Same library on both apps" therefore means: **one APK, two roles, both halves**.
The phone runs the client half; the TV runs the server half; both devices still
carry the same code and either device can switch roles on a second LAN, so the
mechanism is symmetric — the TV can remote-control the phone's display exactly
as the phone remote-controls the TV.
## 2. Contract (unchanged, shared by both halves)

| Port | Purpose | Wire | Owner |
| --- | --- | --- | --- |
| 6467 | Pairing / PIN | TLS + len-delimited `PoloProto.OuterMessage` | server (TV) |
| 6466 | Remote control / D-pad / launch / pings | TLS + len-delimited `RemoteProto.RemoteMessage` | server (TV) |
| 8440 | Display session / play / status / control / share | HTTP JSON + Range GET | TV kiosk micro-server |
| 8441 | legacy broadcast (being retired) | UDP | both |
| `_androidtvremote2._tcp` | Remote v2 advertisement | mDNS | TV server |
| `_wowzee._tcp` | kiosk advertisement | mDNS | TV app |

Pairing math (both sides implement identically):

```text
PIN displayed       = checksum + last4 of native PIN, checksum = SHA256(cN,cE,sN,sE,pin[2:])[0]
client side sends   = SHA256(cN,cE,sN,sE,pin[2:])   as PoloProto.Secret
server verifies     = live digest of client cert + server cert + PIN
server stores       = the client X509 from the TLS session → trust anchor for 6466
```

## 3. Master flowchart

```mermaid
flowchart LR
  subgraph SRV["TV — Loca V6 in BOT_DISPLAY_MODE (kiosk + androidtvremote2 SERVER)"]
    direction TB
    R0[DeviceRole.isDisplayBot → kiosk only] --> R1["Start TvRemoteServerHost<br/>6467 polo server + 6466 remote server"]
    R1 --> R2[Advertise _androidtvremote2._tcp + _wowzee._tcp:8440]
    R2 --> R3[Pairing accept on 6467: request→ack→options→config→PIN]
    R3 --> R4[Client cert stored → 6466 trust]
    R4 --> R5["6466 remote loop: configure 622 / set_active 622 / start<br/>key inject, app link launch, pings, volume"]
    R5 --> R6[Display HTTP 8440: session/play/status/control + Range]
    R6 --> R7[ExoPlayer/ACTION_VIEW on stream_url]
  end

  subgraph CLI["Smartphone — Loca V6 (STANDARD, androidtvremote2 CLIENT)"]
    direction TB
    P0[DeviceRole → STANDARD: full UI] --> P1[Browse _androidtvremote2/_wowzee + TvProbeService IP fallback]
    P1 --> P2[Choose TV or By-IP]
    P2 -->|discovered host| P3[TvRemotePairing 6467: request→options→config→PIN circle]
    P3 --> P4[Submit code → secret_ack]
    P4 --> P5[TvRemoteConnection 6466: configure→set_active→pings]
    P5 --> P6[TvStage: Scan→Install app→Launch app]
    P6 --> P7[Install: TV browser ← http://phone:8440/share]
    P7 --> P8[After TV app reports foreground → Launch]
    P8 --> P9[DisplayStreamService: session+stream_url on 8440]
    P9 --> P10[Control: play/pause/seek/stop over 8440]
  end

  SRV <==>|mDNS / TLS 6467 / TLS 6466 / HTTP 8440| CLI

  subgraph MIRROR["Mirror path (same APK, roles swapped on a second LAN)"]
    direction TB
    M1[TV runs client half → pairs a phone-display]
    M2[Phone runs server half → 6467/6466 + _wowzee advert]
    M1 <--> M2
  end
```
## 4. Detailed lifecycle — phone→TV (the primary path)

```mermaid
sequenceDiagram
  participant P as Phone (client half)
  participant TV as TV (server half)
  Note over P,TV: Discovery
  TV-->>P: mDNS _androidtvremote2._tcp / _wowzee._tcp
  P->>P: TvProbeService sweep merges Nsd hosts
  Note over P,TV: Pairing 6467 (TLS, client cert)
  P->>TV: pairing_request
  TV-->>P: pairing_request_ack
  P->>TV: options (hex, 6 chars)
  TV-->>P: options (input/output hex 6)
  P->>TV: configuration
  TV-->>P: configuration_ack + shows PIN
  P->>TV: secret (PIN digest of both certs)
  TV-->>P: secret_ack (cert stored)
  Note over P,TV: Remote 6466 (TLS, cert-authenticated)
  TV-->>P: remote_configure code1=622
  P-->>TV: remote_configure
  TV-->>P: remote_set_active 622
  P->>TV: D-pad / launch commands / ping replies
  Note over P,TV: Bootstrap + Stream 8440
  P->>TV: browser ← http://phone:8440/share (Install)
  TV-->>P: current_app = loca_v6 → Launch
  P->>TV: POST /api/v1/display/session
  P->>TV: GET stream_url (Range) → TV player
  P->>TV: POST /api/v1/display/control play/pause/seek/stop
  TV-->>P: real player status (media loaded / playing / paused)
  P->>TV: DELETE /api/v1/display/session (end)
```

## 5. Backlog coverage — every item in this section

| Backlog item | Status | Flow nodes |
| --- | --- | --- |
| **New — same library both apps** (`TvRemoteServerHost` Kotlin port of `cli_tv_simulator.pairing_server`/`remote_server`, role-switch support) | ⬜ planned | §1-4, MIRROR |
| 0911-P2 structured native pairing failures | ✅ done | P3-P4 |
| 0911-P3 PIN exchange contract (hex, 6-char, checksum+last4) | ✅ verified real TV 9/9 | P3→P4, R3-R4 |
| 0911-P4 connection ownership explicit (only `TvRemoteService`) | 🟡 85% | P5-P6 |
| 0911-P5 phone PIN circle → secret_ack → install | 🟡 APK retest pending | P3-P7 |
| 0911-P6 same-app shortcut stays app-level (no forced pairing to play) | ✅ design kept | §4 share path |
| 0911 §7 Detect wake endpoint: foreground takeover (MVP stub) | 🟡 stub | R6-R7 |
| 0914 carry: physical two-device streaming verification + legacy 8441 removal | 🟡 blocked on TV app install | P9-P10, R6 |
| 0914 carry: sender URL construction + player ownership fully in service | 🟡 85% | P9-P10 |
| 0914 carry: `/share-session` in-memory, session-local; sender must stay reachable | 🟡 by design | P7, R6 |
| 0914 carry: `DisplayStreamingService` owns session/play/status/control | 🟡 85% | P9-P10, R6 |
| `product_backlog.md #4` Streaming 3-page swipe hosts this flow | ✅ shipped | P6-P10 host page |
| `product_backlog.md #2` Back/Process container language for Streaming controls | ⬜ planned | P10 control UX |

Out of section scope (not covered): backlog `#1` wallet-offline, `#3` garage
mode data fixtures.

## 6. Incremental landing order

1. **`TvRemoteServerHost`** — Kotlin server for 6467+6466 (port of
   `pairing_server`/`remote_server`, reusing `polo.proto`/`remotemessage.proto`
   and `TvRemoteCert`-style cert plumbing), gated to `BOT_DISPLAY_MODE`.
2. **Advertise both service types** from the TV APK
   (`_androidtvremote2._tcp` + `_wowzee._tcp`).
3. **Mirror client** — let the TV use `TvRemotePairing`/`TvRemoteConnection`
   against a phone-advertised display once the phone hosts (reuse of existing
   classes, no new protocol).
4. Re-run the **31/31 CLI pair** but pointed at `TvRemoteServerHost` via a new
   phone-CLI flag, then the **real-TV physical two-device test** (install → kiosk
   → phone discovers both `_androidtvremote2` + `_wowzee`).
5. Retire legacy `8441` paths only after both-device verification.

## 7. Validation gates

- `python cli_phone_simulator.py --tv-host <TV-APK-IP> --force-pair` → 9/9 PASS
  against the **TV APK server**, not the Python CLI.
- APK phone → TV APK pair shows the status line (TLS → request → options →
  config → PIN → secret_ack → 6466 connected), then button = **Install app**.
- After install + kiosk: `_wowzee._tcp` browse finds the TV, `8440` session +
  Range playback works, and control reports real player state (no false playing).