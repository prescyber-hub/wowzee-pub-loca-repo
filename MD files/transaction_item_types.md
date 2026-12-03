# Transaction Item Types — Canonical Spec

The 8 transaction-item types, their data keys, and how each renders. Until
now this lived only in a **photographed hand sketch** (item 8 cut off, item 7
never built) — which is why the card design kept drifting. This is the
written source of truth. The Gift/Load first-design work
(sprint_burst_20260719.md) and every future card pass check against it.

Supersedes the old "reduced variant" model: **every type uses the FULL card**
(see §Anatomy). Types differ only by (a) thumbnail content, (b) what the
progress bar measures, (c) both badge values, (d) whether an action button
sibling exists.

---

## FOUNDATIONAL RULE — LOAD first, then spend tokens

The default economic flow is **two-step, not direct**:

1. **LOAD** — the user pays KSH via M-Pesa to the receivership number
   (`0703103960`, the Master/admin), which converts to ST tokens at
   `tokens = floor(ksh × mintRate)` (mintRate = 1.2; e.g. 48 KSH → 57 ST).
   See `app_config.dart` `tokensForKsh()`.
2. **PURCHASE** — every other class (Delivery, ENT, Drop) is then paid for **in
   ST tokens** from the loaded balance — NOT in fresh KSH per item.

So a purchase does not take KSH directly; it spends the token balance a prior
LOAD created. LOAD is the on-ramp; all item purchases are token-denominated.
This is why every item's badges are in `st`, and why LOAD's progress bar shows
*remaining loaded balance* — it is the wallet the purchases draw down.

### Three user roles (payment lens)
- **Customer** (`0724361407` in samples) — pays KSH, loads tokens, buys items.
- **Tweaker** (`0712345678`) — intermediary; completes deliveries, earns a cut
  (5 customer + 3 tweaker tokens per delivery completion).
- **Master / Admin** (`0703103960`) — the mint authority AND the M-Pesa
  receivership number. A device whose SIM matches this number is elected admin
  (hence the SIM-identity work). Payments are only accepted *to* this number
  (`receipt_service` rejects others). Phased: Phase 1 Send Money → Phase 2 till
  → Phase 3 paybill (`app_config` receivershipPhone).

---

## Anatomy (one card, all types)

```
┌─ gray outer container ────────────────────────────────┐
│ ┌─ beige card (#F8EEE4) ────────────────────────────┐ │
│ │  [thumb col]   [description col]      [badge col]  │ │
│ │   thumbnail     N. Title               ● topBadge  │ │
│ │   LabelA        description (≤4 lines)              │ │
│ │                 ▬▬▬▬ progress (orange/grey)         │ │
│ │                                        ● botBadge  │ │
│ └───────────────────────────────────────────────────┘ │
│ [ full-width action button — ONLY if type has one ]   │
└───────────────────────────────────────────────────────┘
```

- **thumbnail**: icon (Gift/Load) OR item image URL (Purchase/ENT, shown once
  downloading). Grey `#D9D9D9` square placeholder until then.
- **progress bar**: ALWAYS present, orange fill on grey, no label. Meaning is
  type-dependent (see table).
- **badge col (Column C)**: always TWO badges. top = fee, bottom = amount.
  Token format (small `st` suffix) is FLAGGED for later revision.
- **action button**: sibling INSIDE the gray container, below the beige card.
  Present only for types that have one.

## The 8 types

| # | Sketch label | type / category (code key) | Thumbnail | Progress bar means | topBadge | botBadge | Action button |
|---|---|---|---|---|---|---|---|
| 1 | GIFT | `type=credit` | gift icon | remaining loaded balance | `0st` (gift = no cash) | amount gifted | **none** |
| 2 | LOAD | `type=purchase_token` | load/token icon | remaining loaded balance | `0st` | amount loaded | **none** |
| 3 | Purchase:Del:Pr | `category=pr.physical_plus` | item image | delivery progress | fee | purchase amount | Delivery |
| 4 | Purchase:Del:Pu | `category=pu.physical_plus` | item image | delivery progress | fee | purchase amount | Delivery |
| 5 | Drop (Physical) | `type=drop` | item image | delivery progress | fee | drop amount | Delivery |
| 6 | Purchase:Ent | `category=ent.movies` / `ent.tv_shows` | item image (once downloading) | download progress | fee (`5st`) | purchase amount (`98st`) | Start→Downloading→Play→Retry |
| 7 | Drop:Web | ❌ NOT IN CODE | ? | ? | ? | ? | ? |
| 8 | Purchase:Ent:D… | ❓ sketch cut off | ? | ? | ? | ? | ? |

### Also in code, NOT in the sketch list
- `category=pu.callback` → labelled "Callback", currently gets a Delivery
  button. Either this is the mystery item 8, or it is orphaned. **OPEN.**

## Behavioral rules (apply across types)

1. **Downloading is non-clickable** — while a Purchase/ENT item downloads,
   the action locks; the thumbnail swaps to the item image URL.
2. **Progress bar is universal** — Gift/Load show remaining balance;
   Purchase/ENT/Delivery show progress of their operation.
3. **Two badges always** — a type with no fee still shows `0st` on top
   (Gift/Load), not a hidden badge. (This reverses the earlier
   "hide the lower component" note, per the Group_12 render.)
4. **Action button is the differentiator** — Gift/Load have none; everything
   else appends one inside the gray wrapper.

## OPEN QUESTIONS (must be resolved before those rows are final)
- **Item 7 (Drop:Web)**: what is it, and how does "web" differ from physical
  drop? Not in code.
- **Item 8**: sketch was cut off — never legible.
- **pu.callback**: item 8, or orphaned?
- **Gray wrapper height**: sizes to content, or fixed/uniform per row? (Gift
  render shows empty gray below the card — intentional or mockup artifact?)
- **Token format**: the `st` badge text styling — flagged for revision.

## Cross-references
- `product_backlog.md` items #2 (design language) and #3 (garage mode).
- `sprint_burst_20260719.md` — Gift/Load first-design implementation.
- `ux_pipeline.md` — the render→component translation contract.
