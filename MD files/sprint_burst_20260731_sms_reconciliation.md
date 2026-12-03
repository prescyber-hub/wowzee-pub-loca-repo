# Sprint Burst — 2026-07-31 — SMS Reconciliation & Admin Election

Status of the admin-detection + SMS-reconciliation work. Records what SHIPPED
and what is PENDING, so nothing is lost across sessions.

## Shipped this sprint

- **Admin fallback election** (loca_v6 + chainz2): SIM-election fails when the
  SIM returns no line1Number, so admin is now designated from the chainz2
  dashboard ("Make Admin" → /api/admin/designate, exclusive). loca_v6 reads
  is_admin from /device/info and shows the 3rd (admin reloads) wallet screen —
  no SIM read required. Current Admin table added to the dashboard.
  Commits: b509cf1, 29e9d70, 002b743, f38d812.

- **SMS reconciliation model + parser fix**: documented in
  sms_reconciliation.md. Message-type detection fixed from hardcoded
  "John/Jane Doe" test names to structure-based (received+from vs sent to).
  Commit: f9621c2.

- **Real-time admin SMS listener + auto-reconcile + screen-3 SMS feed**:
  native BroadcastReceiver → EventChannel → AdminSmsReconciler auto-posts every
  "received from" receipt to /api/reactivate/verify; backend matches by txn ID
  and silently mints floor(ksh × 1.2) ST. New "SMS" tab on screen 3 lists
  incoming M-Pesa items in the transaction-card design language.
  Commit: c324631.

- **Download fixes**: base32→hex magnet dedup; pause/resume + stuck-detection
  (Retry→Restart); no double-purchase of an entertainment item; purchased-item
  images replace the static icon on the wallet card. Commits: 23e3331, bcb83cc.

- **Device id display**: card shows a stable 13-digit form; full hash stays the
  transaction key + is what Copy copies. Commit: 654339e.

## PENDING

### Blocking dependencies (not code — deploy/infra)
- [ ] **chainz2 MySQL 1045 (access denied)** — UNRESOLVED. Bites admin
  designation persistence, item saves, APK indexing, and SMS reconcile writes.
  Highest-leverage fix. Diagnose via `curl <backend>/health/db` after redeploy;
  if still 1045, the DATABASE_URL password doesn't match the addon — re-copy
  from Connection details.
- [ ] **chainz2 redeploy** with today's commits (designate, Current Admin,
  APK manifest, media→volume) — required before the admin/SMS flow works live.
- [ ] **PUBLIC_BASE_URL env** on x-chainz2 — so the mobile client resolves
  /media and /uploads URLs cross-origin.

### SMS reconciliation — remaining work
- [ ] **Canonical admin M-Pesa name** — number is fixed (0703103960) but the
  registered NAME shown in "sent to <NAME>" is still a placeholder. GameTree to
  supply the real, consistent name. Validation is number-only today; name
  validation is optional/stricter (decide).
- [ ] **Foreground service for the SMS receiver** — the BroadcastReceiver is
  registered while the stream is listened, but "always uploading" on a real
  device likely needs a foreground service so it survives the app being
  backgrounded/killed. Currently only runs while the wallet is alive and admin.
- [ ] **READ_SMS/RECEIVE_SMS runtime request on the admin device** — declared
  in manifest; confirm the admin grants them (reuse the native permission
  request pattern from SimInfoPlugin).
- [ ] **Retry UX for the customer** — backend supports 15-min expiry + resubmit;
  confirm the Process-button flow surfaces "awaiting admin / retry" clearly.
- [ ] **Masked-phone display** (optional) — customer number is masked
  (0798***559) in received msgs; if we ever want "paid by <name> …559" on the
  admin card, extract name + last-3 (never as a key — txn ID is the key).

### Transaction classes — still open (from transaction_item_types.md)
- [ ] Item 7 (Drop:Web) — undefined, not in code.
- [ ] Item 8 — sketch cut off, never legible.
- [ ] pu.callback — classify (item 8, or orphan?).
- [ ] Gray-wrapper height — content-sized vs fixed.
- [ ] Token badge format — flagged for revision.
- [ ] Reconcile per-class table against the LOAD-first rule (GIFT mints, others
  spend tokens — note the exceptions).

### Remote control (deferred by decision)
- [ ] Hold-gesture toggle + remote-mode UI shell only (NOT the protocol — no
  Dart/Kotlin lib exists; multi-sprint). Spec:
  uploads/android-tv-remote-integration.md.

### Housekeeping
- [ ] Rotate/revoke the multiple PATs shared across this session (loca_v6 +
  chainz2).
- [ ] Back up loca_v6-release.jks permanently (only durable copy).
- [ ] Verify build 142 (SMS reconciliation) compiled green before relying on it.
