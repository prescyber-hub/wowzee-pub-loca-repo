# Sprint Burst: L3 Listing UX Improvements & Build Fixes

**Date:** 2026-05-20  
**Author:** Code Analysis  
**Status:** Implementation Complete

---

## Task 1: Fix L3 Back Navigation Intelligence

### Problem
The back button (`_goToPreviousPage`) used a `_backPressCount` hack: double-press to exit to L2, single-press for page navigation. This was unintuitive — after navigating forward and pressing back, it would require 2 presses to go to L2 even when at page 0.

### Fix
Replaced with a clean `_goBack()` method:
- If `_canGoBack` is true (page > 0) → go to previous page
- If `_canGoBack` is false (at page 0) → `Navigator.of(context).pop()` to return to Layer 2
- Removed the `_backPressCount` state variable entirely
- Removed the double-press timeout logic

**File:** `lib/page1_l3.dart`

---

## Task 2: Reposition Search FAB to 3/4 View Height

### Problem
The search FAB was docked at `FloatingActionButtonLocation.startDocked` (bottom-left corner), which could overlap with bottom CTA bars and be hard to reach.

### Fix
Replaced the `floatingActionButton` property with a `Positioned` widget inside a `Stack`:
- Using `Positioned(left: 16, top: screenHeight * 0.75 - 28)` to place it at 75% of the visible viewport height
- The `-28` accounts for half the FAB height (56px/2) to center it at the 3/4 mark
- No longer uses the Scaffold's built-in FAB slot since we need custom positioning

**File:** `lib/page1_l3.dart`

---

## Task 3: Dynamic / Live Search (Remove Search Button)

### Problem
The search dialog had a "Search" button that the user had to press to apply the query. This was two-step friction.

### Fix
Changed to real-time/live search filtering:
- `_searchController` now has a `listener` via `addListener(_onSearchChanged)` in `initState()`
- `_onSearchChanged()` updates `_searchQuery` and `_showSearchActive` on every keystroke, resetting to page 0
- The search dialog `TextField` uses `onChanged:` callback that calls `setState` directly for real-time updates on the search results while the dialog is open
- Removed the separate "Search" TextButton — the dialog now has a single orange "Search" button that closes the dialog (the filtering is already live)
- Removed the `_searchFocusNode` that was left over

**File:** `lib/page1_l3.dart`

---

## Task 4: Replace Cancel Button with Project-Design Button

### Problem
The search dialog had a standard grey `TextButton` for "Cancel" which didn't match the project's visual design (orange rounded Purchase-style buttons).

### Fix
Replaced the entire dialog layout:
- Used `Dialog` with `backgroundColor: Colors.white`, `borderRadius: BorderRadius.circular(16)` instead of plain `AlertDialog`
- Title styling matches project: orange `#FF6200` bold text
- TextField uses project orange focus border and search icon prefix
- The old two-button layout (Cancel/Search) replaced with a single full-width orange **Search** button matching the Purchase button design: `backgroundColor: #FF6200`, `foregroundColor: Colors.white`, `borderRadius: 12`, `padding vertical: 16`
- The search is live — closing the dialog simply dismisses it (the filter is already applied in real-time)

**File:** `lib/page1_l3.dart`

---

## Task 5: Clear Button at Bottom When Search Active

### Problem
After searching, there was no way to clear the search filter and return to the full item list without reopening the search dialog.

### Fix
Added a bottom CTA bar that appears when `_showSearchActive` is true (and not in episode selection, loading, or error states):
- Design matches the L2 bottom button group: orange bordered container with **[Back ←, Clear]** buttons in 1:4 flex ratio
- **Back arrow** navigates to previous page
- **Clear** button calls `_clearSearch()` which clears the `_searchController`, resets `_searchQuery` to empty, sets `_showSearchActive = false`, and resets pagination to page 0
- The list view padding was increased to `EdgeInsets.fromLTRB(16, 16, 16, 120)` to provide space for this bottom bar

**File:** `lib/page1_l3.dart`

---

## Task 6: Build Fix (OpenJDK 17 C2 JIT Crash on Sandy Bridge)

### Problem
`flutter build apk --release` failed with:
1. `SIGSEGV` in `Matcher::xform()` (C2 JIT compiler) — OpenJDK 17.0.18 crashes when generating optimized code for the older i5-2500 Sandy Bridge CPU
2. After disabling C2, the serial GC (`UseSerialGC`) crashed with `MarkSweep::follow_stack()` SIGSEGV
3. Kotlin daemon also crashed because it spawns its own JVM with the same issues

### Fix
Configured `android/gradle.properties`:
- Disabled C2 tier with `-XX:TieredStopAtLevel=1` (use C1/client compiler only)
- Switched from serial GC to parallel GC with `-XX:+UseParallelGC` (serial GC also crashed on this CPU)
- Added `kotlin.daemon.jvmargs` with the same C1-only + parallel GC flags
- Reduced heap for Kotlin daemon to 1024m

**File:** `android/gradle.properties`

---

## Task 7: Episode Selection on Same Card Interface for TV Shows

### Problem
Selecting a `tv_show` (e.g. with episodes) in the L3 listing replaced the entire card list with a standalone `_buildEpisodeSelection` Column. This had its own title + episode ListView + tally + basic button row, breaking consistency with the tv_show listing cards produced by `_buildItemCard` (white rounded-16 shadow cards containing title, price, description, and the project button group style).

### Fix
- Refactored the episode UI into `_buildEpisodeCard(L3Item, Color)` that uses the **exact same card container** as `_buildItemCard`: white background, 16px border-radius, subtle shadow, 12px padding.
- The episode selector now lives inside the same `ListView` that renders all tv_show listing cards. When `_showEpisodeSelection` is active for a selected item, the ListView renders exactly one card — the focused episode card for that tv_show.
- Card content houses exactly the requested elements:
  - Title (matching listing card title style) + per-episode price line
  - Constrained-height scrollable episode listing (selectable rows with check state, title, optional description, price)
  - Total tally box (`N × price ST = total ST`)
  - Bottom button group `[<-, Purchase]` implemented with the identical project-style orange-bordered container + split white-divider buttons used for the top nav and the Clear search bar
- Updated the main content conditional and dynamic padding in `build()`.
- `_goBack()` now exits episode selection mode first (so top/back buttons and any clear bar behave intuitively).
- Selection logic (`_toggleEpisodeSelection`, `_handleItemSelect` for `ent.tv_shows` with episodes, `_purchaseSelectedEpisodes`), state, and purchase/checkout flow unchanged.
- All other categories and tv_show items without episodes continue to render the original `_buildItemCard` unchanged.

**File:** `lib/page1_l3.dart`

---

## Task 8: Per-Episode Separate Transactions for TV Show Purchases

### Problem
When purchasing multiple episodes for a tv_show (e.g. 3 episodes), the code called `purchaseItem` once with a bundled title "(N episodes)", `totalPrice`, and the full `episodes` list. This resulted in a **single** transaction record (backend + local wallet txn via `addTransaction`), so the wallet listing (in Page3 transactions view) showed only one entry for the whole bundle. Each episode was not treated as an individual item with its own pricing.

### Fix
- Refactored `_purchaseSelectedEpisodes()` to loop over each selected episode and invoke `wallet.purchaseItem(...)` **separately** for every episode:
  - `item`: `"${showName} - ${episode.title}"` (distinct per-episode listing)
  - `token_cost`: `unitPrice` (the show's price per episode)
  - `category`: `'ent.tv_shows'` (matches other tv_show purchases and `ent.tv_show*` pattern)
  - `episodes`: `[singleEpisodeId]` (granular)
- Pre-check still uses `totalPrice` for balance, but each successful call creates its own backend txn + local `addTransaction` debit of exactly `unitPrice`.
- Summary `itemForCheckout` (for the Page3 receipt screen) remains one entry with bundle title + total + note, but the **wallet transactions list** now contains N separate "Purchase" rows (one per episode).
- Result: selecting and successfully purchasing 3 episodes produces **exactly 3 new tx listings** in the wallet interface, each as a single item with its own pricing under category `ent.tv_shows`.
- The "Processing purchase..." modal (`showDialog` + `barrierDismissible: false`) is shown **before** the loop and remains active for the entire duration of the sequential per-episode `await wallet.purchaseItem(...)` calls. It is only dismissed (`Navigator.pop()`) after the loop completes (or in the `catch` on error).

**File:** `lib/page1_l3.dart`

This completes the episode purchase flow to match the per-item transaction requirement. The processing modal stays up for the full batch.

---

## Build Verification

```
✓ Built build/app/outputs/flutter-apk/app-release.apk (105.4MB)
```

APK builds successfully after all fixes.

---

## Summary of Changes

| # | Task | Status | File |
|---|------|--------|------|
| 1 | Intelligent back navigation | ✅ | `lib/page1_l3.dart` |
| 2 | Search FAB at 3/4 view height | ✅ | `lib/page1_l3.dart` |
| 3 | Dynamic/live search filtering | ✅ | `lib/page1_l3.dart` |
| 4 | Project-design close button | ✅ | `lib/page1_l3.dart` |
| 5 | Clear button at bottom | ✅ | `lib/page1_l3.dart` |
| 6 | JVM build crash fix | ✅ | `android/gradle.properties` |
| 7 | Episode selection on tv_show listing cards | ✅ | `lib/page1_l3.dart` |
| 8 | Per-episode separate txns (each as single item @ unit price, ent.tv_shows) | ✅ | `lib/page1_l3.dart` |
| 9 | Discovery & documentation of zap pages (Page8 + related) for deletion | ✅ | (docs only - no code changes) |

---

## Task 9: Discovery of Zap Pages for Deletion (Page 8 + Related)

**Date of Discovery:** 2026-05-21

### Objective
Identify and fully document all Flutter UI "zap pages" (starting with Page 8 and related "*?") prior to any deletion or code changes, per sprint process.

### Discovery Process
- `glob`: `lib/page*.dart` + `**/zap*.dart`
- `grep`: "zap|Zap|Page8|Page10|zap_peer_selection_modal" (case-sensitive + imports)
- Line counts via `wc -l`
- Cross-reference navigation and imports
- Read key sections of candidate files (headers, class defs, navigation comments)

### Files Identified as "Zap Pages" (UI Layer)

1. **lib/page8.dart** (1209 lines)
   - Main "Zap" delivery completion interface.
   - Complex animated retro map UI for tweaker ↔ customer "ping" and mutual "zap" confirmation to finalize deliveries (physical+ or drop tasks).
   - Features: hold-to-ping, radiate animations, location tracking, zap button states, backend calls to `/delivery/{id}/zap` and `/accept_zap`.
   - Receives `itemTitle`, `amount`, optional `txnId` / `existingDeliveryId`.
   - Actively referenced and navigated to from other pages.

2. **lib/page10.dart** (1218 lines)
   - Advanced/alternative delivery zap interface (heavily tweaker-oriented).
   - Contains extensive code duplication from Page8 (comments explicitly say "EXACTLY like Page8's retro interface", copies `_buildRetroInterface()`, `GridPainter`, ping animations, etc.).
   - Adds its own zap state machine (`zapStatus`, `_handleZap`, `_acceptZap`, `_checkZapStatus`).
   - Imports and uses `widgets/zap_peer_selection_modal.dart`.
   - **Status: Dead / unused code** — zero external imports or `Navigator.push(..., Page10(...))` anywhere in the project.

3. **lib/widgets/zap_peer_selection_modal.dart** (455 lines)
   - Reusable modal for discovering and selecting peer devices to "zap" during a delivery.
   - Only consumed by page10.dart (via `import 'widgets/zap_peer_selection_modal.dart';`).
   - Performs network peer discovery + backend zap initiation for a given `deliveryId`.

**Total lines to be removed (UI only):** ~2,882 LOC

### Related References (Documented for Later Cleanup — Do Not Touch Yet)
- **lib/page1.dart**: `import 'page8.dart';` + navigation logic to Page8 for deliveries.
- **lib/page3.dart**: `import 'page8.dart';` + **multiple** `MaterialPageRoute(builder: (context) => Page8(...))` calls (for drop tasks, tweaker delivery, customer flows, location prompts).
- Server-side zap logic (intentionally **not** included for deletion in this task): heavy implementation in `lib/micro-server.dart` (`_handleZap`, `_handleZapComplete`, `_zapPairs`, `_zapActivities`, delivery zap flows, backend notifications).

### Decision & Next Steps (Documented Only)
- These three files constitute the complete "zap pages" layer (Page 8 + related).
- After this documentation task, subsequent steps will:
  1. Delete the three files.
  2. Remove all imports + navigation sites in page1.dart and page3.dart.
  3. Clean any dead references.
- Zap server endpoints in micro-server.dart left for separate future decision (they power the current delivery flow).

**Files to Delete (once documented and approved):**
- `lib/page8.dart`
- `lib/page10.dart`
- `lib/widgets/zap_peer_selection_modal.dart`

**Status:** Discovery & documentation complete. No code touched.

---

### Execution (2026-05-21)

- Deleted the 3 files:
  - `lib/page8.dart`
  - `lib/page10.dart`
  - `lib/widgets/zap_peer_selection_modal.dart`

- Updated code:
  - Removed broken imports from `lib/page1.dart` and `lib/page3.dart`.
  - Cleaned all `Navigator.push(..., Page8(...))` calls and related logic in `page3.dart` (including in `_performCheckout` and `_handleDelivery`).
  - In wallet transaction interface (page3.dart transaction list):
    - For categories matching `*physical_plus` and `*.callback` (the main purchase transactions), the "Delivery" button is still rendered but **pressing it does nothing** (early return in `_handleDelivery`).
    - Drop transactions also now show a message that the interface was removed (no crash).
  - `_handleDelivery` simplified to a safe no-op for the affected transaction types.
  - No other wallet UI changes needed.

- The zap-based delivery completion flow (P2P mutual "zap" via Page8) is fully removed from the client UI.

**Wallet / Transactions impact:**
- `pr.physical_plus`, `pu.physical_plus`, `pu.callback` transactions in the wallet list: Delivery button is inert.
- App remains compilable and functional.

---

### Episode Card UI Polish (L3 tv_shows) - 2026-05-21

In `lib/page1_l3.dart` → `_buildEpisodeCard` (the in-list card used when selecting episodes for `ent.tv_shows` items):

- Lower button bar `[<-, Purchase]` now uses `vertical: 22.5` padding (exact match to the tall "Purchase" button height in regular `_buildItemCard` tv_show listings). Divider height increased to 58.0 for visual alignment.
- Totalling interface given matching vertical padding/weight (`vertical: 11`) for consistent height with the purchase area in original item cards.
- Title block `[title, $X ST per episode]` is now centered (with `textAlign`).
- Each episode row now shows `episode.id` immediately before the select radio/check icon (leading position).

These tweaks improve visual consistency between the episode selector card and the standard tv_show item cards in the L3 listing.

**File:** `lib/page1_l3.dart`

---