# Sprint: Token Arithmetic + Central Mint Model
**Date:** 2026-07-26
**Status:** 🔨 In progress — builds paused until design docs complete
**Scope:** Design documentation + arithmetic classification. No backend changes yet.

---

## Transaction Classes — Confirmed Design

### Class A — Token Reload / Reactivation
**Types:** `gift`, `credit`, `purchase_token`
**Bar:** 1.0 (full) | **Top badge:** `txn.amount` | **Bottom badge:** `0`

Two doors, same destination (tokens IN + session reactivated):

| | `gift` | `load` (`purchase_token`) |
|---|---|---|
| Initiator | Admin via chainz2 web UI | User — Regular or Tweaker |
| SMS required | ❌ No | ✅ Yes — mint flow |
| Receivership | ❌ Direct DB write | ✅ Admin APK receives M-Pesa SMS |
| Reaches | Any user at admin's discretion | The paying user |
| Trust model | Admin authority | M-Pesa shortcode identity match |

Token conversion — **proportional, not fixed denomination:**
```
tokens = floor(ksh_amount × 1.2)

 48 KSH  → floor( 57.6) =  57 ST  ✅ confirmed
100 KSH  → floor(120.0) = 120 ST  (unit rate reference)
200 KSH  → floor(240.0) = 240 ST
```
Multiplier `1.2` in `store.dart:825`. Must move to `AppConfig.mintRate = 1.2`.

---

### Class B — Delivery Ecosystem

Class B covers the full delivery lifecycle. One delivery event creates **two linked
transaction records** on two different accounts — the customer's debit and the
tweaker's credit are the same transaction, opposite sides.

#### B1 — Customer: item_purchase (balanced exchange)
**Bar:** 0.5 | **Top:** `txn.amount` | **Bottom:** `txn.amount` (same)

Customer pays ST, receives item of equal ST value. Fair exchange → balanced bar.

| Category | Label | Action button |
|---|---|---|
| `pr.physical_plus` | Purchase | Delivery |
| `pu.physical_plus` | Purchase | Delivery |
| `pu.callback` | Callback | Delivery |
| `ent.movies` | Purchase:Ent | Start → Downloading → Play |
| `ent.tv_shows` | Purchase:Ent | Start → Downloading → Play |

**ENT download bar — confirmed:**
- While downloading: bar = live torrent progress (`0.0 → 1.0`)
- On download complete: bar reverts to **0.5** ✅

#### B2 — Tweaker: drop (credit-only delivery match)
**Bar:** 1.0 | **Top:** `txn.amount` | **Bottom:** `0`

When a tweaker account is **matched** to a regular user's purchase for the same
delivery transaction, a `drop` record is created on the tweaker's account.
The tweaker receives credit — they are paying nothing.

- Drop can be from **physical delivery** (`pr.physical_plus`, `pu.physical_plus`)
- Drop can be from **callback delivery** (`pu.callback`)
- `txn.amount` = `delivery.amount` from chainz2 — the matched delivery value
- No debit on the tweaker side — credit only → bar = 1.0

**Linked pair (same delivery_id):**
```
Customer:  item_purchase (B1) — debit OUT  → top = amount, bottom = amount, bar = 0.5
Tweaker:   drop          (B2) — credit IN  → top = amount, bottom = 0,      bar = 1.0
```

---

### Class C — End Zap Exchange (Terminal Settlement)
**Bar:** 0.5 | **Top:** `txn.amount` | **Bottom:** `txn.amount` (same — same rule as Class B1)

Class C is the **closing event** of the delivery lifecycle — fires once per
delivery_id on zap confirmation. Nothing follows it for that delivery.
Award amounts vary by delivery type; tweaker reward constant at 3 ST.

| Delivery type | Recipient | Award | chainz2 status |
|---|---|---|---|
| Physical (`pr.physical_plus`, `pu.physical_plus`) | Customer | **5 ST** | ✅ Hardcoded `app.py:4072` |
| Physical | Tweaker | **3 ST** | ✅ Hardcoded `app.py:4085` |
| Callback (`pu.callback`) | Customer | **8 ST** | ⚠️ Not yet — currently 5 ST |
| Callback | Tweaker | **3 ST** | ⚠️ Not yet — shares same path |

**Full delivery lifecycle — per type:**
```
Physical (pr.physical_plus / pu.physical_plus):
  B1  item_purchase            customer  → debit (item cost)
  B2  drop                     tweaker   → credit IN (matched)
  C   zap_completion_customer  customer  → +5 ST   ← END ZAP
  C   zap_completion_tweaker   tweaker   → +3 ST   ← END ZAP

Callback (pu.callback):
  B1  item_purchase            customer  → debit (item cost)
  B2  drop                     tweaker   → credit IN (matched)
  C   zap_completion_customer  customer  → +8 ST   ← END ZAP (higher: callback coordination)
  C   zap_completion_tweaker   tweaker   → +3 ST   ← END ZAP
```

---

### Generic Debit — No Class
**Bar:** 0.0 | **Top:** `0` | **Bottom:** `txn.amount`

`debit` — backend-only generic spend via `/device/tokens` (delta < 0).
Not assigned to a class. Bar = empty (pure spend, nothing received).

---

## Indicator Bar — Visual Language (confirmed)

```
1.0  ████████████  Class A          — pure credit IN (gift / load / reactivation)
1.0  ████████████  Class B2 (drop)  — tweaker delivery match (credit only)
0.5  ██████░░░░░░  Class B1         — balanced purchase (customer item_purchase)
0.5  ██████░░░░░░  Class C          — actor zap award (equal service/reward)
0.0  ░░░░░░░░░░░░  debit            — generic backend spend
```

*ENT items (Class B1): live download progress bar while downloading; reverts to 0.5 on completion.*

---

## Central Mint Model (see `locav6wallet/mint_model.md` for full detail)

**Admin APK (elected from chainz2 UI) = mint authority.**

Re-activation cycle — identical for Tweaker and Regular:
```
request → process → use-ing → request → ...
```

SMS anti-spam layers (confirmed):

| Layer | Gate |
|---|---|
| 1 | Sender == `MPESA` shortcode only |
| 2 | Template match: "You have received" + Ksh + 10-char ref + from + timestamp |
| 3 | Amount numeric, ≥ floor (TBD); `tokens = floor(amount × 1.2)` |
| 4 | Ref matches pending re_activate record in chainz2 |
| 5 | \|SMS timestamp − pending.created_at\| ≤ 15 min |
| 6 | Ref not already in processed table |

Receivership phases: `phone (current) → till → paybill`

---

## Code Status (builds paused)

### Changes installed so far (page3.dart)

| Change | Status |
|---|---|
| Badge direction: top = credit, bottom = debit | ✅ |
| Progress bar: credit/debit ratio | ✅ |
| Class A label routing: gift, credit, purchase_token | ✅ |
| zap_completion_* labeled as Reward | ✅ |
| drop: previously neutral, now classified as Class B2 credit | ⚠️ Pending code update |

### Pending code changes (after design sign-off)

| Change | Notes |
|---|---|
| Class B1 bar → 0.5 | Currently 0.0 (item_purchase fully debit) |
| Class B2 drop bar → 1.0 and credit IN | Currently excluded from balance |
| Class C bar → 0.5 | Currently 1.0 (zap in _rewardTypes = credit only) |
| ENT bar: live progress → revert to 0.5 on completion | Confirmed design |
| `AppConfig.mintRate = 1.2` | Centralise multiplier |
| `AppConfig.receivershipPhone` | Phase 1 number — TBD |
| `AppConfig.mintFloorKsh` | Minimum floor — TBD |
| Admin state in app | New: `lib/services/sms_mint_service.dart` |
| SMS parser Layers 1–6 | New: same service file |
| chainz2: `/api/reactivate/request` + `/verify` | New endpoints |
| chainz2 admin UI: elect admin APK | New UI control |

---

## Open Questions (resolve before builds resume)

| # | Question |
|---|---|
| Q1 | Minimum KSH floor for Layer 3? (suggested 10 KSH) |
| Q2 | Does `gift` always trigger session reactivation, or only at admin's discretion? |
| Q3 | Session duration on reactivation: 7 days (from session_manager code) — confirm? |
| Q4 | `pu.callback` — is this item 8 from the sketch spec or an orphaned type? |
| Q5 | `receivershipPhone` number — what is it? Needs to be set in `AppConfig` |
