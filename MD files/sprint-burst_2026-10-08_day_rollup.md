# Sprint Burst — 2026-10-08 day rollup (loca_v6)

**Date:** 2026-10-08
**Author:** Grok
**Status:** Share fallback and CI disk step landed. Indicators were already correct.
**Related:** `sprint_burst_20261003_tv_remote_streaming_diagnosis.md`

Prompt file for this day. One section per update, in the order it happened.

---

## 1. Dual status indicators (landed)

**Commit:** `2c40380` — `fix(ui+e2): dual status indicators; catalog slug variants for ENT` (11:10 UTC)

| Task | Status | Notes |
|------|--------|--------|
| Landing: green = Supabase session synced | ✅ | `lib/page1.dart` `_buildStatusIcons`. Filled green circle when `AuthService.isSessionSynced()`; hollow red when not. |
| Landing: yellow = IDrive e2 reachable | ✅ | Solid `#FBBF24` circle when `ConnectionStatus.connected`; hollow red when down; hollow orange while probing. |
| Landing: device-registration icon (pre-existing, not part of the dual pair) | ✅ | `Icons.verified` green if registered, `Icons.error_outline` red if not. Sits to the right of the two dots. |
| Wallet card label + two dots | ✅ | `lib/widgets/wallet_status_card.dart`. Label green only when `authActive`; yellow when only `storeActive`; muted otherwise. Left dot Supabase, right dot e2. `Active` if either service is up (or `walletStatus == 'active'`). |
| e2 catalog slug variants for ENT | ✅ | Same commit. Not re-tested from these screenshots. |

---

## 2. Indicator check against the 15:24 device shots

Shots: reseller wallet (`Re`, 1000.0 st) and Delivery / Entertainment (0 st, Mission poster). Phone radios are up (Wi-Fi + mobile). App-level signals are separate from that.

| Signal | On screen | Verdict vs §1 |
|--------|-----------|----------------|
| Delivery hollow red circle | Supabase not synced | ✅ Matches. Not a link-health alarm. |
| Delivery solid yellow circle | e2 catalog reachable | ✅ Matches. |
| Delivery red circle-with-! | Device not registered | ✅ The third icon, not a third fault on the dual pair. |
| Reseller card "Active" in gold + pale dot + yellow dot | Auth down, e2 up | ✅ Matches. Gold label + muted Supabase dot + yellow e2 dot is the "store only" state. |
| Reseller header "Offline · last known" under 1000.0 st | `Wallet.isOffline` | ✅ Separate flag (`lib/page3.dart` `_buildBalanceTitle`). Ledger refresh failed; cached balance. Does **not** contradict Active. Active is auth/e2; Offline is the wallet sync. |
| Delivery app bar `0 st` | Consumer/delivery wallet | ✅ Not a copy of the reseller 1000. |
| Reseller queue Downloading 0 / Completed 0, empty item bar | Idle | ✅ Consistent. |
| Two stacked `0st` chips on Big Buck Bunny | Price drawn twice, or price + a second zero | ⬜ Not part of the indicator update. Still open. |
| Movie card clipped on the right under the floating thumbnail | Layout | ⬜ Not part of the indicator update. Still open. |
| Lightning on Delivery reading "ready" | Unrelated control | No conflict with the dots once the dots are read as Supabase / e2 / registration. |

**Call:** the last indicator update is working on this build. Do not retune the dots off these shots.

---

## 3. Scan / pair failure → Share flow (decision)

**Commit already on main:** `af5f875` — `fix(tv): Install stuck after pair; Launch for background kiosk` (12:55 UTC). After Install is attempted (success or fail), advance so Launch works when Wowzee is already on the TV. `/share` errors name the Already-installed action. Bare package id for sideload launch.

**Confirmed this session:** if Scan and Pair fail, instruct the **same Share flow already used as the substitute in the install flow**. That is the complete handoff. No third path.

| Task | Status | Notes |
|------|--------|--------|
| Keep `/share` as the install substitute | ✅ | Agreed 2026-10-03, still the route (`lib/services/tv_stage.dart` opens `http://<phone>:8440/share`). |
| On scan/pair failure, instruct that same Share flow | ✅ | `lib/widgets/tv_connect_flow.dart`. Empty scan or a failed pair (timeout, `failed:`, start error) sets `_shareFallback`. The open Scan or Pair card then shows the install substitute: `:8440/share`, Address → Connect → Prepare → Permit. Snackbar carries the same line. Rescan clears a scan miss. |
| Do not add Install→Launch auto-detection | ✅ | Still deprioritized. Human confirms install; Already installed advances the stage. |

---

## 4. Universal APK build failed (not a code fault)

GitHub Actions `Flutter APK Build / Build APK`, universal release, `assembleRelease`, 9m 32s, exit 1.

| Task | Status | Notes |
|------|--------|--------|
| Diagnose `sqflite_android:bundleLibRuntimeToJarRelease` | ✅ | Not sqflite. Gradle could not write `android/.gradle/8.14/executionHistory/executionHistory.bin`. |
| Root cause | ✅ | `java.io.IOException: No space left on device` on the `ubuntu-latest` runner. |
| Free runner disk before Java / Flutter / Gradle | ✅ | `.github/workflows/flutter-apk-build.yml` deletes unused runner SDKs and prints `df -h` before setup. |
| Re-run and inspect the APK | ⬜ | Disk step is in the workflow. This push starts the build; the APK still has to be checked after it finishes. |

---

## Not done this session

- Indicator dots were not retuned. The 15:24 shots already match `2c40380`.
- Double `0st` chip and clipped movie card left as open UI notes, not indicator bugs.
