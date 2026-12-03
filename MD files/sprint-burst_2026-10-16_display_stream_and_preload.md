# Sprint — 2026-10-16 — Display stream, remote CTA, phone-strict preload

## Shipped today (code)

| Commit theme | Notes |
|--------------|--------|
| Remote Read timed out flap | Soft-timeout on TV remote server; hide overlays while video plays |
| Phone Play/Pause local routing | Local mpv vs display bus |
| Prebuffer / warmup | Open with play so Range fills; moving % UI |
| Hotspot hold | Longer network-timeout, reconnect, demux cache; non-sticky snacks |
| Launch / Play feedback | Immediate snacks; Launch retry on SEND |
| **Enable Wowzee Remote after pair** | CTA + banner copy as soon as `paired` / `connected` if a11y off |

## Product constraints (locked)

1. **Phone-strict media origin** — All title bytes to the display come **from the phone only**. No public swarm, no CDN, no internet fetch of the movie on the TV.
2. **Hotspot is first-class** — Often cleaner than busy home Wi‑Fi (less foreign traffic). Same protocol on both; phone remains origin.
3. **Cast-like UX, custom stack** — Not Google Cast SDK; HTTP session + kiosk player (and later phone→TV download).

## Architecture direction (next build)

### A. Live Range (current)

Phone `:8440` Range → mpv on TV. Good for quick start; still network-bound for the whole title.

### B. Phone-strict preload then local play (planned)

```
Play on display
  → TV downloads FROM PHONE ONLY (HTTP Range into TV file, or phone-only seed)
  → UI: loading 0–threshold (e.g. ~30% or N MB / N seconds) — no pause/seek yet
  → threshold met → play local file on TV
  → phone shows transport controls
  → optional: keep fetching remainder FROM PHONE in background
```

- Intelligent fetch = sequential bytes **from the phone**, not other peers.
- Fallback: live Range if TV cannot allocate storage / engine unavailable.

### C. Remote layers (do not conflate)

| Layer | Purpose |
|-------|---------|
| Pair / 6466 connected | Protocol link |
| **Wowzee Remote (a11y)** | Trackpad / injected keys |
| Display HTTP session | **Play on display** media + pause over HTTP |

Play on display does **not** require a11y. Trackpad does.

## UX rules

- After PIN success → if a11y off: **Enable Wowzee Remote** immediately (banner + button).
- Do not claim “keys are live” until a11y is on; prefer “enable for trackpad / Play on display works now”.
- Cast feedback: always visible snack on Launch and Play on display.

## Test notes (BUILD ~322)

- Progressive improvement on cast; slow A/V still possible on heavy titles + phone origin.
- Remote connected while Enable CTA still shown → addressed by post-pair CTA + copy.
- Next: implement **B** (phone-strict download-to-TV threshold) for seamless long play.

## Backlog

- [ ] TV-side download from phone only to threshold, then local play
- [ ] Phone UI: no transport morph until threshold
- [ ] Disk cleanup policy on TV after stop
- [ ] Soft-confirm cast only when real stage reported (done in part)

## Implemented — phone-strict preload (this commit)

- `PlaybackCacheService.start(..., readyFraction: 0.30, readyMinBytes: 30MB, onProgress)`
  - Sequential HTTP **Range from phone URL only** into TV segment cache
  - Returns when ~30% (min 30 MB) contiguous from start is on device
  - Background fetch-ahead continues **from the same phone URL**
- Kiosk `_playExternal` uses cache → `localStreamUrl` (loopback :8441); falls back to direct phone URL if probe fails
- UI: “Loading from phone N%” on TV and phone until playing stage

### Still backlog
- [ ] Disk cleanup policy after stop
- [ ] Explicit “controls only after threshold” morph gate on phone (status already buffering)
