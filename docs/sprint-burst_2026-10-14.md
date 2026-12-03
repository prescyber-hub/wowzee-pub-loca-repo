# Sprint burst — 2026-10-14

Test contract for the next green APK. Covers the uncommitted 10-14 pass on top of `b3615eb`.

---

## What changed

### Landing header
- Left status dots + bolt sit **20px** from the screen edge, same glyph inset as share/wallet (8px IconButton pad + 12px end pad).

### Micro-server
- Bolt stays **yellow** until a probe has actually failed (no grey flash while a Future is in flight).
- Watchdog every 5s rebinds `:8440` if dead. Does **not** restart libtorrent or the foreground service.
- Resume from background calls `ensure()` + wallet refresh.

### Wallet / catalog
- Balance poll 8s → **4s**. Notify only when balance, offline flag, or txn signature changes (no list flash).
- Optimistic debit held 30s so a stale e2 profile cannot paint the old balance back.
- Catalog and wallet JSON fetched with no-store. Items live poll 45s → **15s**.

### L3 list
- Reload keeps the current rows and **scroll offset** when the payload is unchanged. No spinner over a list the user is reading.

### Stream card / kiosk
- Stream card height **192** (20% over the 160px wallet card).
- Kiosk fullscreen play/pause icon updates immediately (optimistic), not after the player tick.

### Playback is pause, not stop
- **Back to landing** pauses and writes a playhead bookmark. It does not seek to 0.
- Bookmark is flushed about once a second, and again on pause / seek / lifecycle pause, so a **RAM kill** resumes.
- **PiP expand** continues at the same position. If the surface reports 0 for a moment, seek back. If it was playing, it keeps playing.
- **PiP close (X)** pauses and keeps the playhead. Native `onStop` while still in PiP is the close signal.
- Next **Play**: resume if the title was not finished (more than 2s left). If it finished, start from the beginning.
- **Stop** still clears the bookmark. Next Play starts over.

---

## Test checklist

- [ ] Install this APK over a clean uninstall if the package is rejected
- [ ] Landing: left dots/bolt inset matches the right share/wallet inset
- [ ] Bolt stays yellow while `:8440` is up; goes grey only after a failed probe
- [ ] Leave the app and come back: share URL / `:8440` still answers; torrent download does not restart from scratch
- [ ] Wallet balance drops on purchase without swiping the app out of RAM
- [ ] Wallet txn list does not flash on the 4s poll when nothing changed
- [ ] L3: scroll down, wait for a refresh, scroll position stays
- [ ] Play a downloaded title on the stream card (height visibly taller than the wallet card)
- [ ] Back to landing mid-play, open the title again: resumes, does not restart
- [ ] Kill the app from recents mid-play, reopen, Play: resumes
- [ ] Home mid-play → PiP. Expand: continues at the same position, still playing
- [ ] PiP X: playback pauses. Play again: resumes. If the title had finished: starts over
- [ ] Stop: next Play starts from the beginning
- [ ] Kiosk fullscreen play/pause icon flips immediately

---

## Out of scope

chainz2 `termux-eval` was not changed in this push (`be93f5e`).

## 2026-10-14 — Play Protect install path

Fresh installs of 271–273 were rejected as “package appears to be invalid” on Samsung. The APK was signed and intact. Remaining sensitive declarations were the trigger.

### Dropped
- `READ_SMS`, `RECEIVE_SMS` (`b3615eb`) — parsing lives on chainz2; APK only pastes.
- `REQUEST_INSTALL_PACKAGES`, `READ_PHONE_STATE`, `READ_PHONE_NUMBERS` (`28e3706`).
- `CHANGE_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE`, `NEARBY_WIFI_DEVICES` (this commit). Discovery stays on `NsdManager`.

### Kept
- `ACCESS_FINE_LOCATION` — next delivery/callback batch.
- `ACCESS_WIFI_STATE` — read-only.
- `WRITE_EXTERNAL_STORAGE` / `READ_EXTERNAL_STORAGE` — older devices; downloads already use app-private storage.

### Test
- [ ] Install the build after this commit (not 273). Fresh install should succeed.
- [ ] TV probe / Nsd discovery still finds the display.
- [ ] Location permission still requested for delivery.

---

## 2026-10-14 — Scan face, phase one

The share page is not the sender. Scan on the stream card opens the face. The face is the card (wide black rectangle, 192 tall, radius 16). The instruction is the lower band of that card, not a line under it. Buttons morph with the step.

### Phase one — Mobile, through download complete

| Step | Face | Line | Buttons |
|---|---|---|---|
| Idle | wallet card | — | ← , Scan |
| Choose | doubt | pick a side | Mobile , Display (half each) |
| Phone | wait | open :8440/share on the other phone | X , Prepare |
| Staging | wait | staging | X , Prepare held |
| Permit | ready | release it | X , Permit |
| Sending | meter mouth | `sent / total MB` | X , Sending held |
| Done | closed eyes | download complete | ← , Done |

Prepare posts `share-session` action `prepare`. Permit posts `permit`. While the other phone pulls `/download-apk`, the session carries `bytes_sent` and `bytes_total`. The line and the mouth follow those bytes. `complete` (or sent == total) is download complete. X returns to pick a side. Done returns to the wallet card.

### Display — setup surface added

| Step | What the card is | Line | Right button |
|---|---|---|---|
| Probing | scan face | probing | Probing, held |
| Pair | ready face | `n found` or nothing on the lan | Surface |
| Setup surface | trackpad replaces the face | setup surface | Launch |

Launch is the existing display action (install / bring the kiosk forward). The face does not stay on screen once the surface is up.

### Test
- [ ] Scan → pick a side, **on the glass**, not under the card. Mobile and Display split the bar.
- [ ] The eyes stay in the upper field. They ease. They do not cross the lower rim of the card.
- [ ] Mobile: Prepare, then Permit, then the mouth fills while the other phone downloads. The byte line is on the glass and reaches download complete.
- [ ] X from any phone step returns to pick a side. Done returns to the wallet card.
- [ ] Display: probing, then Surface. The card becomes the trackpad and **setup surface is on the glass**. Launch is on the wide button.
- [ ] Leave the app and come back. The bolt stays yellow unless :8440 misses twice. One slow answer does not close the port.

---

## 2026-10-14 — Landing glass and stream glass

Both idle cards are the same black screen as scan, 192 tall. The orange stat card is gone from these two pages.

### Landing
- Wakes once (tall, then shorter, then dots, then a look down, then hold). A swipe away and back does not replay it.
- After the hold, the band toggles `N transactions` and `send 100 ksh`. The count is the regular list, stored locally so the first paint is not zero.
- Green and yellow dots stay on the glass (Supabase, store).
- Process does not open a sheet. First time, the number is typed on the glass (Save). After that, Process takes the M-Pesa message on the glass (Send). An empty field pastes the clipboard, then sends. X cancels.

### Stream, idle
- No wake. Eyes hold. The band is `N downloading` and `M completed` together.
- Scan, the player, and the trackpad still replace this card.

### Test
- [ ] Landing card is the black glass, same height as the stream card. Eyes settle once and stay in the upper field.
- [ ] After it settles, the band alternates the transaction count and `send 100 ksh`. Leave and come back: the count is still there.
- [ ] Swipe to stream and back: the wake does not start over.
- [ ] Process, no number saved: type the number on the glass, Save. Process again: the message is typed on the glass, Send. No white sheet.
- [ ] Stream idle shows both counts in the band, not two orange slots.

---

## 2026-10-14 — Line on the glass

The instruction was a caption under the card (`pick a side`, `probing`, the byte line). It now occupies the lower band of the same black card. The face is painted only in the field above that band, clipped, and eased on one clock (eyes, mouth, meter). A blink scales the eyes; it does not drop them. The trackpad step keeps the real pad and draws `setup surface` inside it.

The bolt no longer treats one failed probe as a dead server. Two misses, then rebind. If the port is still held, a following probe keeps the bolt yellow.

---

## 2026-10-14 — Play on display, full speed

Play on display does not need a remote pair. It needs the kiosk open or in the background, and a finished download. The phone already sends `http://<phone>:8440/api/v1/torrents/<id>/download`, which is the file on disk with Range.

The kiosk was not playing that URL. It waited on `PlaybackCacheService`, which pulls the movie in 4 MB pieces and only then hands each piece to the player. That is the slow display. Seek waited on the same piece.

### Now
- The kiosk opens the phone URL directly and plays at once.
- Seek does not wait for a cache piece.
- The segment cache is stopped for that play, so it does not download the same file beside the player and steal the link.

### Test
- [ ] Kiosk open or in the background. A finished title's button reads Play on display.
- [ ] Play on display starts without a long pull, and the picture runs at the same speed as on the phone.
- [ ] Pause, seek, and play again stay in time. No slow-motion and no long stall before the first frame.

---

## 2026-10-14 — Install again: latest.apk was the PC build

Build 278 is signed with the stable CI cert, and the dropped permissions (SMS, install-packages, phone, Wi-Fi change) are not in the APK. The sprint fixes for those still hold.

What broke install: the x86_64 Waydroid APK was uploaded **after** the universal one, and both wrote `catalog/apps/latest.apk`. The public latest file was therefore x86_64 only. A Samsung phone cannot install that. The installer says **package appears to be invalid**.

### Fix
The x86_64 Waydroid build is dropped. CI publishes one APK, the main universal file, and that is the only file written to `catalog/apps/latest.apk`.

### Test
- [ ] Install `wowza-buildN-main.apk` (no `-x86_64` in the name), or `catalog/apps/latest.apk` from the build after this commit.
- [ ] If an older Wowzee signed with a different cert is still on the phone, uninstall it once, then install. Later builds upgrade.

## 2026-10-14 — Build fix: Ticker import

CI build on `bb343d1` failed at `:app:compileFlutterBuildRelease` (`Target kernel_snapshot_program failed: Exception`). The real cause was two Dart compile errors, not a Gradle/native issue:

```
lib/page3.dart:5126:14: Error: Type 'Ticker' not found.
lib/page3.dart:5353:14: Error: Type 'Ticker' not found.
```

Both the scan face (`1ea8139`) and the new idle glass (`bb343d1`) added `late final Ticker _tick;`, but `Ticker` lives in `package:flutter/scheduler.dart`, which `package:flutter/material.dart` does not re-export (confirmed against the Flutter SDK source — `animation.dart` only re-exports `TickerCanceled`, not `Ticker`). `lib/page3.dart` had no `scheduler.dart` import at all, so both call sites failed the kernel snapshot.

### Fix
Added `import 'package:flutter/scheduler.dart';` to `lib/page3.dart`.

### Test
- [ ] CI build (`Flutter APK Build / Build APK`) goes green.
- [ ] Scan face and the new idle/landing glass both still animate (ticker-driven blink/pose easing unaffected).

## 2026-10-14 — "Package appears to be invalid" revived on a genuinely fresh install

After the Ticker fix above, CI went green, but a **fresh** install via the phone/TV `/share` flow still failed with the same Samsung "package appears to be invalid" error that builds 271–273 already fixed (dropped permissions) and the `latest.apk` overwrite already fixed (universal-only publish). Checked both of those against `main` — still intact, nothing regressed by today's Dart-only commits.

The actual gap: `chainz2`'s `POST /admin/upload-apk` always creates the `AppUpdate` row with `active=0` (`app.py`). Marking a build active is a separate manual `POST /admin/toggle-update/<id>` call in the dashboard — CI never made it. The phone's own share page (`micro-server.dart`, `productionDownloadUrl`) only ever serves whichever row is currently `active`, via `GET /admin/app-updates`. So every push to `main` landed a correctly-built, correctly-signed, correctly-permissioned APK in chainz2's upload store, listed it in the dashboard — and then kept serving fresh installs whatever older build a human had last clicked active, which could easily predate both earlier fixes. Nothing wrong with the new APK itself; devices just never got it.

### Fix
`.github/workflows/flutter-apk-build.yml` — after a successful `/admin/upload-apk`, the workflow now reads `update_id` from the response and calls `POST /admin/toggle-update/<update_id>` to activate it immediately. No chainz2 code change needed; the endpoint already existed and does the right thing (deactivates all other rows, updates `ClientDevice.update_link` for every device) — it just needed to be called from CI.

### Test
- [ ] Push to `main`, let CI finish, then check `/admin/app-updates` — the new build's row shows `active: true` and all older rows `false`, with no manual dashboard click.
- [ ] Fresh install (no prior Wowzee on the device) via the phone `/share` page or a TV's install stage installs cleanly.
- [ ] Existing devices with `app_update_available` get the new `update_link` without an admin touching the dashboard.

## 2026-10-14 — Still invalid on a confirmed-clean install, from the GitHub Release asset directly

The auto-activate fix shipped, CI (build284) went green, the APK was downloaded straight from the GitHub Release page (not the `/share` P2P route — ruled that whole path out), and the device had no prior Wowzee install. Still "App not installed as package appears to be invalid." So the cause is upstream of both earlier fixes — somewhere between a correct build and a correct signature actually landing in the shipped zip.

Found two real gaps in the CI pipeline itself while tracing this, both now closed:

1. **Flutter toolchain was never pinned.** `Setup Flutter` used `channel: stable` with `flutter-version` commented out — every run could silently resolve a different Flutter/Dart/AGP/NDK combination with no commit behind it. `compileSdk`/`targetSdk`/`ndkVersion` all read straight from `flutter.*`, so a channel bump changes the APK's target API and native toolchain invisibly between builds that otherwise look identical. Pinned to `3.47.7` (the version actually seen building in today's earlier CI log).

2. **"Verify APK integrity" never reliably ran apksigner.** It only checked `$ANDROID_HOME` (GitHub-hosted runners actually export `$ANDROID_SDK_ROOT`), and when apksigner wasn't found it silently "passed" on a `META-INF/*.RSA` file existing — true for every build since v1 signing is always on — or on raw file size. Neither check validates the v2/v3 signing block real devices enforce strictly at install time. So a build with a broken v2/v3 block (bad zip alignment, a `packaging()` resource merge touching the signed zip, a toolchain-drift side effect from gap #1) could clear CI and only fail as "invalid package" on an actual phone. Now checks both env vars and **fails the build** if apksigner truly can't be found, instead of falling back to a check that proves nothing.

### Fix
`.github/workflows/flutter-apk-build.yml` — pinned `flutter-version: '3.47.7'`; `Verify APK integrity` now checks `$ANDROID_HOME` and `$ANDROID_SDK_ROOT` and hard-fails if `apksigner` isn't found, instead of accepting on META-INF presence or file size.

### Open
Neither change is confirmed as *the* cause yet — no device logcat from the failed install, and no CI log for build284's own integrity-check output was available to inspect. Next build will tell us more either way: if `apksigner verify` now fails in CI, that's the mechanism; if CI still passes and the device still rejects it, the cause is something apksigner itself can't see (device-side parsing quirk, OEM-specific check) and we need a `adb logcat` capture around the install attempt to go further.

### Test
- [ ] Next CI run: `apksigner verify` actually executes (log shows which apksigner path was used) and passes.
- [ ] Fresh install of that build on the same device that just failed on build284.
- [ ] If it still fails: capture `adb logcat | grep -i packagemanager` (or Samsung's install log) during the install attempt and get it to me.

## 2026-10-14 — Bolt goes grey and downloads loop after a RAM kill

Reported: kill the app from Recents mid-download, reopen, and the micro-server bolt is grey, with the download looking like it restarts from scratch instead of resuming.

### Bolt grey
The foreground service (`com.pravera.flutter_foreground_task.service.ForegroundService`, declared `dataSync`) exists specifically so the micro-server + torrent engine survive the app being backgrounded. But nothing in the app ever asks Android to exempt it from battery optimization, and the manifest didn't even declare the permission for it. Samsung OneUI (and other OEM skins) kills backgrounded foreground services anyway unless the app is explicitly on the battery-optimization allowlist — so "kill from Recents" most likely kills the real process outright, not a benign restart race the existing rebind-retry loop (`MicroServerHealth.ensure()`, already retries every 5s indefinitely) would self-heal from.

### Downloads "looping"
Real bug, independent of the above: `TorrentDownloadService.startDownload()` unconditionally set `progress: 0.0` on every call, including when `_reattachOrResume()` calls it to re-add the magnet after finding no live torrent in a freshly-started engine. So even if libtorrent resumes cleanly from the partial file on disk, the UI snapped back to 0% the instant the magnet was re-added, reading as a restart from scratch regardless of what the engine actually did underneath.

### Fix
- `AndroidManifest.xml` — added `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`.
- `main.dart` — `_requestBatteryOptimizationExemptionOnce()`, called right after `_startMicroServer()`: asks once (via already-present `permission_handler`), never re-prompts regardless of the answer, and is a no-op off Android.
- `torrent_download_service.dart` — `startDownload()` now only zeros `progress` for a genuinely new download (`existing == null`); a reattach/resume keeps whatever was last persisted instead of resetting it.

### Open
The battery-exemption prompt only helps if the user grants it — can't force that from code, and some OEMs still kill foreground services even when "unrestricted" is granted through other battery-saver layers. If the bolt still goes grey after granting the exemption, the next thing to check is whether Settings → Apps → Wowzee → Battery actually shows "Unrestricted" after the prompt, and failing that, a logcat capture around the kill-then-reopen cycle.

### Test
- [ ] Fresh install, launch once (should prompt for battery optimization exemption), grant it.
- [ ] Settings → Apps → Wowzee → Battery shows "Unrestricted".
- [ ] Start a download, kill the app from Recents, wait, reopen: bolt goes green without a long grey stretch, and the download's progress resumes near where it left off rather than visibly jumping to 0%.





## 2026-10-14 — CI build failure: ManifestMerger2 parse error

GitHub Actions log showed `Execution failed for task ':app:processReleaseManifest'. ManifestMerger2$MergeFailureException: Error parsing AndroidManifest.xml`. Root cause: the explanatory XML comment added above `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (same-day entry above) contained a literal `--` in its body ("...exempted from battery optimization -- without this..."). XML comments cannot contain `--` anywhere except as the closing delimiter; any occurrence breaks the parser outright, which is why this surfaced as a hard manifest-merge failure rather than a warning.

### Fix
`AndroidManifest.xml` — reworded the comment to avoid `--` (now uses a colon). Verified with `xml.dom.minidom.parse` that the file parses clean, and grepped every other comment in the file for the same pattern (none found).

### Test
- [ ] Next CI run reaches `processReleaseManifest` / `assembleRelease` without this error.

## 2026-10-14 — Terminal-style instruction typing + mouth-sync + face-scale pass

Replaced the plain instruction/caption text across all five face/caption contexts (landing idle, landing number/SMS capture, stream idle, mobile-pairing captions, TV-trackpad caption) with a hand-rolled char-by-char terminal typing effect, in JetBrains Mono, with a continuously-blinking cursor — same raw-`Ticker` pattern the glass faces already use, no animation package.

### Added
- `lib/widgets/terminal_line.dart` — new `TerminalLine` widget: per-character reveal with randomized jitter (reads as a terminal printing, not a metronome), cursor blinks on its own clock and never stops (even once the line finishes and holds), `onChar` callback fires per landed character.

### Changed
- `lib/page3.dart` — `_IdleGlassState` and `_ScanFaceState` both swap their `Text`/`AnimatedSwitcher` captions for `TerminalLine`, each wired to a new `_mouthPulse` field: every landed character bumps the mouth mark's painted height by +35%, decaying over ~80ms, so the face reads as speaking the line as it types rather than sitting inert beside moving text. Pure paint-time overlay on the existing `_Pose`/`_Mark` system — no new state shape, no change to the wake/blink/gaze logic.
- `lib/widgets/tv_trackpad.dart` — caption now renders through `TerminalLine` too (no face behind this one, so no mouth-sync — `onChar` is simply left unset).
- `_poseFor()` mood scale tightened: `doubt`'s left eye (was 0.42 wide) and `send`'s mouth (was 0.84 wide) were well outside every other mood's range and read as distorted rather than expressive. Both brought back within the ~0.18–0.30 scale the rest of the moods already use; the asymmetric skew that gives `doubt` its character is unchanged.

### Open
Not yet tested on-device — char timing (32ms/char ±35% jitter) and the mouth-pulse magnitude (+35% height, ~80ms decay) are first-pass values, not tuned against a real screen.

### Test
- [ ] Landing idle and capture (Process 0 / Process 1): lines type in, cursor blinks continuously once settled.
- [ ] Stream idle: same, no dots.
- [ ] Mobile pairing captions and the TV-trackpad caption: typing effect reads cleanly at the smaller caption size.
- [ ] Mouth visibly pulses in time with typed characters on the glass faces, without looking like a glitch.
- [ ] `doubt` and `send` moods look proportionate against the rest, not flattened or shrunk by the tightened scale.

## 2026-10-14 — Landing page: share icon removed (mobile flow refinement in progress)

Removed the share (`Icons.share`) button from the landing page's top app bar (`page1.dart`), while the mobile pairing/sharing flow is being reworked. Top bar now shows wallet-balance only on the right; the `ShareHandler` route itself is untouched and still reachable from its other two entry points in the file, this was only the app-bar shortcut into it.

### Changed
- `lib/page1.dart` — removed the share `IconButton` and its `MaterialPageRoute` to `ShareHandler`; updated the stale "share + wallet" app-bar comment to match.

### Open
This is a staging step for the broader mobile-flow refinement, not a finished change — the landing page currently has no share entry point at all until the reworked flow lands.

### Test
- [ ] Landing page top bar shows only the wallet icon on the right.
- [ ] The app still builds/launches cleanly with no leftover reference to the removed button.

## 2026-10-15 — Face-alone/text-alone animation cycle, live-input fix, circular eyes/mouth

Follow-up to yesterday's terminal-typing pass, after review against a screen recording surfaced three real problems: the user's own keystrokes were being replayed through the char-reveal effect (fighting their typing), the mobile-share instruction had no IP in it, and face motion + caption text were always layered simultaneously rather than sequenced. Discussed and resolved with the user before touching code; this entry covers the implementation.

### Animation cycle restructure (`_IdleGlass`/`_IdleGlassState`)
Replaced the old single, global, once-per-app-launch `_WakeOnce` stopwatch (shared by every `_IdleGlass` instance) with a per-instance arrival clock (`_waking`/`_wakeElapsed`), so each card plays its own standard sequence independently and can replay it any number of times. New widget params:
- `replayTrigger` (int) — bump to replay the standard face-alone arrival sequence. Wired to: initial mount, a `PageView.onPageChanged` swipe into the landing or stream page (`_landingReplay`/`_streamReplay`), and the landing card returning to its resting idle state after a correction (`_cancelLandCapture()`, and the accepted-number path in `processPayment()`).
- `errorTrigger` (int) — bump for a brief (~0.6s) face-alone "doubt" reaction, separate from the full arrival sequence, before the error text takes the band. Wired to the phone-number regex failure and both M-Pesa/backend ingest failure paths (`_landingError`).
- The caption (`showLine`) is now hidden for the whole duration of either the arrival sequence or the error reaction, and only appears once the face has settled — face animation and caption text no longer share the screen at the same time.
- Stream's idle card now also gets `wake: true` + its own `replayTrigger` (previously hardcoded `wake: false`, no arrival animation at all).

### Live-input fix
Added `liveSecondary` (bool) — true wherever `lines[1]` is a live `TextEditingController`'s own content (the landing capture flow). That line now renders as a plain `Text`, never through `TerminalLine`, so the char-reveal effect no longer restarts on every keystroke and fights the user's own typing. Static two-line captions (stream idle) are unaffected and keep the terminal effect on both lines.

### Missing IP in mobile-share instruction
`splitLeftPressed` (page3.dart) now resolves `TvStage.localIpAddress()` (already used elsewhere for the same purpose) and fills it into the caption: `'open http://$ip:8440/share on the other phone'`, falling back to the old IP-less text only if resolution fails.

### Circular eyes/mouth
`_FacePainter._mark()`'s default shape changed from an `RRect` with maxed corner radius (a stadium/pill when width ≠ height) to a true `canvas.drawOval` — same mood-driven size/position/rotation/blink mechanics, genuinely round instead of flat-sided. Nudged the most commonly-seen pose ratios (rest, the wake-sequence stages, and the `_poseFor()` moods) closer to square so they read as circles rather than ovals at rest, while keeping deliberately expressive deformations (the wake-in stretch, `wait`'s flat squint) as intentional departures from that baseline. The smile-curve and meter-bar mouth modes are untouched (different render paths entirely, not covered by "circular").

### Open
None of this has been run on-device yet — the whole animation-cycle restructure, the IP resolution, and the new oval shapes are first-pass and unverified beyond static code review (no local Flutter/Dart toolchain available in this environment to compile or hot-reload against).

### Test
- [ ] Landing: arrival plays face-alone, then caption fades in; swiping away and back replays it.
- [ ] Stream: same, now has its own arrival animation (previously none).
- [ ] Phone-number validation failure and M-Pesa/backend failure: brief reaction beat, then error text, typed input stays instant throughout, and returning to idle afterward replays the standard arrival.
- [ ] Mobile-share caption shows a real IP, reachable from a second phone on the same LAN.
- [ ] Eyes and mouth read as round shapes, not flat bars/pills, across idle, wake, and all `_ScanFace` moods.

## 2026-10-15 — Stream card: indicator dots restored, kinetic text reverted

Two follow-ups on the stream (download-summary) card specifically, after the kinetic-typing pass made it worse rather than better:

- **Indicator dots were missing.** The stream card's `_IdleGlass` never passed `showDots`, so it never got the auth/store status dots landing has. Now passes `showDots: true, authActive: _authActive, storeActive: _storeActive` — same status dots, same meaning, now on both cards.
- **Kinetic text reverted for this card only.** The char-by-char terminal effect read badly on the download summary ("$n downloading" / "$n completed") — reverted to the original plain fade-in text. New `_IdleGlass.kineticText` flag (default `true`, so landing/capture/error text keeps the terminal effect) is set `false` for the stream card, which now renders both lines as plain `Text` inside the same `AnimatedOpacity` fade that was already there. The face-alone arrival animation (added yesterday) is unchanged -- the sequence for this card is now: face plays alone, then the icon row + counts gently fade in, same as the original design before kinetic text was introduced.

### Changed
- `lib/page3.dart` — `_IdleGlass`: new `kineticText` param; `primaryWidget`/`secondaryWidget` are now precomputed once in `build()` and branch on `kineticText` (and `liveSecondary` for the live-input case) instead of always going through `TerminalLine`. Stream's `_IdleGlass(...)` call site: added `showDots`/`authActive`/`storeActive`, `kineticText: false`.

### Test
- [ ] Stream card shows the same two status dots as landing.
- [ ] Stream's "$n downloading / $n completed" fades in plainly, no char-by-char reveal.
- [ ] Landing, capture-mode guide text, and error text are unaffected -- still kinetic.

## Queued for next update (not yet implemented -- logging only, per instruction)

- Remove the "(test)" suffix from the test media item's title (seen as "Big Buck Bunny (test)" in the stream list). Cosmetic, low-risk, but holding off on touching code until explicitly instructed to proceed.
- Increase the token badge size by 10% in the transaction list items. Cosmetic, holding off on code until instructed to proceed.

## 2026-10-15 — Queued items implemented: test-title suffix, token badge size

Both items logged earlier today as "queued, no code yet" are now done:

- `kTestMovieName` (page3.dart) changed from `'Big Buck Bunny (test)'` to `'Big Buck Bunny'` — this is the one constant driving the seeded test transaction's display title everywhere it appears (stream list, etc.), so one change covers it.
- Token badge (`_badge()` in page3.dart — the small circular "Free"/"+N ST"/"−N ST" badge on each transaction row) enlarged 10%: container 26px → 28.6px, and its text style (`AppTextStyles.badgeSmall`, theme/app_text_styles.dart, used only by this badge) 7px → 7.7px to match.

### Test
- [ ] Stream list's seeded entry now reads "Big Buck Bunny" with no "(test)".
- [ ] Transaction row badges are visibly ~10% larger, text still fits/centers cleanly at the new size.

## Queued for next update (not yet implemented -- logging only, per instruction)

- Prevent screenshots while using the app (FLAG_SECURE on Android). Not yet implemented, holding off on code until explicitly instructed to proceed.

## 2026-10-15 — Microserver still dying on RAM kill: missing POST_NOTIFICATIONS

Reproduced against the exact steps reported: open wallet, start the test download, kick the app from Recents, reopen — bolt icon grey, download stuck in a restart loop. The earlier fix (battery-optimization exemption + torrent progress-reset) was real but incomplete; this is the actual gap.

### Root cause
The foreground service (`flutter_foreground_task`) relies on a persistent notification to tell Android "this is a protected foreground service, don't kill it." On Android 13+ (API 33+) -- which this app's pinned toolchain targets by default -- posting ANY notification, including a foreground service's own, requires the `POST_NOTIFICATIONS` permission, declared in the manifest AND granted at runtime. Neither existed anywhere in this codebase: no manifest entry, no runtime request. Without it, the notification silently fails to post, and without a visible notification the OS does not treat the service as genuinely foreground -- it gets killed like any ordinary background process the moment the task is swiped away, regardless of the battery-optimization exemption (that exemption covers a separate allowlist; it doesn't substitute for this).

### Fix -- DONE
- `AndroidManifest.xml` -- added `<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />`.
- `lib/micro-server.dart` -- `_startMicroServerForegroundTask()` now calls `FlutterForegroundTask.checkNotificationPermission()` / `.requestNotificationPermission()` before `startService()`, non-fatal on failure. Verified against the actual `flutter_foreground_task` changelog that both methods exist as far back as 5.0.0 (pinned version here is 6.3.0).

This closes the gap it targets (the service's notification silently failing to post, and the OS not treating it as protected as a result). Marked done as implemented; on-device confirmation is still the open item in Test below.

### Open -- discussing a more robust layer, not yet coded
No permission grant makes the OS kill 100% impossible -- some OEMs (Samsung Device Care, Xiaomi MIUI, etc.) have their own background-process managers that act independently of standard Android battery optimization and notification rules, with no public API to request an exemption. So permissions alone are a best-effort prevention layer, not a guarantee.

The more robust angle under discussion: stop trying to prevent the kill outright, and instead make the **cold-start resume path** bulletproof, since a full process kill-and-relaunch is the one scenario that will keep happening regardless of permissions. On a genuine process kill (not just the service pausing), reopening the app re-runs `main()` -> `_bootstrap()` -> `_startMicroServer()` from scratch, which should naturally re-bind the HttpServer and re-init the libtorrent engine. The "stuck in restart loop" symptom suggests the real remaining gap may be in `TorrentDownloadService`'s reattach-on-fresh-engine logic, not in service survival at all -- i.e., this may need fixing on the download-resume side rather than (or in addition to) the service-survival side. Next step, once we're ready to move past discussion: read `TorrentDownloadService`'s reattach/resume path end to end against a true cold-start scenario (fresh libtorrent session, no in-memory record of the prior download) and confirm it actually finds and resumes the partial file on disk, rather than treating it as a new download.

### Test
- [ ] Fresh install, launch once -- should prompt for notification permission (new) and battery-optimization exemption (existing), grant both.
- [ ] Open wallet, start the test download, kill the app from Recents, wait, reopen: bolt goes straight back to green (or stays green), no long grey stretch.
- [ ] Download resumes from where it was, not stuck re-restarting.
- [ ] If it still fails: check Settings -> Apps -> Wowzee -> Notifications is actually enabled, and Settings -> Apps -> Wowzee -> Battery shows "Unrestricted".

## 2026-10-15 -- Resume-path fix: the actual "stuck in restart mode" root cause

Read `TorrentDownloadService`'s reattach/resume path end to end, as planned above. Found a genuine second bug, independent of the POST_NOTIFICATIONS fix -- this is the one actually producing "always returning to restart mode."

### Root cause
`init()` -> `_reattachOrResume()` correctly detects a cold-start case: the persisted record says `downloading`, but a probe to the engine's `/status` route for that `torrentId` fails (process was killed, libtorrent session reset, nothing live). It falls through to re-add the magnet by calling `startDownload()`.

But `startDownload()` has an early-return guard -- `if (existing != null && existing.state == DownloadState.downloading) return;` -- added to stop a double-tap re-firing the request while a download is already live. The persisted record is still sitting in `downloading` from before the kill, so this guard fires on the reattach call too, and silently no-ops: no magnet gets re-added, no `torrentId`, no poller. The record just sits in `downloading` forever. Every subsequent reopen, `init()` reattaches to the same dead record, hits the same guard, same no-op -- which is exactly the observed "always returning to restart mode," and it's unrelated to whether the service itself survived.

### Fix -- DONE
- `lib/services/torrent_download_service.dart` -- `startDownload()` takes a new `isResume` param (default `false`); the "already downloading" guard is skipped only when `isResume: true`. `_reattachOrResume()` now calls `startDownload(..., isResume: true)`. The "already have the file" and mid-flight (`_startingNow`) guards are untouched and still apply on the resume path -- only the double-tap guard, which was the one wrongly blocking a legitimate reattach, is bypassed.

### Open
Not yet run on-device (no local Flutter/Dart toolchain in this environment). Logically this is now the two-part fix for the full symptom: POST_NOTIFICATIONS keeps the service (and :8440) alive through a Recents swipe when the OS respects it; this fix makes the download actually resume on the cold-starts that still happen regardless (OEM kills, force-stop, etc.) instead of silently freezing.

### Test
- [ ] Repeat the original repro: start download, kill from Recents, reopen. Download should resume progressing (not stay flat / not restart from 0%), and the record should pick up a fresh `torrentId` and an active poller if the engine actually lost the old torrent.
- [ ] Double-tapping Download/Retry on an already-downloading item still doesn't fire a second magnet POST (guard still applies for that path, since it doesn't pass `isResume`).
- [ ] A completed download is still left alone on reopen (unaffected -- different guard).

## 2026-10-15 -- FLAG_SECURE: block screenshots and Recents thumbnail

Implemented the queued "prevent screenshots while using the app" item.

### Fix -- DONE
- `android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt` -- added `onCreate()` override that sets `WindowManager.LayoutParams.FLAG_SECURE` on the activity's window. This is the stock Android mechanism: it blocks screenshots and screen recording while the app is in the foreground, and replaces the app's Recents-switcher thumbnail with a blank card. Applied unconditionally (no Dart-side toggle was asked for) -- native-only change, no Dart/plugin code involved.

### Open
Not yet run on-device. Worth confirming this doesn't also blank out system screenshots taken *by* this app of itself (it doesn't -- FLAG_SECURE only affects what other processes/the OS capture of this window) and doesn't interfere with PiP (separate mechanism, should be unaffected).

### Test
- [ ] Attempt a screenshot (hardware buttons or quick-settings shortcut) while the app is foregrounded -- should fail silently or show a "can't take screenshot" system toast, depending on OEM.
- [ ] Open the Recents switcher with the app running -- its card should be blank/black, not a live content thumbnail.
- [ ] Screen recording (built-in or third-party) shows a black frame for this app's window.
- [ ] PiP still works normally (this flag shouldn't touch it, but worth checking given PiP is already implemented in the same activity).

## 2026-10-15 -- Foreground service: re-verify instead of trusting a one-shot latch

Third piece of the "microserver dies / bolt goes grey" problem, requested as "persisting across any issue, hence never going gray."

### Root cause
`_startMicroServerBody()` only ever called `_startMicroServerForegroundTask()` once per process, gated by `if (!_foregroundServiceStarted)`. Once that flag flipped true, it stayed true for the rest of the process's life -- even on every later rebind the health watchdog (`MicroServerHealth.ensure()`) performs after two failed `:8440` probes. So if the service itself got killed independently of the Dart isolate surviving (an OEM background-process manager, the OS trimming the service specifically under memory pressure), nothing ever asked Android to start it again: the watchdog's rebind only re-bound the HTTP socket and reinitialised the torrent engine, leaving the app unprotected and foreground-service-less going forward -- so it just got killed again on the next backgrounding, no matter how many times the watchdog "fixed" it.

### Fix -- DONE
- `lib/micro-server.dart` -- `_startMicroServerBody()` now calls `FlutterForegroundTask.isRunningService` (confirmed via the plugin's API docs: a static `Future<bool>` getter) every time it runs, not just the first time, and calls `_startMicroServerForegroundTask()` again whenever it reports not running. Runs on both the initial start and every watchdog-triggered rebind, so the service gets re-established any time it's actually gone rather than relying on a latch that could go stale.

### Open
Not yet run on-device. This closes the last of the three independent gaps found in this area (battery-optimization exemption, POST_NOTIFICATIONS, and now foreground-service re-verification) -- together they mean the service should survive a Recents swipe, and self-heal if it's ever killed anyway, rather than the socket getting rebound while the app stays otherwise unprotected.

### Test
- [ ] Repeat the original repro several times in a row (start download, kill from Recents, reopen, repeat) -- bolt should recover every time, not just the first.
- [ ] If possible, force-stop just the notification/service (via Settings, not the whole app) while the app is backgrounded, then reopen -- service and bolt should still recover.

## 2026-10-15 -- The actual explanation for "only Force Stop recovers it"

User re-tested after the three fixes above and reported the same symptom, but with a precise new data point: a genuine Force Stop + reopen reliably brings the server and downloads back; a plain Recents-swipe kill + reopen still doesn't. That asymmetry is the real clue -- not a Samsung quirk (user suspected this and was right to doubt it).

### Root cause
`flutter_foreground_task` runs the app's real UI/`main()` work in one isolate and the service's own `TaskHandler` callback in a *separate* background isolate. Confirmed from the plugin's actual service source: when the task is removed (swipe from Recents) without `stopWithTask` set (our config), `onTaskRemoved()` doesn't stop the service -- it schedules a restart ~1s later via `RestartReceiver`. That restart re-creates the service and re-attaches the previously registered callback -- i.e. it revives the *background* isolate and re-runs its `TaskHandler`, **never `main()`**.

Our `TaskHandler` callback (`_microServerForegroundCallback`) was an empty no-op. So that restart brought back a live notification -- the service genuinely is running, `isRunningService` genuinely reports true -- while the real HTTP server and torrent engine, which only ever lived behind `main()`, stayed dead. A zombie: looks fine by every check, is dead underneath.

Force Stop differs because `forceStopPackage()` cancels the app's pending alarms/restarts outright, so that restart path never fires. The next open is a genuinely fresh launch -- real `main()`, real bootstrap -- which is why it "just worked."

### Fix -- DONE (Option 1: move the real bootstrap into the TaskHandler, + Option 2: harden against the resulting race)
- `lib/micro-server.dart` -- the foreground service's callback is now `_microServerTaskCallback`, which sets a real `_MicroServerTaskHandler`:
  - `onStart` calls `_startMicroServerBody()` -- the actual bootstrap -- so *any* restart path (zombie service-only restart, or a full fresh launch) re-establishes the real server, not just its notification.
  - `onRepeatEvent` calls `MicroServerHealth.instance.ensure()` on the service's own interval, as a second self-heal layer that works even while the user isn't in the app at all.
  - `onDestroy` just logs.
- Since this function can now be entered from two independent isolates (the UI's `main()` and the service's own `onStart`) that each have their *own* copy of every module-level variable here (`_server`, `_torrentEngineReady`, etc.), added two layers of race-hardening so they don't double-bootstrap or fight each other:
  1. At the very top of `_startMicroServerBody()`, before touching the DB, the foreground service, or the torrent engine: if `_server` is null in this isolate, probe `:8440` directly first. If something's already answering (the other isolate got there first), mark healthy and return instead of re-running the whole bootstrap.
  2. At the HTTP bind itself, if both bind attempts fail (most likely EADDRINUSE from the other isolate winning the race), probe before giving up -- if alive, treat it as a healthy handoff rather than a failure, instead of flipping the bolt grey over a socket that's actually fine.

### Open
Not yet run on-device. The known remaining gap: these two checks substantially narrow but don't provably eliminate the race window on the torrent-engine init step specifically (`LibtorrentFlutter.init()`) -- if both isolates somehow get past check #1 at nearly the same instant, both would attempt to initialise the native libtorrent engine independently, and I don't have verified documentation of how that FFI binding behaves with two concurrent sessions in one process. In practice the service's own startup (a real Android service launch through a plugin method channel) is slow enough relative to the UI isolate's path that the UI isolate should normally win and the service backs off at check #1 -- but this is reasoned from timing, not verified on-device.

### Test
- [ ] Repeat the original repro (start download, kill from Recents, reopen) several times in a row -- should now recover every time, including the very first reopen (previously only Force Stop worked).
- [ ] Check logs for "already served by another isolate" appearing on normal launches -- confirms the race-guard is firing as a backstop, not as the primary path (if it fires on every single launch, the ownership split isn't working as intended and is worth revisiting).
- [ ] Leave the app backgrounded (not force-stopped) for a while after a Recents swipe, without reopening -- `onRepeatEvent`'s self-heal should bring the bolt back even before the user returns, visible on next open.

## 2026-10-15 -- Logcat evidence: the two watchdogs were fighting each other

User pulled an on-device `adb logcat` after still seeing the same symptom post-fix. It showed the actual, concrete failure, not a theory:

```
⚡ :8440 down — rebinding micro-server (torrents left running)   [x2, ~0.4s apart]
🧲 torrent engine already running — not re-initialising          [x2]
❌ Failed to start micro-server: SocketException: Failed to create server socket
   (OS Error: The shared flag to bind() needs to be `true` if binding multiple
   times on the same (address, port) combination.), address = 0.0.0.0, port = 8440
```
...repeating every ~4-5 seconds, indefinitely.

### Root cause
Yesterday's fix added a second self-heal loop (`onRepeatEvent` calling `MicroServerHealth.instance.ensure()` inside the service's own isolate) alongside the pre-existing UI-isolate watchdog, each on its own ~5s timer. Whenever both isolates are alive at once (the ordinary case -- app open, service running), they raced: one isolate would close + rebind the socket at the exact moment the other's probe caught it mid-teardown, which made the second isolate ALSO decide to close + rebind -- forever, never stabilizing. Dart's own exception names the fix directly: `HttpServer.bind()` needs `shared: true` to let more than one isolate bind the same port without throwing.

### Fix -- DONE
- `lib/micro-server.dart`:
  - `HttpServer.bind()` / `bindSecure()` (all three call sites in `_startMicroServerBody`) now pass `shared: true`, so a second bind from either isolate joins the existing listener instead of throwing.
  - `_MicroServerTaskHandler.onRepeatEvent` no longer calls `ensure()` (which rebinds). It's now read-only -- probes and logs, nothing else -- removing the second competing rebind actor. `onStart` (the actual fix for the zombie-restart case) is unchanged. The UI's own watchdog remains the one active rebinder while the app is open.

### Open
Residual nuance, not yet device-verified: with `shared: true`, if both isolates ever do end up with a live listener bound at once (should now be rare/transient given the race is removed, rather than permanent), incoming requests are load-balanced across both listeners by the OS, and each isolate has its own independent torrent-engine state -- so a request could theoretically be answered by whichever listener happens to pick it up. In practice this should mostly resolve to a single long-lived listener per process now that the thrash is gone, but it's worth watching for if status/progress ever looks like it's flickering between two different views of the same download.

### Test
- [ ] Repeat the repro (start download, swipe-kill, reopen) with logcat running -- the "down/rebind/fail" loop should be gone entirely; expect at most one or two transient "already served elsewhere" / early-probe-skip lines, not a repeating cycle.
- [ ] Bolt recovers and stays steady (not flickering) with the app left open for a few minutes after a repro.
- [ ] Download actually resumes progressing, not just the bolt going green.

## 2026-10-15 -- Known regression from the above (confirmed, fix pending): mobile-share "prepare failed"

User confirmed the microserver persistence fix above actually works on-device ("works perfectly"). Separately reported the mobile-share route (phone-to-phone APK handshake, `_scanPrepare()` in page3.dart) now fails at the "Prepare" step.

### Root cause
`/share-session`'s "prepare" action calls `TrueSelfDiscovery.initialize()`, whose most reliable lookup (`APKSelfDiscovery._getViaPackageManager()`) depends on a custom `MethodChannel('package_info')` that's registered only inside `MainActivity.configureFlutterEngine()` (Kotlin). The foreground service's own background isolate (added in the TaskHandler fix above, so the service survives a Recents-swipe kill) runs a separate Flutter engine that never goes through `MainActivity`, so that channel doesn't exist there. Now that `shared: true` lets either isolate's HTTP listener answer an incoming request, whenever `/share-session` happens to land on the service's isolate, the package-manager lookup throws `MissingPluginException`, falls through to much less reliable fallback methods (install paths that don't match modern Android's actual layout, restricted directories), comes back empty, and the client sees "prepare failed."

### Fix -- DONE
User asked to keep using the mechanism that was already working (the real Package Manager lookup) rather than touch the now-confirmed-working isolate/service design again. Landed a third option instead of the two originally floated:

- `lib/micro-server.dart` -- `TrueSelfDiscovery` now keeps a small cross-isolate cache: a plain file (`own_apk_path_cache.txt` in the app documents directory) holding the last successfully-resolved APK path. `initialize()` checks this file first (plain `dart:io`, works identically in any isolate, no MethodChannel involved) before falling back to the channel-dependent `APKSelfDiscovery` lookup. Whichever isolate DOES successfully resolve the path via the real Package Manager channel (in practice, always the UI isolate, since that's the only one with it) writes it to this cache for the other isolate to read back.
- `lib/main.dart` -- `_startMicroServer()` now also calls `TrueSelfDiscovery.initialize()` once at startup (fire-and-forget, non-fatal on failure), so the cache is populated well before the user ever reaches the mobile-share screen, rather than waiting for the first "prepare" tap to race against whichever isolate answers it.

This leaves the TaskHandler/`shared: true` design (and the persistence fix it provides) completely untouched -- no isolate surgery, no native Kotlin changes, no unverified assumptions about the foreground-service plugin's internals or libtorrent_flutter's isolate safety.

### Open
Not yet run on-device. One edge case: a user who reaches the mobile-share screen within the very first second or two of a fresh app install, before the startup warm-up call has finished, could still hit the old failure mode once if that specific request lands on the service isolate before the cache file exists -- should self-heal on retry since by then the warm-up will have completed.

## 2026-10-15 -- Wallet list: same-amount credits were collapsing into one row

User noticed the app's own wallet/transaction list kept showing only 3 items despite 5 separate top-up (credit) events having gone through (confirmed against the admin dashboard's "All Transactions" table, which correctly showed all 5+ as distinct rows with repeated amounts -- 120 ST twice, 165 ST twice, etc.).

### Root cause
`_mergeTxLists()` (page3.dart) had a second dedup pass, on top of the correct transactionId-keyed merge, that collapsed any credit/gift/purchase_token rows sharing the same `(type, amount)` key -- "same amount = duplicate" was the assumption, meant to catch a synthetic client-side placeholder (`credit_e2_*`) still showing alongside the real, backend-confirmed record for that same top-up. But two genuinely separate top-ups of the same amount (topping up 120 ST twice, say) share that same key too, so this step silently hid real transactions any time an amount repeated -- 5 real credits could show as 3 rows.

### Fix -- DONE
- `lib/page3.dart` -- `_mergeTxLists()`: removed the amount-keyed collapse step entirely. The transactionId-keyed map at the top of the function (falling back to `id_$id`) already prevents the one real duplicate case -- the same record appearing in both the local cache and a live poll -- without touching distinct transactions that merely share an amount. The `credit_e2_` synthetic-seed filter just above (which drops the placeholder specifically by transaction-id prefix, not by amount) already handles the placeholder-vs-confirmed-record case this was meant for.

### Open
Not yet run on-device.

### Test
- [ ] Credit the wallet several times with repeated amounts (e.g. 120 ST twice, 165 ST twice) -- all should show as separate rows in the wallet list, matching the admin dashboard's transaction count.
- [ ] A genuine synthetic-seed-then-real-confirmation pair for the same top-up still collapses to one row (the credit_e2_ filter, unchanged, should still catch this).
- [ ] No duplicate rows appear when the same live-poll data is re-merged repeatedly (the transactionId-keyed map should still prevent that).

## 2026-10-15 -- Queued: token badge sized up another 20%

Labels were still running out of room in some transaction rows after the earlier +10% pass.

### Fix -- DONE
- `lib/page3.dart` -- `_badge()`: container 28.6px -> 34.32px (+20% on top of the earlier +10%, so +32% over the original 26px).
- `lib/theme/app_text_styles.dart` -- `badgeSmall`: 7.7px -> 9.24px, to match.

### Test
- [ ] Longer badge labels ("+120 ST", "−165 ST") fit cleanly within the circle at the new size, no clipping.
