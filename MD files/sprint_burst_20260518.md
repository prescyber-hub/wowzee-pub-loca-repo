# Sprint Burst: Chain Activation Flow Recovery

**Date:** 2026-05-18  
**Author:** Code Analysis  
**Base Commit (working chain):** `3097622` — "positioning for LAN discover and chain flow"  
**Last Commit:** `cf42c35` — "pushing for robust testing on torr facility"

---

## 1. Chain Lifecycle Overview

The chain system allows **active users** to discover and activate **inactive/expired/fresh devices** on the same LAN via P2P sessions.

### Session States
| State | Code | Meaning |
|-------|------|---------|
| `pending` | — | Fresh install, no session exists |
| `active` | `Ac` | Session valid, 15/7/10 days remaining |
| `expired` | `Ex` | Session passed expiry |

### Duration Rules
| Event | Days | Trigger |
|-------|------|---------|
| First-time P2P activation | 15 | Active user chains a fresh device |
| Re-activation (expired) | 7 | Active user chains an expired device |
| Token/item purchase | +10 | Extends existing session |

### UI/UX Visibility Rules
| Device State | Visible Offers | Hidden Offers |
|-------------|---------------|---------------|
| **Chained** (active) | Session interface + **pr (Private/Haze)** + pu (Callback/Physical) + entertainment (Movies/TV) | — |
| **Unchained** (pending) | Session interface + pu (Callback/Physical) + entertainment (Movies/TV) | **pr (Private/Haze)** |
| **Unchained** (expired) | Session interface + pu (Callback/Physical) + entertainment (Movies/TV) | **pr (Private/Haze)** |

The core incentive: **Private delivery (pr.physical_plus / Haze) is only accessible to chained devices.** Unchained devices see public services and entertainment but cannot access private/X-products until an active user chains them.

---

## 2. What exists (working)

### Backend infrastructure — ✅ INTACT
- **`lib/services/session_manager.dart`** (457 lines) — Fully intact:
  - TTL constants (15/7/10 days)
  - DB schema: `active_sessions`, `transaction_log`, `session_events`
  - All methods: `initializeSession`, `processTransaction`, `getSessionState`, `getSessionStatus`, `reactivateSession`, `processP2PActivation`, `cleanupExpiredSessions`, `resetSession`

- **`lib/services/device_discovery.dart`** (528 lines) — Fully intact:
  - UDP listener on port 8441
  - Broadcast `MICRO_SERVER_DISCOVERY` every 2s
  - HTTP network scan (192.168.x.x subnets)
  - `activateDevice()` sends `POST /api/session/p2p-activate` to target
  - Stream-based UI updates via `devicesStream`

- **`lib/micro-server.dart`** — Session endpoints intact:
  - `POST /api/session/activate` (line 1042)
  - `POST /api/session/p2p-activate` (line 1045)
  - `POST /api/session/reset` (line 1048)
  - `GET /api/session/status/{device_id}` (line 1084)
  - `_processP2PActivation` at line 809
  - `_activateSession` at line 2867
  - `_getSessionStatus` at line 879

- **`lib/session_page.dart`** (1485 lines) — Fully intact:
  - Full UI for viewing sessions, discovering nearby devices, and activation

- **`lib/page1.dart` Layer2Page `_handleSelect`** — Navigation intact:
  - Private → `services: ['Haze']` → L3
  - Public → `services: ['Callback Services', 'Physical Services']` → L3
  - Entertainment → `services: ['Movies', 'TV Shows']` → L3

- **`lib/page1.dart` Chain button in Layer2Page (private)** — Navigation intact:
  - Navigates to `SessionPage` with current session state
  - Lines 266-275 (no-location mode) and 322-331 (location-set mode)

---

## 3. What's broken/missing (the gaps)

### 3.1 Session state filtering for offers — REMOVED
In commit `3097622`, the `offers` getter filtered delivery categories based on session state:
- `pending` or `expired` → **session + public + entertainment only** (private hidden)
- `active` → **all items visible** (private included)

**CURRENT STATE** (`lib/page1.dart` line 862): The offers getter returns **all delivery categories unconditionally**:
```dart
List<Map<String, dynamic>> get offers {
    return _deliveryCategories;
}
```
This means even devices with `pending`/`expired` sessions see **private delivery (Haze)**, defeating the entire chain incentive.

### 3.2 Session state is loaded but never used for filtering — DORMANT
`_loadSessionState()` at line 1144 correctly polls `SessionManager.getSessionState()` every 3 seconds and updates `_sessionState`. But `_sessionState` is never checked against `offers` to determine which items to show.

### 3.3 Chain button on L1 (Page1 main carousel) — BROKEN
The main page `Page1` class → `_handleSelect()` at line ~1193 exists but was written for the **old session-item model** where there was a session item in the carousel. The current `_deliveryCategories` only has 3 delivery items (private, public, entertainment) with no session item. The `_handleSelect` method checks for `isSessionItem` which no longer exists.

### 3.4 Private delivery visible without session — POLICY VIOLATION
The core chain incentive is: **unchained devices must not see private delivery (Haze/pr.physical_plus)**. Currently unchained devices see all 3 categories (private, public, entertainment) — policy requires private to be hidden.

### 3.5 Chain button in Page1(L1) vs Layer2Page(L2) — DUPLICATE/AMBIGUOUS
- L1 (Page1) has no chain functionality in the carousel
- L2 (Layer2Page) private category has a Chain button that navigates to SessionPage correctly
- But there's no UI trigger for the **active user to initiate chaining** (i.e., scan for nearby devices and activate them)

### 3.6 P2P client test script — REMOVED from repo
The `p2p_client.py` referenced in the analysis doc no longer exists in the working directory (was deleted in the latest commit).

---

## 4. Recovery Plan (Phased)

### Phase 1: Restore session-gated offers in Page1
**Goal:** Unchained devices see [session interface, pu (callback+physical), entertainment] — private (Haze) hidden. Chained devices see all.

**File:** `lib/page1.dart` → `Page1` class → `offers` getter  
**Change:**
```dart
List<Map<String, dynamic>> get offers {
    if (_sessionState == 'pending' || _sessionState == 'Ex') {
      // Unchained: show session + public + entertainment only (private hidden)
      return _deliveryCategories
          .where((cat) => cat['category'] != 'private')
          .toList();
    }
    // Chained: show all categories including private (Haze)
    return _deliveryCategories;
}
```

### Phase 2: Restore session item in carousel for pending/expired devices
**Goal:** Unchained devices see a session activation card in the carousel alongside pu and entertainment.

**File:** `lib/page1.dart` → `offers` getter  
**Logic:**
- If `pending` or `expired`, prepend a session activation card
- Carousel shows: [Session Activate] + [Public Delivery] + [Entertainment Delivery]
- Private delivery (Haze) is completely hidden from the carousel
- The session card guides users: "Network Activation Required — Ask a chained user to activate you"

### Phase 3: Verify Chain button in Layer2Page triggers SessionPage correctly
**File:** `lib/page1.dart` → Layer2Page Chain button handlers (private category)  
**Verify:**
- Chain button navigates to `SessionPage` with `currentSessionState`
- `SessionPage` uses `DeviceDiscoveryService` to discover and activate devices
- The flow: tap Chain → SessionPage opens → scans network → shows devices → user selects target → activates

### Phase 4: Ensure SessionPage is fully functional
**File:** `lib/session_page.dart`  
**Review required:**
- Does the discovery UI still work with current `DeviceDiscoveryService`?
- Does the activation flow correctly call `activateDevice()`?
- Are error states handled (no devices found, activation failure)?

### Phase 5: Verify micro-server endpoints on device
**Test commands on an Android device (via adb):**
```bash
# 1. Check micro-server status
adb shell "curl -s http://127.0.0.1:8440/api/status" | jq

# 2. Check session status
adb shell "curl -s http://127.0.0.1:8440/api/session/status/device_123" | jq

# 3. Test activation
adb shell "curl -s -X POST http://127.0.0.1:8440/api/session/activate -H 'Content-Type: application/json' -d '{\"device_id\":\"device_123\",\"activation_type\":\"first_time\"}'" | jq

# 4. Check session after activation
adb shell "curl -s http://127.0.0.1:8440/api/session/status/device_123" | jq
```

### Phase 6: Two-device E2E test
**Requires:** Two Android devices on same WiFi network
1. Install fresh APK on Device B (session = pending)
2. Device A has active session (chained previously)
3. Device A opens Private → Haze → taps Chain
4. Device A discovers Device B via UDP/HTTP scan
5. Device A activates Device B (15 days granted)
6. Verify Device B's session changes to active
7. Verify Device B can now see private delivery

---

## 5. Key Files & Their Status

| File | Status | Action Needed |
|------|--------|---------------|
| `lib/page1.dart` (Page1 offers) | Session gating removed | Restore filtering logic |
| `lib/page1.dart` (Page1 handleSelect) | Old session-item logic | Update for new flow |
| `lib/page1.dart` (Layer2Page Chain) | Navigates to SessionPage correctly | Verify in testing |
| `lib/session_page.dart` | Intact (1485 lines) | Review compatibility |
| `lib/services/device_discovery.dart` | Intact (528 lines) | Review compatibility |
| `lib/services/session_manager.dart` | Intact (457 lines) | No changes needed |
| `lib/micro-server.dart` session endpoints | Intact (lines 809, 879, 2867) | Verify on device |
| `lib/main.dart` | May need micro-server start verification | Check micro-server starts on boot |
| `p2p_client.py` | Deleted | Restore for testing |

---

## 6. Risks

1. **UDP on mobile**: RawDatagramSocket may not work on all Android devices / network configs
2. **Micro-server port 8440**: Must be verified as listening on the device
3. **Session DB migration**: If `session_manager.db` schema differs from what SessionPage expects
4. **Self-activation vs P2P**: The current `_activateSession` on the micro-server allows self-activation (any device can activate itself independently), bypassing the chain incentive — may need to be restricted to P2P only
5. **Session state polling**: `getSessionState()` is called every 3 seconds via timer — ensure this is efficient

---

## 7. Additional Tasks (2026-05-18)

### Task 1: L3 Item Listing UI Enhancements
**File:** `lib/page1_l3.dart`
**Changes:**
- Purchase button width: 90% of listing item width (currently 100%)
- Purchase button height: match top navigation button height (`vertical: 22.5` from L2/L3 navigation)
- Purchase button positioning: appears below description, with 16px spacing

### Task 2: Transaction Model Category Column
**File:** `lib/store.dart`
**Changes:**
- Add `category` column to `transactions` table schema
- Update `Tx` model to include `category` field
- Modify `onUpgrade` migration to add column for existing databases

### Task 3: Purchase Item with Category
**File:** `lib/wallet.dart`
**Changes:**
- Update `purchaseItem` method to accept and send `category` field
- Category mapping based on L3 service type:
  - `private` → `pr.physical_plus`
  - `public` + `callback` → `pu.callback`
  - `public` + `physical` → `pu.physical_plus`
  - `entertainment` → `ent.movies` or `ent.tv_shows`

### Task 4: Wallet Transaction Listing - Delivery Button
**File:** `lib/page3.dart`
**Changes:**
- Copy L3 item card design for transaction listing items (image, name, price, description layout)
- Show delivery button for categories: `pr.physical_plus`, `pu.physical_plus`, `pu.callback`
- On delivery button click: set transaction status to `pending` with visual feedback
- Add progress bar during backend update after purchase (in L3 `_handleItemSelect`)

### Task 5: Category-Based Action Buttons
**Categories requiring delivery button:**
| Category | Description | Delivery Button |
|----------|-------------|-----------------|
| `pr.physical_plus` | Private physical delivery | ✅ |
| `pu.physical_plus` | Public physical delivery | ✅ |
| `pu.callback` | Public callback services | ✅ |
| `ent.movies` | Entertainment movies | ❌ |
| `ent.tv_shows` | Entertainment TV shows | ❌ |

---

## 9. Purchase to Wallet Flow Chart (Mermaid)

```mermaid
flowchart TD
    A[START: Purchase\nlib/page1_l3.dart] --> B[CATEGORY SELECTION]

    B --> B1[private → pr.physical_plus\nDelivery Button]
    B --> B2[public + callback → pu.callback\nDelivery Button]
    B --> B3[public + physical → pu.physical_plus\nDelivery Button]
    B --> B4[entertainment.movies → ent.movies\nNo Delivery]
    B --> B5[entertainment.tv_shows → ent.tv_shows\nNo Delivery]

    B1 --> C[WALLET.purchaseItem\nlib/wallet.dart]
    B2 --> C
    B3 --> C
    B4 --> C
    B5 --> C

    C --> D[BACKEND API: POST /api/purchase\nPayload: device_id, item, amount, category]

    D --> E1[BACKEND DB\ntransactions table\n- category VARCHAR] & E2[LOCAL STORE.DART DB\nlib/store.dart]

    E1 <--> E2

    E2 --> F[TXN MODEL UPDATE\nlib/store.dart Tx class\n- category field added\n- toMap/fromMap updated]

    F --> G[WALLET LISTING\nlib/page3.dart]

    G --> H[TRANSACTION ITEM BUILDER\nListView.builder\nneedsDelivery = category in\npr.physical_plus, pu.physical_plus, pu.callback]

    H --> I{needsDelivery?}
    I -->|Yes - pr.physical_plus| J[DELIVERY BUTTON SHOWN\nAmount hidden]
    I -->|Yes - pu.physical_plus| J
    I -->|Yes - pu.callback| J
    I -->|No - ent.movies| K[NO DELIVERY BUTTON\nAmount shown]
    I -->|No - ent.tv_shows| K

    J --> L[_handleDelivery\ntxn\nlib/page3.dart line 892\n1. Validate transactionId\n2. POST /delivery\n3. Update status\n4. Show feedback]

    L --> M[Admin Dashboard\nDelivery Listing\n(Tweaker Assignment)]

    K --> N[END - Transaction Listed]

    style A fill:#4a90e2,color:#fff
    style J fill:#ec5d10,color:#fff
    style K fill:#666,color:#fff
    style M fill:#333,color:#fff
```

### Key Files Changed

| File | Changes |
|------|---------|
| `lib/store.dart` | - Line 22: database version 5<br/>- Line 100: category TEXT column<br/>- Line 214: ALTER TABLE migration<br/>- Line 306, 327, 338: Tx.category in model |
| `lib/page3.dart` | - Line 674-676: needsDelivery logic<br/>- Line 746-771: Delivery button rendering<br/>- Line 892-945: _handleDelivery method |
| `lib/wallet.dart` | - purchaseItem() sends category field |

---

## 10. Test Commands Reference

```bash
# Check if micro-server is running and listening
adb shell "netstat -an | grep 8440"

# Direct curl to local micro-server
adb shell "curl -s http://localhost:8440/api/status"

# Check session DB contents on device
adb shell "run-as com.example.loca_v6 cat databases/session_manager.db | xxd | head -20"

# Force session reset for testing
curl -s -X POST http://localhost:8440/api/session/reset \
  -H "Content-Type: application/json" \
  -d '{"device_id": "device_1778760324024"}'