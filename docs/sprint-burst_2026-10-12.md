# Sprint burst — 2026-10-12

> Superseded for the next test cycle by [sprint-burst_2026-10-14.md](sprint-burst_2026-10-14.md). This file stays as the 10-12 log.

Chronological log of loca_v6 + related chainz2 work. Append on each product push so CI/test stays aligned with HEAD.

---

## HEAD (this log)

| Field | Value |
|-------|--------|
| **Branch** | `main` |
| **HEAD** | `39ae38c` — define `_setKeepScreenOn` (build fix) |
| **Prior product** | `0db0ca0` fullscreen landscape · `c532284` playback chrome / Tw / flicker |

---

## Commit timeline (today)

| Commit | Summary |
|--------|---------|
| `c4384ca` | Wallet: e2 profile first; kill 1000 ST fallback |
| `caa3740` | Local Play replaces 160px card; display controls; Scan stub |
| `a5ca17b` | Robust system PiP |
| `1ff8326` / `ad30e48` / `951a482` | CI: libtorrent prebuilts + valid workflow YAML |
| `d446b6e` | Indicators refresh; surface anonymous-disabled |
| `1ef0391` | Card video fit; stable txn list after credit |
| `4e4efaf` | PiP shows **only** video, not whole app chrome |
| `8cf7220` | Landing balance from wallet; dedupe credits; header layout |
| `7cfa6b6` | Local Play card = wallet frame (margin 16 / h 160 / r 16, cover) |
| `c532284` | Playback chrome on card; keep-awake; **Tw** label; less flicker; top padding |
| `0db0ca0` | Fullscreen defaults to **landscape** |
| `39ae38c` | **Build fix:** define `_setKeepScreenOn` on `_Page3State` |

---

## Product state (what next green APK should do)

### Stream / Play
- **Play** → video in **same 160px** card as wallet/trackpad (margin 16, radius 16, `BoxFit.cover`)
- Overlay on card: **−10s · play/pause · +10s**
- Morph row: Pause, fullscreen, seek, Stop (Record stub)
- **Fullscreen** → lock **landscape**, immersive UI, exit restores orientation
- **Keep screen on** while local stream plays (`FLAG_KEEP_SCREEN_ON` via `loca_v6/pip`)
- **PiP**: only video surface (no tables); sticky prefer-PiP on leave; page-gated to stream

### Wallet / indicators
- Balance from **Wallet.instance** / e2 profile (not hardcoded 1000)
- Landing top: left status+thunder · center balance · right share+wallet (no re-register)
- Cards: **`showBalance: false`**; mode label **Tw** / **Re** from `account_tweaked` (e2 + prefs)
- Credits: merge lists; drop synthetic `credit_e2_*` when real credit exists; no empty wipe flicker
- Green = Supabase anonymous session; yellow = catalog reachable

### Auth prerequisite
Supabase **Anonymous sign-ins** must stay **enabled** or green never lights.

---

## Test checklist (next green CI)

- [ ] Install universal APK (uninstall old Wowzee if “package invalid”)
- [ ] Landing balance matches wallet after credit
- [ ] Landing / wallet: green + yellow when session + catalog up
- [ ] Tweaker credit → **Tw** on card + top leading
- [ ] One credit row (no double Token credit)
- [ ] Play → card footprint matches wallet card
- [ ] On-card seek / pause works
- [ ] Fullscreen → landscape; exit → portrait OK
- [ ] Screen stays awake during play
- [ ] Home mid-play → PiP video only
- [ ] Scan non-clickable

---

## Open / follow-ups

- OEM-specific PiP quirks if reported
- ENT purchase → debit row + balance drop end-to-end under load
- chainz2 server-side listings job (`termux-eval`) already separate; keep APK sprint here

---

## Process note

**Continue logging this file on each product push** before/with the next build so test iteration always has a single source of truth for HEAD + checklist.

---

## Install failure — build 261 (2026-10-13)

Samsung: **App not installed as package appears to be invalid.**

### Cause
CI had **no stable release keystore** (workflow never wrote `key.properties`). Each run signed with a **new random debug cert**. Upgrading over a prior install → `INSTALL_FAILED_UPDATE_INCOMPATIBLE` (OEM wording: package invalid). `versionCode` also stayed at **1**.

### Fix
- Commit stable `android/app/ci-upload.jks` + `android/key.properties`
- CI verifies signing; `flutter build apk --build-number=${{ github.run_number }}`
- Explicit ABI filters: armeabi-v7a, arm64-v8a, x86_64

### One-time on device
**Uninstall** old Wowzee once (switches trust to the new CI cert), then install the new APK. Later builds upgrade cleanly.
