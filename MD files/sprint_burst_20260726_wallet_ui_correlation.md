# Sprint: Wallet UI → Code Correlation
**Date:** 2026-07-26
**Status:** ✅ Reference document
**Screenshot:** `locav6wallet/wallet_screen.jpg` (workspace root)

---

## Purpose

Map every visible element on the live Tweaker/wallet screen to its source file,
class, and field. Use this as the ground-truth reference before touching any
wallet UI in a future sprint.

---

## Screen A — WalletStatusCard (top card + Process bar)

### Top card → `lib/widgets/wallet_status_card.dart` · `WalletStatusCard`

| Visible element | Code location | Notes |
|---|---|---|
| **"Tweaker"** label | `isTweaked: isTweakedAccount` param; rendered conditionally inside `_WalletStatusCardState` | Set from backend: `data['account_tweaked'] ?? false` in `page3.dart:1290` |
| **"Active"** text + green/yellow dots | `walletStatus: _walletStatus`; animated via `_statusColorAnimation` in `_WalletStatusCardState` | `_walletStatus` flips `'active'`/`'inactive'` at `page3.dart:142` via `ConnectionService` |
| **Left column** — bar-chart icon + "Connected" | `_displayCarrier` field in `_WalletStatusCardState`; set by `_loadCarrierInfo()` | Falls back to `'Connected'` when SIM carrier read fails |
| **Center** — "350 ST" balance | `balance: Wallet.instance.balance` param | Source of truth: `GET /device/info/$_deviceId` → `tokens`; synced in `wallet.dart:refreshWallet()` |
| **Right column** — chat icon + "36/5499 Payments" | `_smsStatus` field; set by `_loadSmsInfo()` in `_WalletStatusCardState` | Format: `used/total` SMS count via platform channel |
| **"1785059309817"** device ID + copy button | `deviceId: deviceId` param; copy via `Clipboard.setData` inside `_WalletStatusCardState` | `deviceId` fetched in `page3.dart:_fetchDeviceId()` |
| **Offline indicator** (hidden here = online) | `isOffline: Wallet.instance.isOffline` param | Shows italic "Offline · last known" under balance when true |
| **Left/right slot overrides** (Streaming page) | `leftSlotOverride` / `rightSlotOverride` params on `WalletStatusCard` | Used by Streaming page (Downloading/Completed counts); Regular page leaves these null |

### Process bar → `lib/page3.dart` · `_buildSwipePage()` ~line 639

| Visible element | Code location | Notes |
|---|---|---|
| **Back arrow (←)** | Left segment of the Back/Process pill container; `Navigator.pop(context)` on tap | Outer container = 1.5px border at 30%-opacity `#EC5D10` around solid fill (product_backlog.md §2) |
| **"Process"** label | `processLabel: 'Process'` passed to `_buildSwipePage()` at page3.dart:639 | Relabeled to `'Refresh'` on the Streaming swipe page (page3.dart:~649) |
| **Divider line** between segments | CSS/paint divider inside the pill container | Matches Back/Process design language (product_backlog.md §2, "match 2") |

---

## Screen B — Transaction item card (content row)

### Card → `lib/page3.dart` · `_buildPurchaseTransactionCard()`

| Visible element | Code location | Notes |
|---|---|---|
| **Gift icon** (box with ribbon) | `Icons.redeem` at page3.dart:1738 in `_iconForType()` | Rendered as thumbnail placeholder in the card's left column |
| **"Gift"** label under icon | `labelA = 'Gift'` at page3.dart:1175 | Set when `txn.category == 'gift'` or type maps to gift |
| **"1. admin gift"** title | Index prefix + `txn.item` (`'admin gift'`) | Index = position in the displayed transaction list (1-based) |
| **"26/7/2026"** date | Formatted `txn.createdAt` | Parsed from ISO string stored in SQLite `transactions.created_at` |
| **Orange progress bar** | `LinearProgressIndicator(value: progress)` at page3.dart:1111 | `progress = isGiftOrLoad ? 1.0 : remote?.progress` (line 1210); gift/load always 1.0 — but the bar may be visually clipped/styled |
| **"0st" top badge** | Column C top badge in `_buildPurchaseTransactionCard` | Fee = 0 tokens for gifts (documented: product_backlog.md §2 "top = fee (0st for gift/load)") |
| **"500st" bottom badge** | Column C bottom badge | `txn.amount = 500.0` — the token value of the admin gift |
| **Gray rounded card container** | Outer container of `_buildPurchaseTransactionCard` | Light background with rounded border; same container used for all Purchase/Gift/Credit rows |

---

## Data flow for the "1. admin gift" item

```
Backend (chainz2) → POST admin gift → device transaction record
  type: 'credit', amount: 500, item: 'admin gift', category: 'gift'

wallet.dart:refreshWallet()
  → GET /device/transactions/$_deviceId
  → syncs to local SQLite `transactions` table
  → _transactions updated in Wallet singleton

page3.dart:_fetchDatabaseRecords()
  → calls Wallet.instance.getTransactions()
  → filters / groups by type
  → passes List<Tx> to _buildPurchaseTransactionCard()

_buildPurchaseTransactionCard(txn, index: 1)
  → isGiftOrLoad = true (type == 'credit')
  → progress = 1.0
  → labelA = 'Gift'
  → topBadge = '0st' (fee)
  → bottomBadge = '500st' (amount)
```

---

## Observations / Gaps

| # | Observation | File | Action |
|---|---|---|---|
| 1 | Progress bar for gift/load is hardcoded to `1.0` but the screenshot shows it less than full width — this may be a styling artefact (bar width constrained by the column layout, not value) | page3.dart:1210 | Verify in live build; adjust column width if bar appears misleading |
| 2 | "Tweaker" label rendering path not yet confirmed — need to find the exact widget that conditionally shows it inside `_WalletStatusCardState` | wallet_status_card.dart | Search for `isTweaked` usage in the full widget build tree |
| 3 | The two green/yellow "Active" dots color meanings are undocumented | wallet_status_card.dart | Document: green = network connected? yellow = tweaked/pending? |
| 4 | `_smsStatus` reads "36/5499" — the 5499 limit looks like a platform cap, not a user-set limit | wallet_status_card.dart | Confirm whether this is the device SMS inbox count or an API quota |
| 5 | Phone number shown is the `deviceId`, not a real MSISDN — could be confusing UX | wallet_status_card.dart | Consider label change or masking if this surfaces to non-dev users |
| 6 | Type system sprint (20260723) is still in Proposal status — none of the wallet card text styles have been migrated to `AppTextStyles` yet | wallet_status_card.dart | Included in the type system pass P2 |

---

## Related sprint files

- `sprint_burst_20260723_type_system.md` — font/type scale proposal (includes wallet card in P2 pass)
- `product_backlog.md §1` — offline balance seeding (shipped 2026-07-07)
- `product_backlog.md §2` — Back/Process container language (shipped)
- `product_backlog.md §4` — Regular/Streaming/Tracking 3-page swipe (shipped)
- `sprint_burst_20260718.md` — Stream action button / display kiosk

---

## Next sprint candidates from this screen

1. **Confirm + document** the two Active dot colors (gap #3 above)
2. **Type system pass P2** — migrate wallet card text to `AppTextStyles` (unblocked once font confirmed)
3. **Gift progress bar UX audit** — verify the `1.0` value renders correctly at runtime (gap #1)
4. **Tweaker label widget trace** — find and document the exact conditional in `_WalletStatusCardState` (gap #2)
