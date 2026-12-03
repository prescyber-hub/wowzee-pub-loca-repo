# Sprint Burst: Zap Ecosystem Integration & Delivery Flow

**Date:** 2026-05-19  
**Author:** Code Analysis  
**Base Commit:** `cf42c35` — "pushing for robust testing on torr facility"  
**Status:** Implementation

---

## Zap Ecosystem End-to-End Flow

### 1. Customer Purchase → Delivery Created
- Customer buys item at L3 → purchase recorded in `Transaction` table with `category` (e.g. `pr.physical_plus`)
- Customer goes to Wallet listing (Page3)
- Transaction with `pu.physical_plus` / `pu.callback` / `pr.physical_plus` shows 🟠 **Delivery** button
- Pressing **Delivery** → `_handleDelivery()` → `POST /delivery` (chainz2) → creates `Delivery` record in `delivery_table`

### 2. Admin Dashboard → Assign Tweaker
- Admin views deliveries via `GET /admin/deliveries` (chainz2)
- Admin assigns a tweaker via `POST /delivery/{id}/assign-tweaker`
- This creates a **drop** transaction for the tweaker: `type='drop'`, `item='delivery_completion_{delivery_id}'`
- Backend: `chainz2/app.py` → `assign_tweaker_to_delivery()` at line ~2690

### 3. Tweaker Wallet → Delivery Button
- Tweaker sees "Drop Task" transaction in wallet listing (Page3)
- Drop transaction needs **Delivery** button → navigates to Page8 (zap interface)

### 4. Zap Interface (Page8) → Initiate + Complete
- Both customer & tweaker see Page8 with ping/pong + zap buttons
- **Tweaker** presses "Initiate Zap" → `POST /delivery/{id}/zap` with `action=initiate_zap`
- **Customer** presses "Complete Zap" → `POST /delivery/{id}/zap` with `action=complete_zap`
- **Tweaker** presses "Accept Zap" → `POST /delivery/{id}/accept_zap`
- Backend credits: Customer gets **5 ST**, Tweaker gets **3 ST**

### 5. Crediting
- Backend: `accept_zap` in `chainz2/app.py` line ~2299
  - Creates `Transaction` with `type='zap_completion_customer'` (5 ST)
  - Creates `Transaction` with `type='zap_completion_tweaker'` (3 ST)
  - Marks delivery status = `complete`, `zapped = 1`

---

## Implementation Tasks

### ✅ Task 1: Delivery Model — category column (DONE)
**File:** `../chainz2/models.py` (Delivery class)
```python
category = Column(String(100), default=None)
```
Already implemented in previous sprint.

### ✅ Task 2: create_delivery endpoint — accept category (DONE)
**File:** `../chainz2/app.py` (create_delivery)
- Accepts `category` from Flutter payload
- Maps both `transaction_id`→`txn_id`, `item`→`item_title`
- Stores `category` on Delivery record

### ❌ Task 3: Admin deliveries endpoint — add missing fields
**File:** `../chainz2/app.py` (admin_deliveries at line 2272)
**Missing from response:** `item_title`, `txn_id`, `category`, `amount`
**Action:** Add these fields so admin dashboard can display a full delivery datatable.

### ✅ Task 4: Drop transaction — Delivery action button
**File:** `lib/page3.dart`
**Implemented:** Drop transactions (`txn.type == 'drop'`) show "Drop Task" type and have a **Delivery** button that navigates to `Page8` (zap interface) with the delivery ID parsed from `txn.item` field using regex `delivery_completion_(\d+)`.

### ✅ Task 5: Page8 Zap Interface (EXISTS)
**File:** `lib/page8.dart` (1176 lines)
- Full zap UI already exists: ping animations, initate zap, complete zap, accept zap
- Both customer & tweaker can use this interface

### ✅ Task 6: Zap Endpoints in Backend (EXIST)
**Files:** `../chainz2/app.py`
- `POST /delivery/{id}/zap` — initiate_zap / complete_zap
- `POST /delivery/{id}/accept_zap` — tweaker accepts, credits both parties
- `POST /delivery/{id}/assign-tweaker` — creates drop transaction for tweaker

---

## Zap Crediting Details

From `chainz2/app.py` → `accept_zap()`:
| Participant | Amount | Transaction type |
|------------|--------|------------------|
| Customer | **5 ST** | `zap_completion_customer` |
| Tweaker | **3 ST** | `zap_completion_tweaker` |

Flow: Tweaker initiates → Customer completes → Tweaker accepts → **Both credited**

---

## Current Gaps

1. **`GET /admin/deliveries` response** missing: `item_title`, `txn_id`, `category`, `amount` - Backend task only

---

## Summary

| Task | Status | Implementation |
|------|--------|---------------|
| Task 1 | ✅ | Delivery model category column |
| Task 2 | ✅ | create_delivery endpoint accepts category |
| Task 3 | ❌ | Backend: admin_deliveries missing fields |
| Task 4 | ✅ | Drop transaction Delivery button → Page8 zap interface |
| Task 5 | ✅ | Page8 zap interface exists |
| Task 6 | ✅ | Zap endpoints exist in backend |
| Task 7 | ✅ | Production-ready filter - show all items, disable non-ready purchases |
| Task 8 | ✅ | TV show multi-episode selection from meta['episodes'] |
| Task 9 | ✅ | Duplicate delivery prevention, location handling |

---

## New Task: L3 Listing - Production Ready Filter

### ✅ Task 7: L3 listing — show all items but disable purchase for non-production-ready
**File:** `lib/page1_l3.dart`
**Changed approach:** Instead of filtering items on backend, show all items but:
- Parse `production_ready` field from `meta` or root JSON
- Display "Coming Soon" button (disabled) for non-production-ready items
- Show "Purchase" button only for production-ready items
- Block purchase flow in `_handleItemSelect()` and `_purchaseSelectedEpisodes()` if not production-ready

**Implementation:**
- Added `productionReady` bool field to `L3Item` model
- Parse from `json['production_ready']` in `fromJson` factory
- Conditional button rendering in `_buildItemCard()` using `if (item.productionReady)`
- Early return with snackbar message in `_handleItemSelect()` and `_purchaseSelectedEpisodes()`

---

## New Task: Entertainment TV Shows - Multi-Episode Selection

### ✅ Task 8: TV Shows (ent.tv_shows) — multi-episode selection before purchase
**File:** `lib/page1_l3.dart`
**Implementation:**
- For items in `ent.tv_shows` category, pressing an item shows episode selection interface
- Displays title of show, list of selectable episodes with episode_id and title
- Selected count tally: `[count] × [unit price] ST = [total] ST`
- Purchase button with `[← Back, Purchase ]` layout
- Total calculation: If 3 episodes selected at 50st each → total = 150st
- Episodes parsed from `meta['episodes']` JSON column in database (not separate endpoint needed)

---

## New Task: Wallet Transactions - ID Matching & Duplicate Delivery Fix

### ✅ Task 9: Wallet transactions — match backend transaction ID, fix duplicate deliveries
**File:** `lib/page3.dart`
**Implemented:**
1. **Duplicate delivery prevention** - In `_handleDelivery()`: Checks if delivery already exists via GET `/delivery?transaction_id={txnId}` before creating new delivery
2. **Location handling** - Gets location from ActivationManager, sends lat/lon in POST payload
3. **Transaction ID consistency** - `transactionId` from backend is used in UI via `Tx.transactionId` field