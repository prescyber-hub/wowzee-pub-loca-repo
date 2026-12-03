# Product Backlog

Cross-feature upcoming work, tracked separately from the per-sprint
`sprint_burst_*.md` follow-up logs (which document what was actually done,
in the order it happened). This file is for things that are planned but
not yet started.

---

## 1. Wallet: show last-known balance while offline, instead of the 1000 default

**Status:** Implemented (2026-07-07).

**Original problem** (kept for context): `lib/wallet.dart` initialized
`_balance` to a hardcoded `1000`, and `init()`/`_registerWithServer()`
never fell back to a persisted value on a cold-start-while-offline — so
the "1000" a user saw offline wasn't a synced or historical figure, just
the class field's unset default.

**What changed:**
- `lib/wallet.dart`:
  - `init()` now seeds `_balance` from the local device-token DB record
    (`getDeviceByDeviceId`) or, failing that, the `SharedPreferences`
    `"balance"` mirror already written by `_persist()` — *before* touching
    the network. A real, previously-synced figure is on screen immediately
    on cold start, online or not. Only a genuinely brand-new device (no
    local record, nothing in prefs) falls through to the `1000` default.
  - Added `bool isOffline` (with getter) to `Wallet`, flipped `true` on any
    registration/refresh failure (`_registerWithServer`'s failure branch +
    catch, `refreshWallet`'s failed balance-fetch branch + catch) and back
    to `false` on the next successful sync — each transition calls
    `notifyListeners()`.
- `lib/widgets/wallet_status_card.dart` — new `isOffline` param; when true,
  shows a small "Offline · last known" italic line under the balance
  figure so it's visibly a stale/local number, not implied to be current.
- `lib/page3.dart` — passes `Wallet.instance.isOffline` through to
  `WalletStatusCard` (already listening via the existing
  `Wallet.instance.addListener(_updateUI)`, so this needed no new wiring).

**Not done / follow-up candidates:**
- No visual "reconnected" transition (e.g. a brief highlight) when
  `isOffline` flips back to `false` — currently just a plain rebuild.
- `page1_l3.dart`/`page5.dart` read `wallet.balance` directly for
  price-gating; they weren't touched, since those spots don't render an
  offline indicator today and gating on a stale-but-real balance is
  arguably correct behavior anyway (better than gating on 1000).

---

## 2. Transaction-item action buttons: adopt the Back/Process container language

**Status:** Planned — design language agreed, no code changed yet.

**Reference language** (from the wallet card's Back/Process button group,
`lib/page3.dart` ~line 572): one outer container acting as a single pill —
1.5px border at 30%-opacity accent (`#EC5D10`) around a solid `#EC5D10`
fill inset at a slightly smaller radius — with the actual `ElevatedButton`s
inside flattened to invisible (`transparent` background, `elevation: 0`,
no shadow), so all the visual weight comes from the shared container
rather than each button.

**Target:** `_actionButton` in `lib/page3.dart` (Remote/Start/Play/Retry —
the single action shown per transaction row depending on
`DownloadState`), used in both its 28px trailing-pill and 40px full-width
bar modes.

**Decisions:**
- ~~Keep semantic per-state color (purple = Remote/Start/downloading,
  green = Play, red = Retry) — not unified to one accent color.~~
  **Superseded (2026-07-07):** standardized to the single standard orange
  (`#EC5D10`) across all Remote-family states and Delivery — color no
  longer carries state meaning; icon/label do that job instead.
- **Two-segment split — confirmed ("match 2").** Superseding the original
  "no divider for now" call below: a hand-drawn spec (phone mockup +
  "Action BTN", labeled `[2 process]`) confirmed this should be a genuine
  two-segment pill matching Back/Process exactly — divider included — not
  a single-segment refresh. What the second segment actually *does* per
  state is still open (see the open question at the end of this item).
  ~~No divider/two-segment split for now. The divider in Back/Process
  exists because two actions sit side-by-side simultaneously. Transaction
  rows currently show exactly one action at a time per `DownloadState` —
  there's nothing to divide yet.~~ (superseded)
- **Border + flatten only:** add the thin outer border (state color at
  ~30% opacity) and inset solid fill, drop `ElevatedButton`'s default
  shadow/elevation, keep existing per-mode sizing (28px / 40px heights,
  existing font sizes) rather than adopting Back/Process's own padding
  values — those were tuned for the wallet card's specific proportions,
  not transferable as literal numbers.

**Open question carried forward:** what the second segment actually is —
options discussed: same second action for all 5 buttons (e.g. a
"Details" segment), a state-specific pairing per button, or specifically
attached to Play only. Not yet decided.

**Two-segment split — implemented (2026-07-07).** Resolves the open
question above: went with "same second action for all buttons" — a
**Details** segment (info icon, 20%) paired with the existing primary
action (80%), split by a white divider, matching Back/Process's exact
ratio and chrome. Details opens a bottom sheet with the transaction's own
data (item, type/category, amount, date, transaction ID) — a `txn` param
threaded through all 7 `_actionButton` call sites to supply it. Compact
28px trailing-pill mode deliberately NOT split (too narrow for two real
tap targets); only the fullWidth "Action Area" got the treatment.
Border/flatten/dimension chrome applied to `_actionButton`'s fullWidth
mode ("Action Area") — 1.5px border at 30%-opacity of the button's own
semantic color around a solid inset fill, elevation/shadow removed,
height bumped 40→56 to sit closer to Back/Process's own proportions.
Per-state color kept (not unified), matching the standing decision above.
**Still not implemented:** the two-segment divider itself — this pass
only did the single-segment chrome; the "what's the second segment"
question above is still open and needs answering before that part lands.

Also **generalized the purchase-card component beyond just Purchase
rows**: in garage mode, the first 3 rows (Credit/Gift/Drop Task) now
render via `_buildPurchaseTransactionCard` instead of the generic tile,
via a new `typeLabel` param so they show their real type instead of a
hardcoded "Purchase" subtitle. Scoped to garage mode only — real
production card-selection logic (`isPurchase` check) is unchanged.

**Reading the sketch involved some judgment calls — flag if any are
wrong:**
- Treated "number" (top-left) and the existing index-number text as the
  same element — no change made there, already present.
- Treated "Label 1" (under the thumbnail in the sketch) as a wireframe
  annotation naming the thumbnail box itself, not a new visible caption
  to add underneath it — nothing added there. If a real under-image
  caption was intended, that's still outstanding.
- Treated "Label 2"/"Label/kept 3" as the existing title + type-subtitle
  two-line stack next to the thumbnail (subtitle now uses `typeLabel`
  instead of always "Purchase" — see above).
- Treated the circled "Action"/amount badge (top-right in the sketch) as
  already matching the existing amount pill at the end of the header
  row — no repositioning done, since row-end already lands near the
  top-right visually. If a literal floating corner badge (overlapping
  the thumbnail/border) was intended instead, that's a real layout change
  not yet made.

---

## 3. "Garage mode": autogenerate customer-focused transaction items for design prototyping

**Status:** Shipped — first iteration (2026-07-07).

**Purpose:** let the transaction-list design work (item #2 above, and
future iterations) be visually tested against every transaction
type/category without depending on real backend/local-DB data. When
running normally in production, real data is pulled from the backend
exactly as today — this is purely a prototyping toggle, not a new runtime
mode for end users.

**How to turn it on:** set `AppConfig.MODE = 'garage'` in
`lib/config/app_config.dart` (stays `'prod'` by default — this is opt-in
for prototyping, not shipped live). Everything else in the app (network
calls, wallet, etc.) behaves normally; only Page3's transaction list is
affected.

**What shipped:**
- `lib/config/app_config.dart` — added `AppConfig.isGarageMode` (`MODE ==
  'garage'`). `MODE`'s existing dev/prod/tunnel switch already has a
  `default:` branch, so `'garage'` falls through to the prod backend URL
  harmlessly — no crash, just unused in this mode.
- `lib/page3.dart` — `_fetchDatabaseRecords()` now checks
  `AppConfig.isGarageMode` first and, if true, skips the backend/local-DB
  fetch entirely and calls `_generateGarageModeTransactions()` instead,
  producing a plain `List<Tx>` synthesizing: 1 Credit, 1 Gift, 1 Drop Task,
  2 Purchase rows (physical_plus → Delivery, callback → Delivery), and the
  3 fixed ENT rows below. All of it flows through the exact same rendering
  code as real data — no widget changes needed for these 5 non-ENT types.
- **ENT items, as scoped:** 3 fixed synthetic rows, keyed by 3 constant
  transaction IDs (`_garageEntDownloadTxnId`/`_garageEntDownloadingTxnId`/
  `_garageEntPlayTxnId`). `_buildRemoteAction` now checks
  `AppConfig.isGarageMode` first and, for these 3 IDs specifically,
  renders a **static** state directly via a new `_garageRemoteAction()` —
  bypassing `TorrentDownloadService`/the real `downloads` table entirely,
  per the scope decision:
  1. **Download** → the "Start" button (taps to a SnackBar explaining it's
     a static preview, no real download fires).
  2. **Downloading** → the real progress-bar widget, fixed at 47%.
  3. **Play** → real `Icons.play_arrow` "Play" button wired to a new
     `_playGarageModePlaceholder()`.
- **Play placeholder resolved:** rather than leaving this as an open
  question, reused the already-bundled `assets/audio/click.mp3` (no new
  asset added) — copies it via `rootBundle.load` to a real file in the
  temp directory (`path_provider`) and calls the *real* `OpenFile.open()`
  on that path, same call production uses. So Play genuinely triggers the
  native app-chooser (for an audio file, not video — accepted trade-off,
  since bundling a sample video wasn't worth the app-size cost for a
  prototyping-only feature) instead of hitting the "file path missing"
  error path.
- `failed`/Retry intentionally **not** included, per scope.

**Not done / follow-up candidates:**
- No garage-mode item exercises the "no download linked yet" Remote stub
  (purple "Remote" button, category `ent.movies`/`tv_shows` with no
  transactionId match) — only the 3 explicitly-scoped states were added.
- Item #2's two-segment pill treatment hasn't been applied to any of
  these yet — garage mode currently renders with the *current* production
  chrome, so it's already usable as a "before" reference once #2 lands.
- No corresponding synthetic data for the generic (non-Purchase) tile's
  Delivery button variant — only the Purchase-card Delivery path is
  exercised.

---

## 4. Regular / Streaming / Tracking: 3-page horizontal swipe on Page3

**Status:** Shipped — first version (2026-07-07).

**What it is:** the whole Page3 wallet screen (card + Back/Process button
+ transaction list) is now a horizontal 3-page swipe instead of a single
fixed screen:
1. **Regular** — everything except `ent.movies`/`ent.tv_shows` (moved
   exclusively to Streaming — deliberately no double-listing).
2. **Streaming** — `ent.movies`/`ent.tv_shows` only, reusing the exact
   same purchase-card + Action Area components. Card's side stats swap
   from SIM-carrier/SMS to live **Downloading**/**Completed** counts;
   Process button relabels to **Refresh**.
3. **Tracking** — same card shell, "coming soon" stat slots, Process
   disabled, empty list. No real content yet, by design.

**Implementation notes:**
- `WalletStatusCard` gained `leftSlotOverride`/`rightSlotOverride` params
  so Streaming/Tracking can swap the side columns while Balance (center)
  stays untouched — it's a universal fact, not page-specific.
- Streaming/Tracking counts and disabling isn't its own bespoke code path
  per page — `_buildSwipePage()` is one shared shell (card + button-group
  + separator + list) parameterized by content, used by all 3 pages, so
  they can't visually drift apart over time.
- Garage mode's 3 static ENT rows deliberately bypass
  `TorrentDownloadService` (per item #3's scope), so Streaming's counts
  use a fixed `(1, 1)` for garage mode instead of a real lookup.
- 3-dot indicator sits *outside* the `PageView`, anchored at the card's
  own 16.0 horizontal margin — reads as "belonging to the card" without
  needing per-card indicator logic.

**Not done / open for later:**
- Tracking page has zero real content — scope for this was explicitly
  "leave blank for now."
- No indicator badge/count on the dots themselves (e.g. showing "3
  downloading" on the Streaming dot) — just position, no data.
- Swiping is the only way to move between pages currently; no tap-to-jump
  affordance on the dots themselves.

**Not addressed by this plan:** the `downloading` state's progress-bar
variant (a `Column` with a percentage label + `LinearProgressIndicator`,
not an `ElevatedButton`) — it already has its own container/fill
treatment (`Color(0xFF9B59B6)` at 10% opacity + rounded corners) that's
closer in spirit to the target language than the plain buttons are;
whether it also gets an outer border to match is an open question for
when this gets implemented.

---

## 5. Non-screenshottable surfaces: `FLAG_SECURE` (deferred deployable requirement)

**Status:** Paused — 2026-09-28. Not implemented. A **deployable
requirement for a future release**, deliberately deferred rather than
dropped (see the sprint log
`MD files/sprint_20260928_entertainment_only_flow_animation.md` for the
discussion that deferred it).

**The requirement:** the app must not be screenshottable (and must not
appear in the Android recents thumbnail) on the screens that show
device-identifying or session-identifying material. Android enforces
this with `WindowManager.LayoutParams.FLAG_SECURE`.

**Where it was going to hook in:** `MainActivity.configureFlutterEngine`
/ `onCreate` in
`android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt`. That
file already registers the app's platform plugins (`SimInfoPlugin`,
`SmsInfoPlugin`, `DeviceIdentityPlugin`, `TvRemotePlugin`) and owns the
`package_info` `MethodChannel`, so it is the natural home for either a
`setFlags(FLAG_SECURE, FLAG_SECURE)` call in `onCreate` or a
`MethodChannel` verb that Dart toggles per screen.

**Scope decision still open (the reason it is deferred, not done):**

| Option | Effect | Cost |
| --- | --- | --- |
| Global (`onCreate` / manifest) | Every screen is secure, no Dart plumbing, cannot be forgotten on a new screen | Kills screenshots of *everything* — including the pairing/diagnostic logs the field tests rely on, and our own support flow of "screenshot the failure" |
| Scoped (Dart-toggled per screen) | Only ShareHandler / QRScannerPage / the TV connect sheet are secure; diagnostics stay screenshot-able | Needs the channel, a lifecycle-safe on/off (enter/leave screen), and discipline not to forget it on new screens |

The scoped list itself is not settled either: `lib/share_handler.dart`
(the server IP and the share session), `lib/qr_scanner_page.dart`, and
`lib/widgets/tv_connect_flow.dart` (which deliberately keeps its
diagnostic log on screen "to screenshot" — see the comment in that
file's `build`) are the current candidates, and the third one directly
conflicts with the reason the log exists.

**Blocking question for whoever picks this up:** during field pairing
work, screenshots of `tv_connect_flow.dart`'s diagnostic log have been a
primary debugging tool. `FLAG_SECURE` makes the *whole window* black in
a screenshot (not just the secure content), so enabling it globally ends
that workflow. Decide first whether the deployable requirement is
"no screenshots of anything" or "no screenshots of anything *except*
the diagnostics surface" — the second is not expressible with
`FLAG_SECURE` alone and would need the log to move out of the app
(e.g. to a file the tester pulls with `adb pull`).

**Also on the deferral note:** `FLAG_SECURE` is also what stops the
recents thumbnail from caching a frame, which matters for the same
screens; any implementation should be checked against both (screenshot
*and* recents) rather than just the screenshot path.

