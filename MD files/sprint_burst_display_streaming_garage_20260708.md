# Sprint Burst: Display / Streaming Two-Device Test (Garage Mode)
**Date:** 2026-07-08
**Status:** 🟡 In progress — §4 (Setup row) implemented and pushed
(`9aa1db6`); §5 UX pairing flow documented below. Stage E streaming
assertion still deferred/undecided.

---

## 1. Goal

In garage mode, validate the streaming path across **two physical
devices**, where the first-person (sender) device *generates* the display
installation on a secondary device using the already-implemented `/share`
flow — no cloud, no backend, hotspot-only network.

The secondary device acts as a stand-in "testing display" clone of the
app. None of the unbuilt Display Bot machinery (kiosk UI, wake/replace,
`/api/v1/display/*` endpoints, filtered discovery — see
`sprint_burst_torrent_20260521.md`'s phase table) is required for this
sprint; the point is to exercise what's real today, end to end, on a real
two-device network.

## 2. Test scenario (repeatable, staged, with per-stage success criteria)

**Stage A — Sender setup**
- Sender device: garage mode active (`AppConfig.MODE = 'garage'`),
  hotspot ON, app running (microserver up on :8440).
- ✅ Pass: `http://localhost:8440/` dashboard reachable on the sender
  itself.

**Stage B — Secondary joins the network**
- Secondary device joins the sender's hotspot.
- ✅ Pass: secondary's browser can load `http://<sender-ip>:8440/share`.
- ❌ Fail here → network-layer problem (hotspot isolation, wrong IP),
  not an app problem.

**Stage C — Share handshake ("generate the display installation")**
- Secondary walks the real `/share` handshake:
  `waiting → preparing → ready → permitted` (`_shareSession` state
  machine in `micro-server.dart`), downloads and installs the APK.
- ✅ Pass: APK installed and launches on the secondary.
- This stage is what this sprint means by the sender *generating* the
  display installation.

**Stage D — Pairing confirmation (drives the Setup row, §4)**
- On the sender, the Streaming page's new **Setup** row reflects whether
  a share handshake has completed this session.
- ✅ Pass: Setup row shows paired/complete after Stage C; shows
  not-paired before it.

**Stage E — Streaming assertion**
- Deferred. Options (a) browser-pull via `/api/v1/torrents/{id}/download`,
  (b) app-to-app discovery + pull, (c) sender push — recorded in the
  discussion, decision pending. This sprint doc ends at Stage D.

## 3. Real vs. simulated ledger (the honesty ledger)

**Real, exercised by this sprint:**
- `/share` handshake state machine (`_shareSession`:
  waiting/preparing/ready/permitted/error) — fully implemented.
- Hotspot networking between two physical devices.
- Microserver dashboard + APK serving.
- UDP broadcast including `bot_mode` field (exists; nothing filters on it
  yet — not asserted by this sprint, just present).

**Simulated / absent — explicitly OUT of scope:**
- Kiosk/Display UI (beige + black/orange screen + stage bar) — unbuilt.
- Wake / force-replace behavior — unbuilt.
- `/api/v1/display/*` receiver endpoints (`/ready`, `/play`, `/status`,
  `/stop`) — unbuilt.
- Filtered "Display Bots only" discovery — unbuilt.
- These stay specced in `sprint_burst_torrent_20260521.md`; this sprint
  does not re-spec or partially build them.

**Definition adopted for this sprint:** "**paired**" = *completed the
`/share` handshake with this device this session*. This is a deliberate
proxy — it honestly signals "a second device is present, connected, and
provisioned," but says nothing about real Display Bot pairing semantics
(auth, session lifecycle, capability exchange), none of which exist yet.

## 4. The Setup row (Streaming page, garage mode)

**Decision: row 0 — prepended, not replacing Download.** Streaming's
garage list becomes 4 items: **Setup → Download → Downloading → Play**.
Rationale: Setup is a gate/precondition (is there a display to stream
to?), not a download-lifecycle state; folding it into the 3-state
lifecycle would muddy what that list demonstrates.

**Row spec:**
- Rendered with the same purchase-card + Action Area components as the
  other three (same design language, no bespoke chrome).
- **State source:** unlike the other 3 garage ENT rows (which are static
  by design and bypass all real services), Setup reads a *real* signal —
  the microserver's `_shareSession` status. This is a deliberate,
  documented exception to garage mode's "static only" principle: the
  share subsystem is precisely what's under test, and it's independent
  of the wallet/torrent backends garage mode isolates from.
- **Two visual states:**
  - *Not paired* (no completed handshake this session): label along the
    lines of "Setup — waiting for display", Action Area button opens the
    share/pairing info (e.g. shows the `/share` URL + sender IP so the
    tester knows what to type on the secondary device).
  - *Paired* (`_shareSession.status` reached `ready`/`permitted`):
    label along the lines of "Display connected", checkmark affordance;
    action button becomes secondary (e.g. re-show connection info).
- **Placement:** Streaming page only. Regular page unaffected.
- **Counts:** the Streaming card's Downloading/Completed stat slots are
  unaffected by the Setup row (it is not a download).

**Open items intentionally carried, not resolved here:**
- Stage E streaming assertion choice (a/b/c above).
- Whether Setup's "paired" state should eventually survive app restarts
  (currently `_shareSession` is in-memory on the sender).
- The 20260521 open questions that remain relevant when real pairing
  gets built: auth-before-push, receive-only vs dual-role display.

## 5. The complete pairing flow — UX language (as implemented, `9aa1db6`)

This is the moment-by-moment experience across both devices. Written from
the tester's point of view; component/implementation names in parentheses
only where the mapping matters.

### Sender device (garage mode)

**Moment 1 — Landing on Streaming.**
The tester opens the wallet screen and swipes right-to-left once. The
dots above the card slide to position 2, the card's side stats read
"1 Downloading / 1 Completed", and the list shows four cards. The first
card is **Display Setup** — same thumbnail-card shape as everything else,
"0 ST" amount pill, and below it the full-width split Action Area: the
small info segment on the left, and the primary segment reading
**"Setup"** with a cast icon (`Icons.cast`). Nothing about it looks
broken or placeholder — it reads as "there's a step to do here."

**Moment 2 — Tapping Setup (unpaired).**
A bottom sheet slides up titled **"Set up a display"**, with four plain
numbered steps:
1. Turn on this device's hotspot
2. Connect the display device to the hotspot
3. On the display device's browser, open: → followed by the sender's
   **actual reachable URL** in bold orange, e.g.
   `http://192.168.43.1:8440/share` — selectable text, so it can be
   long-pressed and copied. (Resolved live from the device's non-loopback
   IPv4; never shows `localhost`, which would be untypeable-useless on
   the other device.)
4. Follow the share flow to install the app

The tester dismisses the sheet whenever; nothing is modal-blocking.

**Moment 3 — Waiting.**
No spinner, no blocking state. The Setup row just sits in its "Setup"
state. Behind the scenes the app quietly asks the local microserver
"has anyone completed the handshake?" every 3 seconds
(`GET /share-session`, the same endpoint the share page's own JS polls —
one source of truth, two consumers).

**Moment 4 — The flip.**
Within ~3 seconds of the secondary device completing its handshake, the
Setup row's primary segment changes — label to **"Connected ✓"**, icon to
`Icons.cast_connected`. No toast, no navigation, no interruption: the row
itself is the status display. A tester glancing at the phone after
setting up the TV sees the confirmation exactly where they initiated the
action.

**Moment 5 — Tapping Connected.**
Same bottom sheet, now titled **"Display connected"**, stating that a
device completed the share handshake — including **which IP** it came
from (e.g. "from 192.168.43.147") — and that it can now act as the
testing display for streaming. Re-tappable any time to re-confirm.

### Secondary device (the "testing display")

Its entire experience is the **existing** share flow, unchanged by this
sprint: join the hotspot → type the URL from the sender's sheet → the
share page walks its own visible stages (waiting → preparing → ready) →
download button → install APK → launch. Nothing on the secondary device
knows or shows anything about "pairing" — from its side this is just an
app install. The pairing *concept* lives entirely on the sender's Setup
row.

### Transitions & edge cases (as implemented)

| Situation | What the tester sees |
|---|---|
| Microserver not up yet / poll times out | Setup row stays in its last state, silently retries next tick. No error surfaced — not the tester's problem to handle. |
| Handshake reaches `ready` but APK never downloaded | Row still flips to Connected — "paired" is defined as ready/permitted, per §3's proxy definition. Known looseness, acceptable for this sprint. |
| Share session reset (`/share-session` POST action=reset) or app restart on sender | Row reverts to "Setup" within one poll tick — `_shareSession` is in-memory, per the open item in §4. |
| Second device pairs while tester is on Regular/Tracking page | Nothing visible until they swipe to Streaming; the flip already happened silently. No cross-page notification (deliberate: minimal, per the dots-not-labels philosophy). |
| Multiple devices walk the handshake | Last one wins — `_shareSession` is a single slot. Sheet shows the most recent client IP. Multi-display is 20260521 territory, out of scope. |

### What this flow deliberately does NOT do (yet)
- No pairing confirmation on the secondary device's side.
- No auth/PIN before a device can "pair" — anyone on the hotspot who
  completes the handshake counts (carried open question).
- No push-to-display from any Play button — Setup gates nothing yet; it
  reports. Making Play actually route to a paired display is Stage E
  territory.
