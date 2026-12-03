# Sprint Burst: Revise Figma Design Language + Reduce Wallet Scroll
**Date:** 2026-07-19
**Status:** ✅ Done
**Base commit:** d206cd5582c89fa01c0f22e17ae497bf73cfb91e

---

## Transaction Item — Referenced Design & Implementation

### Design source
Figma file `DNWOBWhpm9VyT6au5JW04W`, node `1843:153` (readable via the Figma connector).

### 8 transaction types rendered through one card

| # | Type | `Tx.type` | `Tx.category` | Thumb | Action button | Status track |
|---|------|-----------|---------------|-------|---------------|--------------|
| 1 | Load | `purchase_token` | — | hidden | none | none |
| 2 | Gift | `credit` | — | hidden | none | none |
| 3 | Drop Task | `drop` | — | shown | **Delivery** | none |
| 4 | Private Delivery | `debit` / `item_purchase` | `pr.physical_plus` | shown | **Delivery** | none |
| 5 | Public Physical | `debit` / `item_purchase` | `pu.physical_plus` | shown | **Delivery** | none |
| 6 | Callback | `debit` / `item_purchase` | `pu.callback` | shown | **Delivery** | none |
| 7 | Movie | `debit` / `item_purchase` | `ent.movies` | shown | Start / Downloading / Play / Retry | progress bar |
| 8 | TV Show | `debit` / `item_purchase` | `ent.tv_shows` | shown | Start / Downloading / Play / Retry | progress bar |

### Card anatomy (Figma tokens)
- Card fill: `#F8EEE4` beige, `borderRadius: 16`
- Thumb: `72×72`, `borderRadius: 8`, placeholder `#D9D9D9`, no border
- Layout: `[thumb + category beneath] [numbering. LabelB / description / status track] [badges]`
- Numbering precedes LabelB: `"${index + 1}. $labelB"`
- Single full-width action button **below** the card (sibling, not nested): `height: 56`, `#EC5D10`, black label, `borderRadius: 16`
- Badges: `40px` orange circle, black text. `topBadge` = fee (when `fee > 0`), `mainBadge` = `amount + fee` total (or `amount` alone)
- Progress track: `LinearProgressIndicator`, `minHeight: 6`, `backgroundColor: #D9D9D9`, `valueColor: #EC5D10`

### Implementation files
| File | Role |
|------|------|
| `lib/page3.dart` | `_buildDesignCard`, `_buildTransactionListItem`, `_singleActionButton`, `_badge`, `_thumb`, `_remoteState`, `_categoryLabel`, `_rowDescription` |
| `lib/store.dart` | `Tx` model (`fee` field added in this sprint), DB migration v7→v8 |
| `lib/services/torrent_download_service.dart` | `DownloadRecord` + `DownloadState` driving ENT action labels/progress |

### Garage mode prototype rows
`_generateGarageModeTransactions()` synthesizes 8 rows with sample fees:
- Drop Task: `amount: 20, fee: 2`
- Private Delivery: `amount: 120, fee: 6`
- Callback: `amount: 80, fee: 4`
- ENT rows: `_garageEntSetupTxnId`, `_garageEntDownloadTxnId`, `_garageEntDownloadingTxnId`, `_garageEntPlayTxnId` (static preview)

---

## Change 1: Populate second badge (topBadge)

**Problem:** `d206cd5` left `topBadge` null because "Figma's second badge ('5st') has no data source in Tx".

**Fix:**
- Added `fee REAL DEFAULT 0` column to `transactions` table (`lib/store.dart`, DB version 7→8).
- `Tx.fee` field with `toMap`/`fromMap`, backward-compatible default `0.0`.
- `_buildTransactionListItem` now sets `topBadge` to `'${txn.fee}st'` when `fee > 0`.
- `mainBadge` shows `amount + fee` total when fee exists.
- Garage mode assigns sample fees so the two-badge anatomy renders in prototyping.

---

## Change 2: Fix accent color drift

**Problem:** `d206cd5` used Figma's exact `#EC5D0F`; the rest of the app uses `#EC5D10`.

**Fix:** `_kAccent` changed from `Color(0xFFEC5D0F)` → `Color(0xFFEC5D10)` in `lib/page3.dart:865`.

---

## Change 3: Reduce wallet scroll from 3 to 2

**Problem:** Wallet interface had 3 swipe pages: Regular, Streaming, Tracking (placeholder).

**Fix:**
- Removed Page 3 (Tracking) from `PageView` in `lib/page3.dart:621-693`.
- `_buildPageDots()` now renders `List.generate(2, ...)` instead of `3`.
- Updated comments: "Regular / Streaming horizontal swipe pages" (was "Regular / Streaming / Tracking").

Result: user swipes between **Default** (Regular) and **Streaming** only.

---

## Verification

- [x] `flutter analyze lib/page3.dart` — no new errors
- [x] `flutter analyze lib/store.dart` — no new errors
- [x] DB migration: version 7→8 adds `fee` column with `DEFAULT 0`
- [x] Backward compatibility: existing `Tx` rows deserialize with `fee: 0.0`
- [x] PageView now has exactly 2 children; dots match

---

## Open Items

- Backend API must populate `fee` on purchase transactions for the second badge to show real data in production.
- Figma's Inter font vs app's Poppins — left as Poppins per standing decision.
- Garage mode sample fees are illustrative; real fee calculation policy TBD.
