# SMS Reconciliation — Admin Detection & Payment Verification

The default detection model for the elected admin (Master), and the
verification model for all token loads. Grounds the LOAD-first economy
(see transaction_item_types.md) in real M-Pesa SMS evidence.

## The two message structures (real network)

Every M-Pesa payment produces TWO messages — one on each party's phone. They
are the same transaction and **carry the same transaction ID**.

**Customer device** (the payer) sees a "sent to" message:
```
<TXNID> Confirmed. Ksh<AMT> sent to <ADMIN NAME> 0703103960 on <date> at <time>.
New M-PESA balance is Ksh<...>. Transaction cost, Ksh<...>. ...
```

**Admin device** (0703103960, the payee) sees a "received from" message:
```
<TXNID> Confirmed. You have received Ksh<AMT> from <CUSTOMER NAME> 0798***559
on <date> at <time>. New M-PESA balance is Ksh<...>. ...
```

Same `<TXNID>`, same `<AMT>`, same timestamp — two views of one payment.

> NOTE: sample messages used in discussion may be UNRELATED transactions shown
> only to illustrate the two structures. On the real network a matched pair
> shares one transaction ID. That shared ID is the join key.

## Key facts that shape the design

1. **Join by transaction ID, not phone.** In "received" messages M-Pesa MASKS
   the sender's middle digits (`0798***559`), so the customer's full number is
   never visible to the admin. The transaction ID (`UGP120IEDJ`) is the only
   reliable customer↔admin join key.

2. **Message type is detected by STRUCTURE, not names.** "received" + "from" =
   admin-side receipt; "sent to" = customer-side. (The old code keyed off the
   literal test names "John Doe"/"Jane Doe" — broken in production.)

3. **Admin identity = possession of "received from ... 0703103960" messages.**
   Only the Master's SIM inbox contains "You have received ... " messages for
   payments to 0703103960. A customer device never receives these. So holding
   these receipts is itself proof of being the Master — the SMS-based fallback
   to SIM-election.

4. **Receiver must be 0703103960.** On the customer side, the reformed/real
   message must show the payment sent to the admin number, else the load is
   rejected (receipt_service defaultRecipient check — already enforced).

## Canonical admin identity
- Number: `0703103960` (AppConfig.adminPhone / defaultRecipient) — fixed.
- Name: **[TBD — the account's real M-PESA registered name]**. Must be constant
  in production so "sent to <NAME> 0703103960" reads consistently. Number is
  validated today; name validation is optional/stricter (OPEN).

## Reconciliation flow (LOAD)
1. Customer pays KSH to 0703103960 → both phones get a message (same TXNID).
2. Customer device submits its "sent to" receipt (or the admin submits the
   "received from" side).
3. Verify: receiver == 0703103960, valid amount, valid Kenyan format, TXNID not
   already used (getReceiptByTxnId dedup).
4. On the admin/Master, the matching "received from" message (same TXNID)
   confirms the money actually arrived → mint floor(amount × 1.2) ST to the
   customer's balance.

## OPEN
- Canonical admin M-PESA name.
- Whether to validate name (stricter) or number-only (current).
- Masked-phone handling: extract what's available (name + last 3) for display,
  but never rely on it as a key — TXNID is the key.
