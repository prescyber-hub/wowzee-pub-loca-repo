# Sprint: Auto-Detect Admin Election + Key Exchange Design
**Date:** 2026-08-15
**Status:** 🔨 Design only — no code changed. Formalizes `mint_model.md` (new file, backfills the doc referenced but never delivered by `sprint_burst_20260726_token_arithmetic.md`).

---

## What this covers

- Reconciled the Central Mint settlement grammar against actual code
  (`app_config.dart`, `wallet.dart`, chainz2 `models.py`) — Class A/B/C +
  generic debit, SMS 6-layer anti-spam pipeline, confirmed no BLE
  component in settlement (BLE is used elsewhere, unrelated to
  reconciliation).
- **Observed:** last admin build failed to read the SIM line1Number at
  runtime — recorded as the concrete case motivating the backend
  election interface to be the primary path, not just a fallback.
- **New design (not yet implemented):** auto-detect admin build — a
  pre-provisioned build-secret approach (Option A) over a bare
  `IS_ADMIN=true` flag (Option B, already in code, not recommended as
  primary path since it carries no cryptographic proof).
- **Election formalized to explicitly cover key exchange** — the
  existing `/api/admin/elect` call already carries `public_key`
  alongside the signature; this design treats that as a real exchange
  step (keypair generated on first boot, registered at election, used
  as the trust anchor for all subsequent admin-authenticated calls)
  rather than an incidental field.

## Open questions (unresolved, tracked in mint_model.md §5 and §6)

- A1–A5: build-secret provisioning, storage, rotation/revocation,
  audit-log event typing, whether AdminSmsReconciler behavior differs
  by election method
- Q1–Q4 carried from the token-arithmetic sprint (SMS floor, gift/session
  reactivation scope, session duration, `pu.callback` classification)

## Explicitly not done this sprint

- No code written or changed
- No APK build triggered
- Build-secret generation/injection mechanism (A2) not decided

## Related

- `locav6wallet/mint_model.md` (new, this sprint)
- `MD files/sprint_burst_20260726_token_arithmetic.md` (source doc this reconciles against)
