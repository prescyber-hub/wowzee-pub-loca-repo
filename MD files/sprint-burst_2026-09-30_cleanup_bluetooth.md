# Sprint Burst — Remove Bluetooth + dead pages

**Date:** 2026-09-30  
**Author:** Grok  
**Timestamp:** 2026-09-30T13:53:00+03:00  
**Type:** Cleanup / dead-code removal  
**Continues:** `sprint-burst_2026-09-30_loca_v6_auth.md`, offline-persistence commits on `main`.

---

## 1. Goal

Strip **all Bluetooth / BLE** surface area from loca_v6 and delete **orphaned pages** that nothing navigates to, so the app graph matches what is actually in use (catalog L3, wallet/stream page3, micro-server, TV/display, auth).

---

## 2. Scan findings

### Bluetooth / BLE

| Surface | Path | Role |
|---------|------|------|
| Dependency | `pubspec.yaml` → `flutter_reactive_ble: ^5.0.2` | Only BLE plugin |
| Client UI | `lib/page2.dart` | Activation + BLE scan for menu `Bluetooth` |
| Ops UI | `lib/page5.dart` | Bluetooth listings / send / zapp (imports reactive_ble) |
| Server stub | `lib/bt-server.dart` | `runBtServer()` — already fell through to TCP; started from `main.dart` |
| Activation keys | `lib/activation_manager.dart` | `'Bluetooth': …` status/location/info |
| Assets | `assets/images/bluetooth.jpg`, `bluetooth_setup.gif` | BT imagery |
| Docs (left as historical) | `INTERFACE_DOCUMENTATION.md`, mint notes | Describe retired BT flows |

No other live Dart imports of `flutter_reactive_ble` outside page2/page5.

### Orphan pages (no external `import` / `Navigator` target)

| File | Evidence |
|------|----------|
| `lib/page2.dart` | Only referenced by itself → Page5 |
| `lib/page5.dart` | Only opened from page2 |
| `lib/page4.dart` | Item detail → CheckoutPage3; no external import |
| `lib/page12.dart` | Self-only class |
| `lib/session_page.dart` | Commented as **retired** in `page1.dart` |
| `lib/checkout_page3.dart` | Only called from page4 |
| `lib/bt-server.dart` | Only from `main.dart` |

**Still in use (kept):** `page1.dart`, `page1_l3.dart`, `page1_cover.dart`, `page3.dart` (wallet + stream), `wallet.dart`, `micro-server.dart`, QR/share, TV/display services, `auth_service.dart`, items cache.

---

## 3. Changes applied

1. **Deleted files:** `bt-server.dart`, `page2.dart`, `page4.dart`, `page5.dart`, `page12.dart`, `session_page.dart`, `checkout_page3.dart`.
2. **`pubspec.yaml`:** removed `flutter_reactive_ble`.
3. **`lib/main.dart`:** dropped `import 'bt-server.dart'` and the `runBtServer()` microtask.
4. **`lib/activation_manager.dart`:** removed `Bluetooth` from status / location / info maps (kept Delivery + Streaming).
5. **Assets:** removed `bluetooth.jpg` / `bluetooth_setup.gif` if present.
6. **Not touched:** Android `ACCESS_FINE_LOCATION` / nearby permissions (still used by P2P / delivery location), `INTERFACE_DOCUMENTATION.md` (historical).

---

## 4. Verification checklist

- [ ] `flutter pub get` succeeds without `flutter_reactive_ble`.
- [ ] App boots: no `runBtServer` / MissingPlugin for ReactiveBle.
- [ ] Page1 → L3 catalog → Page3 wallet/stream still navigate.
- [ ] No analyzer unresolved import on deleted pages.

---

## 5. Related work same day (context)

| Commit theme | Notes |
|--------------|-------|
| AUTH Supabase anonymous | `user_id` = device/wallet id |
| Offline catalog / wallet | cache-first items; local-first txns |
| Live polls | catalog revalidate 45s; wallet 12s |

Bluetooth removal does **not** change the e2 availability backlog; discovery stays LAN / micro-server / TV probe.

---

**Next:** optional pass to prune BT sections from `INTERFACE_DOCUMENTATION.md` and regenerate platform registrants (`flutter pub get`).
