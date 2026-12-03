# Sprint Burst — 2026-09-30 day rollup (loca_v6)

**Date:** 2026-09-30  
**Author:** Grok  
**Status:** Landed on `main` (through `5281bc9`)  
**Related files:**  
- `sprint-burst_2026-09-30_loca_v6_auth.md` (AUTH detail)  
- `sprint-burst_2026-09-30_cleanup_bluetooth.md` (BT removal detail)  
- `sprint_burst_20260914_display_pairing_streaming_continuation.md` (stream continuity + 09-30 note)

---

## 1. AUTH (Supabase anonymous)

| Task | Status | Notes |
|------|--------|--------|
| `AuthService` + `supabase_flutter` | ✅ | `device_id` = `wallet_id` = UUID |
| Package project URL + publishable key | ✅ | defaults in `AuthService`; no service_role |
| Wire `main` + `DeviceRegistrationService` | ✅ | stop `device_${timestamp}` |
| e2 catalog/outbox | ⏸ | still paused (B4/B5) |

**Commits:** `5748913`, `87fc4a9`

---

## 2. Offline persistence (catalog + wallet)

| Task | Status | Notes |
|------|--------|--------|
| Cache-first items when tunnel down | ✅ | no doomed HTTP before disk |
| Full multi-page `/items` fetch | ✅ | offline keeps full category, not 2 UI pages |
| Sibling prewarm + 45s live revalidate | ✅ | content-hash → UI refresh |
| Wallet local seed on init / refresh fail | ✅ | balance + txns from SQLite |
| Page3 local-first txns | ✅ | backend merge when online |
| Wallet/page3 poll 12s | ✅ | page3 prefers in-memory wallet txns |

**Commits:** `432e45e`, `e9509c7`

---

## 3. Cleanup — Bluetooth + orphan pages

| Task | Status | Notes |
|------|--------|--------|
| Remove `flutter_reactive_ble`, `bt-server` | ✅ | |
| Delete page2/4/5/12, session_page, checkout_page3 | ✅ | no live navigators |
| BT assets + activation Bluetooth keys | ✅ | |

**Commit:** `da91f73` · detail: `sprint-burst_2026-09-30_cleanup_bluetooth.md`

---

## 4. Display kiosk + stream controls

| Task | Status | Notes |
|------|--------|--------|
| media_kit fullscreen on kiosk | ✅ | leave logo stuck-screen; fallback direct URL |
| Orange connected dot inset | ✅ | right/bottom 52 |
| Play on display → vertical Pause / Stop | ✅ | purchase row only |
| Install stuck after select (Linux) | ✅ | `displayHost` ⇒ app known → Launch |
| Session clear on status loss | ✅ | 2× failed status |
| Surface-pad Lock ↔ Unlock (remote only) | ✅ | Launch if kiosk background |
| Stream lock (pad / session) | ✅ | no swipe/back to wallet while locked |

**Commits:** `5ead61e`, `05f2d25`, `bda58c9`, `79e5676`, `321c5ba`

**Linux note:** remote plugin is Android-only (Kotlin ATV Remote). Desktop remains stream-first (HTTP kiosk). Full pad/pair/Launch needs Android sender.

---

## 5. Wallet / Streaming card UI

| Task | Status | Notes |
|------|--------|--------|
| Card height ~160 | ✅ | matched reference |
| Active/Inactive top-right | ✅ | |
| Connected trackpad gradient surface | ✅ | same frame as wallet card |

**Commit:** `fb9986c`

---

## 6. Process (reload) — paste, not inbox scan

| Task | Status | Notes |
|------|--------|--------|
| Revoke SMS inbox scan on Process | ✅ | |
| Paste M-Pesa body (clipboard / field) | ✅ | |
| Validate before backend | ✅ | ref, min KSH, receivership in body |
| Then `POST /api/reactivate/request` | ✅ | |

**Commit:** `5281bc9`  
**Parser:** `PaymentParser` in `store.dart` (`^REF Confirmed`, `Ksh…`, optional date).

---

## 7. Still open / next

- [ ] AUTH verify on device (anonymous UUID restore + refresh)
- [ ] e2 / IDrive availability backlog (B0–B6) — chainz2 sprint if present
- [ ] Android physical: pair → Launch → stream; pad Lock/Unlock
- [ ] Linux: stream-only path regression after Install/Launch fix
- [ ] Admin verify path still SMS-scan (unchanged); align to paste if desired

---

## 8. Commit index (2026-09-30 work on main)

```
5281bc9 feat(wallet): Process reload uses paste + local validation
fb9986c fix(ui): restore wallet/stream card height and Active top-right
321c5ba feat(stream): surface-pad Lock/Unlock and background Launch
79e5676 fix(stream): unstick Install morph, lock Streaming on display/pad
bda58c9 feat(stream): morph Play-on-display into vertical pause/play + stop
05f2d25 fix(display): inset orange connected indicator further inside frame
5ead61e feat(display): media_kit fullscreen playback on kiosk
da91f73 chore: remove Bluetooth stack and orphaned pages
e9509c7 feat(offline): full-category catalog cache and live wallet/catalog polls
432e45e fix(offline): cache-first catalog and local-first wallet txns
87fc4a9 feat(auth): package Supabase project URL and publishable key
5748913 feat(auth): Supabase anonymous UUID as device_id/wallet_id
```

### 2026-10-01 — APK B4/B5 availability path + status UX

- `E2AvailabilityService`: GET catalog/category + client_device.json; PUT outbox payment/txn.
- `AppConfig.e2AvailabilityEnabled` + `e2PublicBase` → `https://s3.us-west-4.idrivee2.com/wowzee-bot`.
- `ConnectionService`: green / Active when e2 catalog probe succeeds (fallback chainz2 `/connection-status`).
- `ItemsCacheService` prefers e2 category JSON; `Wallet.refreshWallet` prefers e2 profile tokens; Process + purchaseItem PUT outbox first.

### 2026-10-01 — CI: APK → e2 + dashboard

`flutter-apk-build.yml` on `main`:
1. Build universal + x86_64 APKs, GitHub Release (unchanged).
2. **PUT** to IDrive e2 `catalog/apps/build-{n}.apk` + `catalog/apps/latest.apk` (public under catalog/*).
3. **POST** `/admin/upload-apk` so the build appears in dashboard App Updates (credentials via secrets, not hardcoded).

Repo secrets: `E2_ENDPOINT`, `E2_ACCESS_KEY`, `E2_SECRET`, `E2_BUCKET`, `E2_REGION`, optional `E2_PUBLIC_BASE`; `CHAINZ_BACKEND`, `CHAINZ_ADMIN_USER`, `CHAINZ_ADMIN_PASS`.
