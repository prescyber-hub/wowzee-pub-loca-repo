# Sprint Burst: Native Torrent Download Flow (Connect + Monitor + Persist)
**Date:** 2026-07-01
**Status:** ✅ Implemented — connects the Entertainment purchase flow to the
already-working `libtorrent_flutter` backend in `micro-server.dart`, monitors
progress, and persists the outcome locally.

---

## Context

The backend torrent engine (`lib/micro-server.dart`, real `libtorrent_flutter`
FFI, endpoints under `/api/v1/torrents/*`) and the debug web dashboard
(`assets/torrent_dashboard.html`) were already solid — real magnet-add,
progress polling, SSE events, pause/resume/sequential/files.

What was missing: nothing in the native Flutter UI (`lib/page1_l3.dart`,
the Entertainment episode picker) actually called that API, and there was no
local persistence tying a finished download back to app state. The sqlite
schema was still at `version: 5` with no download-tracking table.

## What was built

### 1. `lib/store.dart` — DB v6 migration
- New `downloads` table: `episode_id` (unique), `item_name`,
  `transaction_id`, `magnet_uri`, `torrent_id`, `file_path`, `state`,
  `progress`, `error`, `updated_at`.
- `DownloadState` enum: `notStarted -> downloading -> completed` (or
  `-> failed`, retryable back to `downloading`).
- `DownloadRecord` model + CRUD helpers: `upsertDownload`,
  `getDownloadByEpisodeId`, `getAllDownloads`, `getInFlightDownloads`,
  `deleteDownload`.

### 2. `lib/services/torrent_download_service.dart` (new)
Singleton `ChangeNotifier` that is the single point of contact with the
in-process torrent engine at `http://localhost:8440`:
- `startDownload(...)` — POSTs `/api/v1/torrents/magnet`, persists the
  returned `torrent_id` immediately (so it survives a crash before the
  first progress tick).
- Polls `GET /api/v1/torrents/{id}` every 2s, updates `progress` in the DB
  each tick, and on `is_finished` resolves the absolute file path from
  `save_path` + the first file's `name` (no extra request needed — same
  payload already carries `files`), then marks the record `completed`.
- 5 consecutive poll failures → marks `failed` (with the error message
  saved) rather than polling forever.
- `retryDownload(...)` — re-attempts a failed download from scratch.
- `init()` — loads all persisted rows on startup and, for anything still
  `downloading`, tries to reattach to the live torrent by id; if the engine
  session was reset (app was killed), it re-adds the same magnet + save
  path so libtorrent resumes from whatever partial data/resume file is on
  disk, rather than losing progress silently.

### 3. `lib/page1_l3.dart` — wired into the purchase flow
- `L3Episode` now keeps `magnetUri` as its own field (previously it was
  only folded into `description` as a fallback display string).
- On successful episode purchase (`_purchaseSelectedEpisodes`), calls
  `TorrentDownloadService.instance.startDownload(...)` immediately per
  episode, passing the purchase's `transaction_id` through.
- The episode list's trailing price label now shows live download state
  via `_buildEpisodeTrailing`: price (not started) → `NN%` + progress bar
  (downloading) → green check (completed) → red "Retry" (failed, tappable).
- `initState`/`dispose` wire up `TorrentDownloadService` so the page
  rebuilds on every progress tick and cleans up the listener properly.

### Drive-by fix
`lib/page1_l3.dart` had broken imports (`'../wallet.dart'`, `'../page3.dart'`)
pointing one directory above `lib/`, where those files don't exist — fixed
to `'wallet.dart'` / `'page3.dart'` since both live alongside `page1_l3.dart`
directly in `lib/`.

## Not yet done / open items
_(Feature-scoped to this torrent/download flow. For cross-feature planned
work — e.g. the wallet offline-balance item — see `product_backlog.md`.)_

- No UI surfacing of the wallet-side "four-state" download list across
  *all* purchased episodes at once (e.g. a dedicated Downloads screen) —
  currently it's inline per-episode status in the L3 picker and per-row
  status in the Page3 transaction list only.
- Polling is a plain 2s `Timer`, not SSE — simpler and robust across app
  lifecycle, but slightly less real-time than `/api/v1/torrents/events`.
- Multi-file torrents only track the *first* file's path.
- The native `libtorrent_flutter` FFI streaming server (`engine.startStream`)
  appears to crash the whole process on very large in-progress files —
  suspected piece-cache issue, not fixable from the Dart side without the
  bridge's C++ source. Worked around for *completed* files by serving them
  ourselves instead (Follow-up #6's `/download` endpoint), but a browser
  hitting the native stream link directly on a large **in-progress** torrent
  is still exposed to this. Avoid that path for now; use download → Play.
- `_magnetHashToTorrentId`/downloads-DB dedupe only recognizes a torrent
  that's still live in the current libtorrent session. If a full process
  restart turns out to *not* auto-reload prior torrents into
  `engine.torrents` (unconfirmed — no session-persistence behavior
  documented for this plugin version), a restart-then-retry could still
  add a duplicate even with Follow-up #6's DB persistence in place. Needs
  an on-device test: kill the app mid-download, relaunch, hit Retry, check
  the torrent dashboard for a duplicate.
- ~~Purchase auto-starts the download instead of waiting for an explicit
  action~~ — addressed in Follow-up #4.
- ~~Retry/duplicate download attempts spin up parallel torrents for the
  same content~~ — addressed in Follow-up #5 (same-process) and Follow-up
  #6 (DB-backed, survives restart within the caveat above).
- ~~Browser-opened stream on a finished file prompts "Save As" instead of
  playing inline, and can crash the server on large files~~ — addressed in
  Follow-up #6 for completed torrents via the new `/download` endpoint.

---

## Follow-up (same day): the "Remote" button was the actual stub

Testing on-device (screenshot: wallet transaction list, "Purchase —
Supergirl" with a purple "Remote" pill) showed the real gap: `lib/page3.dart`
already had a `needsRemote` branch for `ent.movies`/`ent.tv_shows`
transactions, but its `onPressed` only fired a `SnackBar` saying
`"Opening: ..."` — it never called anything. This is the actual "test that
doesn't work" referenced in the screenshot.

### Fix
- `TorrentDownloadService.statusForTransaction(String transactionId)` added
  — a linear scan over the in-memory cache (populated by `init()`) since
  wallet `Tx` rows only carry `transaction_id`, not `episode_id`.
- `getDownloadByTransactionId` added to `store.dart` for the same reason.
- `Page3` now calls `TorrentDownloadService.instance.init()` in `initState`
  and rebuilds on every progress tick via a listener (mirrors the pattern
  already used in `page1_l3.dart`).
- The `needsRemote` button is now `_buildRemoteAction(txn)`, a real
  four-state widget:
  - **no download record** (legacy purchase from before this feature, or a
    purchase whose magnet never registered) → purple "Remote" pill that
    explains this honestly instead of pretending to open something.
  - **downloading** → live `NN%` + progress bar, matches the L3 picker.
  - **completed** → green "Play" button that calls `OpenFile.open(filePath)`
    (package already in `pubspec.yaml`, same pattern used in `page1.dart`
    for APK installs) to hand the file to the OS's default player.
  - **failed** → red "Retry" button that calls `retryDownload`.

### Known limitation
Transactions made **before** this sprint have no matching `downloads` row
(no `transaction_id` was ever recorded against a magnet), so they'll show
the "no download record" state permanently — there's no way to retroactively
associate them without the original magnet URI. Only purchases made after
this update get the full live-tracked flow. The "Supergirl" transaction in
the test screenshot is one of these pre-existing rows.

---

## Follow-up #2 (same day): root cause of "no link yet" on *every* purchase

Checked every sprint log mentioning magnet/torrent
(`sprint_burst_torrent_20260521.md`, `_possible_integration_20260519.md`,
`torrent_api_test_results_20260514.md`, `torrent_integration_integrity_report.md`).
All of them validate the *local* engine (`/api/v1/torrents/magnet` against
hand-typed magnets via curl) — none confirm the backend's `/items` endpoint
actually returns `magnet_uri` for real entertainment items. That pointed at
a backend contract gap, but it turned out to be a client-side parsing bug:

**The bug:** `L3Item` (movies / any single, non-episodic item) had no
`magnetUri` field at all. `L3Item.fromJson`'s `meta` handling only extracted
a magnet link when `meta` was a `List` (episode array) or a `Map` containing
an `episodes` key. A movie's metadata — a flat map with its own
`magnet_uri` and no episode list — fell through untouched and was silently
dropped. On top of that, `_handleItemSelect`'s single-item purchase branch
(used for movies, and any item that doesn't route into the TV episode
picker) never called `TorrentDownloadService.startDownload` at all — only
`_purchaseSelectedEpisodes` did. So movies never had a chance to download
regardless of what the backend sent.

**Fix (`lib/page1_l3.dart`):**
- `L3Item` gained a `magnetUri` field. `fromJson` now reads
  `json['magnet_uri']` at the top level, and falls back to
  `meta['magnet_uri']` when `meta` is a flat map with no `episodes` key
  (the movie case).
- `_handleItemSelect`'s single-item purchase success handler now calls
  `TorrentDownloadService.instance.startDownload(...)` (keyed by `item.id`)
  exactly like the episode flow already did, plus caches the thumbnail via
  `savePurchaseImage`.

TV show episodes were unaffected — `L3Episode.fromJson` already read
`magnet_uri` correctly; the gap was specific to single-item purchases.

---

## Follow-up #3 (same day): thumbnail sizing on the Purchase card

Cosmetic pass on `_buildPurchaseTransactionCard` in `lib/page3.dart`: the
item thumbnail is now 104×104 (2x the original 52px) wrapped in a bold
3px solid orange (`#EC5D10`) border with rounded corners, matching the
app's accent color. Applied consistently across the loaded image, the
loading placeholder, the error state, and the icon fallback (no cached
image yet), so the border shows the same regardless of image state.

---

## Follow-up #4 (2026-07-02): duplicate torrents per download attempt + auto-start removed

Reported on-device via the microserver's browser dashboard: every time a
download action was attempted (including a plain Retry tap), a *new*
silent torrent showed up in the list instead of the existing one resuming.
Retry effectively meant "start another copy," not "continue this one."

**Root cause:** `_torrentAddMagnet` in `lib/micro-server.dart` called
`engine.addMagnet(...)` unconditionally on every hit to
`/api/v1/torrents/magnet` — there was no check for whether that content
(by info-hash) was already in the libtorrent session. Every retry,
double-tap, or reattach spun up a brand-new torrent for the same content.
Compounding it: `TorrentDownloadService.startDownload`'s existing-download
guard only checked the in-memory `_records` map, which isn't updated until
*after* an async DB write, so a fast double-tap could slip past it and
fire a second HTTP call before the first one landed.

**Fix:**
- `lib/micro-server.dart` — `_torrentAddMagnet` now extracts the magnet's
  info-hash (`_extractInfoHash`, from `xt=urn:btih:...`) and:
  - checks the live session for a torrent with that hash
    (`_findTorrentByInfoHash`) and, if found, just resumes and reuses it;
  - tracks adds currently mid-flight per hash (`_inFlightMagnetAdds`), so a
    second request for the same hash awaits the first instead of racing it.
- `lib/services/torrent_download_service.dart` — added a `_startingNow`
  guard set so a second `startDownload()` call for an episode already
  being started synchronously no-ops instead of racing the DB write.

Net effect: one torrent per episode/item, period. Retry now resumes the
existing torrent rather than starting a fresh copy.

### Design change: purchase no longer auto-starts the download
Previously, `startDownload()` fired straight out of the purchase success
callback, skipping the `notStarted` state entirely — the app went from
"just paid" directly to "downloading" with no user action in between.
Changed on request to require an explicit tap:
- `TorrentDownloadService` gained `registerPending(...)` — persists a
  `notStarted` record (episode/item ↔ magnet ↔ transaction) without
  touching the torrent engine.
- `lib/page1_l3.dart` — both purchase success handlers (`_handleItemSelect`
  single-item flow and `_purchaseSelectedEpisodes`) now call
  `registerPending(...)` instead of `startDownload(...)`.
- `_buildEpisodeTrailing`'s `notStarted` case, which previously just
  re-showed the price with no way to act on it, now renders a tappable
  **Download** action (calls `retryDownload`, same entry point the failed
  state's Retry uses, so it inherits all the dedupe protection above).
- `lib/page3.dart`'s `_buildRemoteAction` already had a `notStarted` →
  "Start" button calling `retryDownload`, so no change was needed there.

Flow is now: Purchase → `notStarted` (Download button) → tap →
`downloading` (live %) → `completed` (Play) / `failed` (Retry).

---

## Follow-up #5 (2026-07-02): duplicate torrents on Retry — Follow-up #4's fix didn't actually work

Rebuilt and retested Follow-up #4: purchase-auto-start removal held up
fine, but Retry was *still* spawning a second parallel torrent instead of
resuming the first one. The dedupe check was firing but never matching.

**Real root cause:** `_findTorrentByInfoHash` read `t.infoHash` off the
engine's own `TorrentInfo` objects via a `dynamic` cast — copied from the
existing (pre-Follow-up-#4) `_resolveTorrentId` helper, whose own comment
already hedged that this was "*a possible* infoHash property." Turns out
that hedge was right: on this `libtorrent_flutter` version that field
isn't reliably populated, so the comparison was silently matching against
null/empty every time and never finding the earlier torrent — Retry always
fell through to `engine.addMagnet(...)` again.

**Fix:** stopped trusting the engine to hand the hash back to us. Added
`_magnetHashToTorrentId`, a map we populate ourselves — keyed by the
info-hash we already extracted from the magnet *before* calling
`addMagnet` — the moment `addMagnet` returns a torrent ID. Retry now
checks this map first (confirming the ID is still present via
`engine.torrents.containsKey(id)` in case it was deleted elsewhere) and
reuses/resumes it. The old `_findTorrentByInfoHash` engine-scan is kept as
a secondary fallback only, in case a future build of the plugin does
populate `infoHash` properly — it's no longer load-bearing.

This map is in-memory only, so a full microserver restart forgets it; if
that turns out to matter in practice (e.g. app killed mid-download, then
relaunched, then user hits Retry before the reattach/resume logic in
`TorrentDownloadService.init()` reconnects), the next step would be
persisting the hash→torrentId map or resolving it from libtorrent's own
resume-data on startup instead.

---

## Follow-up #6 (2026-07-02): DB-backed persistence for the two dedupe scenarios + resumable, crash-safe file serving

Requested: make the info-hash dedupe from Follow-up #5 persistent across
(1) same-session races and (2) a full app/microserver restart, so it isn't
just an in-memory guard that forgets everything the moment the process
dies.

**Scope clarified:** dedupe is per-item (per info-hash) only — running
several *different* purchased items (e.g. 5 movies) as 5 concurrent
torrents is correct, expected behavior, not a bug. Only re-adding the
*same* content should ever be blocked.

**What changed:**
- `lib/store.dart` — two new helpers on the existing `downloads` table
  (no new table needed; `magnet_uri` and `torrent_id` columns already
  existed): `getDownloadByInfoHash(hash)` (matches via `LIKE '%btih:hash%'`
  against the stored magnet URI) and `updateTorrentIdForInfoHash(hash, id)`.
- `lib/micro-server.dart` — `_torrentAddMagnet`'s dedupe now checks, in
  order: (1) in-memory map — fast path within a process's lifetime, (2)
  **the downloads DB** — survives a full restart, and also catches adds
  triggered by callers other than `TorrentDownloadService` (notably the
  microserver's own browser dashboard, which was the original bug report's
  actual trigger — it talks to `/api/v1/torrents/magnet` directly, bypassing
  the app's client-side guards entirely), (3) the engine-scan fallback from
  Follow-up #5, (4) the in-flight lock. Every fresh add now also
  fire-and-forgets `updateTorrentIdForInfoHash` so the DB stays correct
  regardless of which caller made the add.
- Refactored the three near-identical "reuse this torrent" response blocks
  into one `_reuseTorrent()` helper.

**Note on what this can't fix:** a persisted `torrent_id` is only useful if
it's still live in `engine.torrents` — libtorrent_flutter's docs don't
mention the native session auto-reloading previous torrents on init, so a
full process restart most likely starts from an empty session regardless
of what we persist; the actual "resume" in that case is `_reattachOrResume`
re-adding the same magnet to the same save path, and libtorrent picking up
existing partial data from disk on its own (standard piece-hash resume,
unrelated to our dedupe map). What the DB persistence buys us is
specifically the *same-process, different-caller* case above, and quick
correctness after Flutter-UI-only restarts where a foreground service kept
the engine alive.

### Resumable, crash-safe file serving
Separately reported: opening a finished download's stream URL directly in
a browser prompted a "Save As" download instead of playing inline, and for
large files the whole microserver process would die, after which nothing
could stream or download again until the app was killed and relaunched.

Traced how `/api/v1/torrents/{id}/stream/start` → `_torrentStartStream` →
`engine.startStream()` → `_proxyToNativeStream` works: the Dart-side proxy
itself streams chunk-by-chunk (no full-file buffering anywhere in
`micro-server.dart` — the only `readAsBytes()` calls are unrelated APK
parsing). That points at the crash happening inside the native libtorrent
FFI bridge itself (e.g. its piece-cache, tuned for a small playback window
rather than a full sequential pull of a huge file) — not something
inspectable or fixable from the Dart side without the bridge's C++ source.

Given that, the fix routes around the native streamer entirely for the
common case instead of trying to patch it: added `_torrentServeFile`
(`GET /api/v1/torrents/{id}/download`) — serves the completed file straight
off disk via Dart's own `file.openRead(start, end)`, piped in bounded
chunks straight to the response (never buffers the whole file, so it can't
OOM/crash regardless of file size), with real HTTP Range/206 support.
Because Range is honored properly, a dropped connection on a huge file is
a non-event: the browser/player just reissues `Range: bytes=<last>-` and
continues — true resumability via standard HTTP semantics, no extra
bookkeeping needed. Content-Type is now inferred from the file extension
(`_videoMimeTypes`) and set with `Content-Disposition: inline`, so it plays
in-tab instead of downloading. `_torrentStartStream` now checks the
downloads table first: if the torrent is already `completed`, it returns
this new `/download` URL instead of touching the native streamer at all —
the native FFI path (wherever the actual instability lives) is now only
reached for genuinely in-progress torrents, a much smaller blast radius.

Before the file is `completed`, `/download` responds `425 Too Early` with
the current progress/state rather than attempting to serve a half-written
file — "monitoring" stays exactly where it already is: the wallet /
transaction-item polling (Page3's `_buildRemoteAction`), not a second
competing status source. `getDownloadByTorrentId(torrentId)` (new in
`store.dart`) is what lets this endpoint find the right `downloads` row —
and therefore the right `file_path`/state — from just a torrent_id, since
the browser requesting it doesn't know the episodeId.

Net effect for the "5 movies = 5 torrents" case: that's expected and
unaffected — one torrent per item, five items in parallel is fine and was
never the bug. What's fixed is that once any one of those five finishes,
hitting its stream URL from a browser plays it inline, degrades
gracefully instead of taking the server down on a dropped connection, and
the same `filePath` the app's own Play button already uses
(`OpenFile.open`) is exactly what gets served — one persisted file, two
ways to reach it (native player via the app, or a browser). The underlying
native-streamer instability for genuinely in-progress torrents remains
open — avoid the browser stream link for large in-progress files for now;
use the download → Play flow instead — until the native side can be
inspected directly.

**Not independently reproduced:** the note about progress telemetry not
reliably reaching the `completed`/Play state — the completion signal
(`is_finished`) already requires both `t.isFinished` AND progress ≥ 0.999
(`_torrentDetailStatus`), which is the same guard the torrent list view
uses, so this should already resolve correctly. Flagging rather than
guessing further without a way to reproduce; if it's still happening,
the next step is to log the raw `progress`/`is_finished` values right
before a stuck case to see where it disagrees with the UI.


