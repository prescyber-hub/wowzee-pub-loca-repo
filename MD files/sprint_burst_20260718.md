# Sprint Implementation Log: Stream Action Button (Display Bot MVP)
**Date:** 2026-07-18
**Status:** 🚧 In progress
**Source:** `MD files/sprint_burst_20260717.md` §5

---

## Goal

Add a **Stream** action button on the sender device that pushes completed torrent media to a paired display device running the kiosk (screen mode) app.

---

## Implementation Plan

| Step | File | Change |
|------|------|--------|
| 1 | `lib/services/display_command_bus.dart` | New: global command bus for display commands |
| 2 | `lib/micro-server.dart` | Update `_displayPlay` to store command in bus |
| 3 | `lib/widgets/display_kiosk.dart` | Listen to bus; advance stage to `playing / pause` |
| 4 | `lib/page3.dart` | Add Stream button in garage list + real torrent completed state |
| 5 | `lib/page3.dart` | Add `_streamToDisplay` method |
| 6 | Tests / verification | Compile check, manual flow review |

---

## Progress

### Step 1: DisplayCommandBus (new file)

Created `lib/services/display_command_bus.dart`:
- `DisplayCommandBus` class with a broadcast `StreamController<Map<String, dynamic>>`.
- `pendingCommand` getter for the latest command.
- `setCommand(Map<String, dynamic>)` to push a new command to the stream.
- Used by `_displayPlay` to notify the kiosk widget, and by `DisplayKiosk` to listen.

**Status:** ✅ Done

### Step 2: Micro-server `_displayPlay` update

In `lib/micro-server.dart`:
- Added `import 'services/display_command_bus.dart';`
- In `_displayPlay`, after parsing the body, call `DisplayCommandBus.instance.setCommand(Map<String, dynamic>.from(data))` so the display device's kiosk can react.
- Kept the existing JSON response for compatibility.

**Status:** ✅ Done

### Step 3: Display kiosk listen

In `lib/widgets/display_kiosk.dart`:
- Added `import 'dart:async';` and `import '../services/display_command_bus.dart';`
- In `_DisplayKioskState.initState`, subscribe to `DisplayCommandBus.instance.stream`.
- On new command, call `_playExternal()` which sets `_currentStage = 'playing / pause'`.
- Disposed the subscription in `dispose()`.

**Status:** ✅ Done

### Step 4: Stream button in page3.dart

In `lib/page3.dart`:
- Garage mode (`_garageEntPlayTxnId`): when `_displayPaired`, button label changes from `Play` to `Stream`, icon changes to `Icons.cast`, and `onPressed` calls `_streamToDisplay(txn)`.
- Real torrents (`DownloadState.completed`): when `_displayPaired`, the `Play` button becomes `Stream` (same `_streamToDisplay` callback). If not paired, behavior unchanged (opens file locally).

**Status:** ✅ Done

### Step 5: `_streamToDisplay` method

Added to `_Page3State`:
- Validates `_displayClientIp` is not null.
- Determines `infoHash` from `download.torrentId`, `fileIndex` = 0, `mimeType` from `_inferMediaMimeType(download.filePath ?? '')`.
- POSTs to `http://$_displayClientIp:8440/api/v1/display/play`.
- On success: SnackBar "Streaming to display...".
- On failure: SnackBar with error message.

**Status:** ✅ Done

---

## Verification

- [x] `flutter analyze lib/services/display_command_bus.dart` — no errors
- [x] `flutter analyze lib/widgets/display_kiosk.dart` — no new errors (pre-existing warnings only)
- [x] `flutter analyze lib/page3.dart` — no new errors (pre-existing warnings only)
- [x] `flutter analyze lib/micro-server.dart` — no new errors (pre-existing warnings only)
- [ ] Build APK and test on two physical devices (deferred to manual test).
