# Sprint — 2026-10-16 — Remote drop + display stream (BUILD 316 observations)

## Observations
- TV flaps: `Remote connected ✓` → `Remote dropped after connecting / Read timed out`
- Red remote banner persists over playing video
- Bottom-right `req … torrent` / `sw-decode` clutter
- Phone: `TimeoutException after 0:00:10 … Future not completed` on Play on display

## Fixes
1. **TvRemoteServerHost** — treat IOException "Read timed out" as soft soTimeout (not disconnect); longer ping window
2. **display_kiosk** — hide remote stage banner while `_hasVideo`; hide corner diag while playing; clear error on successful open; A/V + resume seek
3. **display play** — 25s timeout; shared bookmark start position; keep session for control

## Prebuffer 30 MB (follow-up)

- Kiosk opens stream paused, fills ~30 MB (or 20s demux buffer / 45s max), reports `buffering` + `buffer_pct`, then plays.
- TV: "Loading media N%" + progress on logo screen.
- Phone: orange loading layer on transport stack during cast; poll up to 50s.
