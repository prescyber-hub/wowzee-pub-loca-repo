# Central Mint Model — Full Detail
**Status:** Draft — reconciles `sprint_burst_20260726_token_arithmetic.md`
against actual code state. This file was referenced by that sprint doc
but never existed until now.

---

## 1. Roles (confirmed against code + chainz2 models.py)

| Role | Determined by | Scope |
|---|---|---|
| Admin | SIM match (`adminPhone`) → Keystore-signed challenge → `/api/admin/elect`, OR backend-pushed `is_admin` flag as fallback | System role — mint authority, not a transaction counterparty |
| Regular | Default | Buyer/seller in any transaction |
| Tweaker | `ClientDevice.account_tweaked` + `ActiveTweak.active` | Transaction role — a Regular device opted into courier/delivery-agent duty for a specific delivery |

Admin is infrastructure. Regular/Tweaker is a relationship role assigned
per-transaction (`Pending.tweakerId`, `Delivery.tweaker_device_id`,
`ZapLog.tweaker_device_id`).

---

## 2. Settlement grammar (grounded, no BLE)

```
<settlement> ::= <class_a> | <class_b> | <class_c> | <debit>

<class_a>    ::= <gift:Admin>
               | <load:B> <sms_layers> <mint:Admin>

<sms_layers> ::= L1_sender_shortcode L2_template_match
                 L3_amount_floor L4_ref_match
                 L5_timestamp_window L6_dedup

<class_b>    ::= <item_purchase:B1> <drop:B2>   -- linked pair, same delivery_id

<class_c>    ::= <zap_completion_customer> <zap_completion_tweaker>  -- terminal

<debit>      ::= <generic_spend:B>              -- backend-only, unclassed
```

Settlement proof-of-payment is entirely **SMS-based** (M-Pesa "received
from" messages, matched via the 6-layer anti-spam pipeline below). There
is no BLE component in settlement — BLE is used elsewhere in the app for
unrelated presence/discovery features and must not be conflated with
this grammar.

---

## 3. SMS anti-spam layers (as designed)

| Layer | Gate |
|---|---|
| 1 | Sender == `MPESA` shortcode only |
| 2 | Template match: "You have received" + Ksh + 10-char ref + from + timestamp |
| 3 | Amount numeric, ≥ floor (TBD — `AppConfig.mintFloorKsh`) |
| 4 | Ref matches pending `reactivate_pending` record in chainz2 |
| 5 | \|SMS timestamp − pending.created_at\| ≤ 15 min |
| 6 | Ref not already in processed table |

Token conversion: `tokens = floor(ksh_amount × AppConfig.mintRate)`,
`mintRate = 1.2`.

---

## 4. Admin election — existing flow

```
SIM read (line1Number) → matches AppConfig.adminPhone?
  → GET /api/admin/challenge?device_id=... → nonce
  → Keystore-sign(nonce) with device private key
  → POST /api/admin/elect { device_id, phone, nonce, signature, public_key }
  → chainz2 verifies signature → ClientDevice.is_admin = 1
  → DeviceAuditLog records elect_attempt / elect_success / elect_failed
```

Fallback: if SIM read fails (common on prepaid SIMs with no stored
MSISDN), the backend's `is_admin` flag on `/device/info` is the sole
authority — checked every 30s in `refreshWallet()`.

**Observed (last build):** the admin build failed to read the SIM
line1Number at runtime — this is the concrete, already-occurred case
motivating the backend election interface as more than a theoretical
fallback. The SIM-match path is not reliable enough on its own for the
device that needs to hold receivership; the backend-authoritative
`is_admin` flag / election interface is the path that actually has to
work.

`receivershipPhone = adminPhone` — the elected admin's phone number is
the actual M-Pesa payment destination shown to all customers. This is a
single point of receivership in Phase 1 (documented future phases:
till number, then paybill).

---

## 5. Auto-detect admin election — designate + ECDSA (superseded Option A/B, now implemented)

**Supersedes the earlier "pre-provisioned build secret" (Option A) and
"bare IS_ADMIN flag" (Option B) designs below.** Both were rejected in
favor of a backend-driven flow: chainz2 identifies the device by
`device_id` and authorizes it, but the device must independently prove
key possession before receivership actually transfers. No build secret,
no compile-time flag — election is entirely runtime and backend-anchored.

**Rationale for the change:** SIM-read failure (§4 observed note) proved
the SIM path can't be relied on for the device that needs receivership.
Rather than working around that client-side (a build secret is itself a
new sensitive artifact to protect), the fix moves authorization to
chainz2 — where the admin dashboard already identifies devices by
`device_id` — while keeping a cryptographic proof requirement so
authorization alone can never silently grant admin.

**Flow:**

```
1. Dashboard operator (JWT-authed) calls
   POST /api/admin/designate { device_id }
   → chainz2 checks device.public_key exists, issues a nonce,
     stores it as PENDING (device_id → nonce, 5 min TTL)
   → is_admin is NOT set yet. Designation only AUTHORIZES.

2. App polls GET /api/admin/designation-status?device_id=...
   every 15s. On seeing pending=true:
   → signs the nonce with its Keystore-backed ECDSA (P-256) private key
   → POST /api/admin/elect { device_id, nonce, signature }

3. chainz2 verifies the ECDSA signature against the device's stored
   public_key. Only on success:
   → is_admin=1 set exclusively (clears flag on all other devices)
   → DeviceAuditLog records elect_success (method=designate_ecdsa)
```

**Key exchange, made explicit (per the earlier design intent):** the
device registers its ECDSA public key with chainz2 (`POST /device/add`
with `public_key`) before any designation can succeed — designate()
now hard-requires `device.public_key` to already be on file (404s
otherwise). This makes key registration a precondition of the trust
model, not an optional field carried along on election.

**Crypto:** ECDSA over the P-256 curve (`secp256r1`), Android Keystore–
generated, StrongBox-backed where the device's hardware supports a
dedicated security module (falls back to standard TEE-backed Keystore
otherwise). Kept on a separate key alias (`wowza_admin_key_ec`) from the
existing RSA-2048 key used by the legacy SIM-elected path — the two
flows don't share key material.

**What this closes:** previously, `/api/admin/designate` flipped
`is_admin=1` immediately on JWT auth alone — a compromised or misused
dashboard session could grant live M-Pesa receivership to any
`device_id` with zero proof from that device. Now designation only
authorizes; the device must independently demonstrate key possession.

**SIM-elected path (legacy) is unchanged and coexists** — `/api/admin/elect`
still accepts the original `phone`+RSA-signature body shape for devices
that can read their SIM. The two paths are distinguished by request
shape (`nonce`+`signature` with no `phone` → designate/ECDSA path;
`phone` present → legacy SIM/RSA path).

**Status:** backend (`app.py`) and client (Kotlin EC keygen/sign,
`AdminAutoElectService` Dart polling service) code drafted, not yet
committed or wired into `wallet.dart`'s `init()`.

**Open questions before this ships:**

| # | Question |
|---|---|
| A1 | `designation-status` endpoint is unauthenticated (device_id is the only input) — acceptable, since it only ever leaks a nonce the device must independently sign, not a secret itself? Confirm before shipping. |
| A2 | Designation TTL — 5 min proposed; long enough for a poll cycle (15s) without leaving a stale pending window open too long? |
| A3 | Does `AdminSmsReconciler` need to distinguish designate-elected from SIM-elected admin, or is the distinction invisible once `is_admin=1`? (Current answer: invisible — reconciler only checks `is_admin`/`is_admin_runtime`, not method.) |
| A4 | Key rotation / revocation path if this device's EC key needs to be replaced (lost device, compromised key) |
| A5 | `wallet.dart` wiring — `AdminAutoElectService.instance.start(deviceId)` needs to be called from `init()`; not yet added, pending review |

---

### Rejected earlier designs (kept for record)

**Option A — pre-provisioned build secret (rejected):** embed a
device-specific install secret at build time, self-sign on first launch
using the existing SIM-election endpoints. Rejected because the build
secret itself becomes a new sensitive artifact requiring its own
protection — no simpler than the SIM problem it was meant to solve.

**Option B — bare `IS_ADMIN=true` dart-define flag (rejected):** already
exists in code. Rejected as a primary mechanism — carries no
cryptographic proof; any rebuild from source with the flag set would
claim admin status.

---

## 6. Open questions carried from token-arithmetic sprint (unresolved)

| # | Question |
|---|---|
| Q1 | Minimum KSH floor for Layer 3? (suggested 10 KSH) |
| Q2 | Does `gift` always trigger session reactivation, or only at admin's discretion? |
| Q3 | Session duration on reactivation: 7 days (from session_manager code) — confirm? |
| Q4 | `pu.callback` — item 8 from the sketch spec, or an orphaned type? |
| Q5 | `receivershipPhone` — already resolved in code as `adminPhone` (0703103960); doc had this as open, now closed |

---

## 7. Explicitly out of scope for this document

- BLE proximity handoff (speced separately, not part of settlement)
- Ultrasound / haptic presence signaling (unrelated ambient feature, no ledger writes)
- Dispute/refund path — not present anywhere in current design; flagged as a gap, not yet addressed
