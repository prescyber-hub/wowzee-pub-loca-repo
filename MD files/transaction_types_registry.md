# Transaction Types Registry — Verified + Classified
**Date:** 2026-07-26
**Status:** ✅ Verified against chainz2/app.py + classified by session design
**Sources:** `loca_v6/lib/wallet.dart`, `loca_v6/lib/page3.dart`,
`loca_v6/lib/store.dart`, `chainz2/app.py`

---

## Transaction Class Map

| Class | Types | Purpose | Bar |
|---|---|---|---|
| **A** | `gift`, `credit`, `purchase_token` | Token reload + reactivation | 1.0 (full) |
| **B** | `item_purchase` (all categories) + `drop` | Delivery ecosystem — balanced purchase / credit-only delivery match | 0.5 (customer) · 1.0 (tweaker drop) |
| **C** | `zap_completion_customer`, `zap_completion_tweaker` | Actor completion award | 0.5 (equal) |
| **—** | `debit` | Generic spend — backend only | 0.0 (empty) |

---

## Class A — Token Reload / Reactivation

**Rule:** top badge = `txn.amount`, bottom badge = `0`, bar = **1.0**

Two doors, same destination (tokens credited + session reactivated):

| Type | Label | Who initiates | SMS required | Direction |
|---|---|---|---|---|
| `gift` | Gift | Admin via chainz2 web UI | ❌ No | ➕ IN |
| `credit` | Gift | Admin direct credit (`/device/tokens` delta > 0) | ❌ No | ➕ IN |
| `purchase_token` | Load | User (Regular or Tweaker) via M-Pesa → mint flow | ✅ Yes | ➕ IN |

**Token conversion (proportional):**
```
tokens = floor(ksh_amount × 1.2)

 48 KSH  → floor( 57.6) =  57 ST
100 KSH  → floor(120.0) = 120 ST  ← unit rate reference
200 KSH  → floor(240.0) = 240 ST
```
- Multiplier `1.2` in `store.dart:825` — must be moved to `AppConfig.mintRate`
- Minimum floor: **TBD** (suggested ≥ 10 KSH → `AppConfig.mintFloorKsh`)

**Badge / bar values:**

| Position | Value |
|---|---|
| Top badge (credit IN) | `txn.amount` |
| Bottom badge (debit OUT) | `0` |
| Progress bar | `1.0` — full orange |

---

## Class B — Delivery Ecosystem

Class B covers the entire delivery lifecycle. One delivery transaction creates
**two linked records**: the customer's purchase (debit) and the tweaker's delivery
match (credit). They are opposite sides of the same event.

### B1 — Customer: item_purchase (balanced exchange)

**Rule:** top badge = bottom badge = `txn.amount`, bar = **0.5**

The customer pays ST and receives an item of equal ST value — fair exchange.

| Category | Label | Action button |
|---|---|---|
| `pr.physical_plus` | Purchase | Delivery |
| `pu.physical_plus` | Purchase | Delivery |
| `pu.callback` | Callback | Delivery |
| `ent.movies` | Purchase:Ent | Start → Downloading → Play |
| `ent.tv_shows` | Purchase:Ent | Start → Downloading → Play |

**Badge / bar values:**

| Position | Value |
|---|---|
| Top badge (value received) | `txn.amount` |
| Bottom badge (cost paid) | `txn.amount` — same as top |
| Progress bar | `0.5` — balanced |

**ENT download bar behaviour (confirmed):**
- While downloading: bar = live torrent progress (`0.0 → 1.0`)
- On download completion: bar reverts to **0.5** (Class B rule) ✅

### B2 — Tweaker: drop (credit-only delivery match)

**Rule:** top badge = `txn.amount`, bottom badge = `0`, bar = **1.0**

When a tweaker account is matched to a regular user's purchase for the same
delivery transaction, a `drop` record is created on the tweaker's account.
The tweaker RECEIVES credit — they are not spending anything.

Drop sources:
- Physical delivery (`pr.physical_plus`, `pu.physical_plus`)
- Callback delivery (`pu.callback`)

| Position | Value |
|---|---|
| Top badge (credit IN to tweaker) | `txn.amount` (= `delivery.amount` from chainz2) |
| Bottom badge | `0` — no debit, tweaker pays nothing |
| Progress bar | `1.0` — credit only |

**Linked transaction:** the tweaker's `drop` credit always corresponds to a
customer's `item_purchase` debit for the same `delivery_id`. They are one
delivery event, two transaction records on two different accounts.

---

## Class C — End Zap Exchange (Terminal Settlement)

**Rule:** top badge = bottom badge = `txn.amount`, bar = **0.5** — same rule as Class B1

Class C is the **closing event** of the delivery lifecycle. It fires once and
only once per delivery — when the zap is confirmed complete. No further
transactions follow for that delivery_id. Award amounts vary by delivery type.
Tweaker reward is constant at 3 ST across all types. Customer reward differs
— callback earns more due to higher coordination effort.

| Delivery type | Recipient | Award | Type string | chainz2 source |
|---|---|---|---|---|
| Physical (`pr.physical_plus`, `pu.physical_plus`) | Customer | **5 ST** | `zap_completion_customer` | `app.py:4072` — hardcoded |
| Physical (`pr.physical_plus`, `pu.physical_plus`) | Tweaker | **3 ST** | `zap_completion_tweaker` | `app.py:4085` — hardcoded |
| Callback (`pu.callback`) | Customer | **8 ST** | `zap_completion_customer` | ⚠️ Not yet — chainz2 hardcoded to 5 ST only |
| Callback (`pu.callback`) | Tweaker | **3 ST** | `zap_completion_tweaker` | ⚠️ Not yet — shares same hardcoded path |

**Badge / bar values:**

| Position | Value |
|---|---|
| Top badge (award received) | `txn.amount` (5 ST / 8 ST / 3 ST depending on type+actor) |
| Bottom badge (service rendered) | `txn.amount` — same as top |
| Progress bar | `0.5` — balanced |

**Full delivery lifecycle per delivery type:**
```
Physical delivery (pr.physical_plus / pu.physical_plus):
  B1  item_purchase            customer  → debit (pays item cost ST)
  B2  drop                     tweaker   → credit IN (delivery match)
  C   zap_completion_customer  customer  → +5 ST
  C   zap_completion_tweaker   tweaker   → +3 ST

Callback delivery (pu.callback):
  B1  item_purchase            customer  → debit (pays item cost ST)
  B2  drop                     tweaker   → credit IN (delivery match)
  C   zap_completion_customer  customer  → +8 ST  ← higher: callback coordination
  C   zap_completion_tweaker   tweaker   → +3 ST  ← same as physical
```

⚠️ **chainz2 gap:** zap completion awards are currently hardcoded to 5 ST (customer)
and 3 ST (tweaker) regardless of delivery type. The callback 8 ST rule is not yet
implemented in the backend. Needs a `delivery_type` field passed through the zap flow.

---

## Generic Debit — Backend Only

| Type | Direction | Bar | Notes |
|---|---|---|---|
| `debit` | ➖ OUT | `0.0` (empty) | Generic backend spend via `/device/tokens` (delta < 0) |

---

## Indicator Bar — Visual Language Summary

```
1.0  ████████████  Class A          — pure credit IN (gift / load)
1.0  ████████████  Class B2 (drop)  — tweaker delivery match (credit only)
0.5  ██████░░░░░░  Class B1         — balanced exchange (customer item_purchase)
0.5  ██████░░░░░░  Class C          — actor award (zap_completion_*)
0.0  ░░░░░░░░░░░░  debit            — generic spend
```

*ENT items (Class B1): live download bar (0→1) while downloading; reverts to 0.5 on completion.*

---

## Micro-server Transaction Types (separate namespace)

Validated by the local micro-server at `/api/transaction/log`. Not 1:1 with wallet `Tx.type`.

| transaction_type | Accepted | Notes |
|---|---|---|
| `token_purchase` | ✅ | ⚠️ Different spelling from wallet's `purchase_token` |
| `item_purchase` | ✅ | Same as wallet |
| `re_activation` | ✅ | Session only — does NOT write to wallet or affect balance |

---

## Known Gaps / Open Items

| # | Issue | Severity |
|---|---|---|
| G1 | `purchase_token` (frontend) vs `token_purchase` (micro-server) name mismatch | Medium |
| G2 | `pu.callback` not confirmed as one of the 8 sketch types — possibly item 8 | Medium |
| G3 | `AppConfig.mintRate`, `mintFloorKsh`, `receivershipPhone` not yet in config | High |
| G4 | `re_activation` type in micro-server never triggers a wallet credit | High |
| G5 | Minimum KSH floor for Layer 3 — not yet decided | Medium |
| G6 | Session duration on reactivation: 7 days from code — not yet confirmed in design | Medium |
