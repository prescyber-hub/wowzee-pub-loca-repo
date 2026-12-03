# Sprint burst — 2026-10-24

## Play on display: both surfaces now log, harness collects both

Runs were being diagnosed from a symptom photographed off a TV plus guesswork
about which of three layers produced it. Both halves run the same app, so both
now keep a bounded ring buffer (`StreamDiag`, 400 events) served at
`/api/v1/diag`, and `scripts/stream_monitor.py` drains both at the end of a run
into one JSONL. The tester hands back a single file holding both sides.

`/api/v1/diag` is deliberately **not** session-gated, unlike `/display/status`:
a failed run is exactly when there is no valid session left to present.

### Fixes
- Watchdog no longer tears down its own live serve socket; it logs the save.
- `_maybeRetrySoftwareDecode` was dead code — never called. Replaced by
  `_classifyFrameLoss`, which **is** wired into the decode probe and classifies
  rather than switching decoders.
- `buffered_ahead` was hardcoded `0.0`, so a TV holding minutes of runway
  reported an empty buffer and a deep cache looked identical to a starved
  stream. It is now mpv's own `demuxer-cache-duration`.
- `reportStage` logs transitions only. A line per prefill tick buried the four
  moments that explain a run.

### Verdict now splits what was one class
| frames lost in | class | fix |
| --- | --- | --- |
| the decoder | `decode-bound` | smaller profile |
| the video output | `render-bound` | SurfaceView path |
| unknown | `frame-loss-unsplit` | update kiosk, re-run |

These call for opposite work, and conflating them is what sent sprints at the
wrong layer. `mediacodec-copy` hauls every frame back to the CPU and re-uploads
it as a GL texture — ~3MB/frame at 1080p, twice, 25–30×/s — so render-bound is
the standing hypothesis. Without `drops_decoder` the split is unknowable, so
the harness says so instead of guessing.

### Test
- [ ] Run `python3 scripts/stream_monitor.py --kiosk <ip> --seconds 180`,
      press play, and send back the single JSONL it names at the end.
- [ ] Verify `buffered_ahead_secs` is non-zero while the TV is playing.
- [ ] Record `frames_dropped_decoder` vs `frames_dropped_vo` — that ratio
      decides the next sprint.
- [ ] Cheap control: play a 720p file. If the loss disappears, the ceiling is
      bandwidth; if it does not, it is the texture path.

---

## Episode cover chip: drop the "Series" label

Supersedes the cover format recorded on 2026-10-22.

- Was: `50 ST · Series · S1 · 6 eps`
- Now: `50 ST · S1 · 6 eps`

Once the season tags are present they already say it is a series. Movies still
read `50 ST · Movie`, and a show with no episodes loaded keeps the bare
`Series` — nothing follows it there, so dropping it would leave just a price.
Font 14 → 17 (+20%).

### Test
- [ ] Slow Horses cover reads `15 ST · S1 S2 S6 · 3 eps`.
- [ ] A show with many seasons (`S1 S2 S3 S4 · 48 eps`) does not ellipsize at
      the larger size — the chip is `maxLines: 1`. Dropping `Series · ` frees
      nine characters, which more than pays for +20%, but check it on glass.

---

## Dead code: the APK's local M-Pesa / mining / zap engine was vestigial

`lib/` 34,552 → 31,862 lines (−2,690, 7.8%); 58 → 50 files. Dead declarations
79 → 2, both kept deliberately.

Measured by reference counting, not `flutter analyze`: nine files nothing
imported (including from `test/`), then four rounds of cascade removal, since
each removal orphaned more helpers.

The largest removal is a whole feature path, not scattered cruft. The APK's own
receipt parser, confidence scorer, zap eligibility check, chainz verification
and local mining reward engine were all unreachable — parsing and rewards live
on chainz2, the same move the manifest records when it dropped
`READ_SMS`/`RECEIVE_SMS`. `receipt_service.dart` 442 → 74 lines, keeping only
the shared HTTP client and one status poll, which also broke a
`store ↔ receipt_service` import cycle.

Also: `AppConfig.tokensForKsh` was dead while `store.dart` hardcoded the same
`× 1.2` — `store.dart` now calls it, with `amountPaid` coerced to `double`
first, because it arrives dynamic from the SMS parser and an `int` would have
thrown at runtime on a real payment. chainz2 still has ~8 hardcoded `× 1.2`
sites, and `app.py:888`/`1699` use `0.8`/`0.2` for non-digital items.
`page1.dart` imported `activation_manager.dart` twice. An `if (false)` branch
in the mining reward path could never execute.

### Kept on purpose — missing wiring, not dead weight
- `SessionManager.cleanupExpiredSessions`, commented "run via cron/timer" and
  called by nothing, so **sessions never expire**.
- `stopMicroServer`, so nothing stops the server.

### Test
- [ ] `flutter analyze` — nothing here is compiler-verified; there is no
      Flutter toolchain in the authoring environment. This is the real gate on
      2,690 deleted lines.
- [ ] Paste a real M-Pesa confirmation and confirm tokens still credit at
      `floor(ksh × 1.2)` (the one behaviour the `tokensForKsh` switch touches).
- [ ] Landing card, update chip, `/share`, and play-on-display all still work.

---

## Signing key was committed; rotated

`.gitignore` ignored `key.properties`/`*.jks` and then un-ignored two of them
by name, so `android/key.properties` — passwords included — and
`android/app/ci-upload.jks` sat in the repo from `fc360d4`. The workflow also
had the store and key passwords as literals, and still has live Supabase S3
credentials as plaintext `||` fallbacks.

Rotated to `wowzee_release` (4096-bit RSA, SHA384, 30y). CI takes the keystore
from `ANDROID_KEYSTORE_B64`.

Until those secrets are set CI still **builds**: it warns, sets
`UNSTABLE_SIGNING=1`, and falls back to debug signing. A red run puts no APK
in anyone's hands, which defeats the point of the job. The fallback costs a
per-runner signature, so in-place upgrades fail — but that is free this cycle,
because the rotation already broke in-place updates for every installed
device. An APK from a warned run is **fresh-install only**.

**Either way, the rotation breaks in-place updates.** Uninstall Wowzee before
installing anything from this sprint.

### check-apk-share gained
- Hard: no signing material tracked, ever (`ls-files` on
  `*key.properties`/`*.jks`/`*.keystore`/`*.p12`/`*.pepk`), and no `!`
  un-ignore exception in `.gitignore` — that one line is how the key got in.
- Hard: workflow must source the keystore from secrets, must not reference the
  retired `ci-upload.jks`, must not hardcode a signing password.
- Invariant #8 **reworked**: it used to *require* the workflow reference the
  committed `ci-upload.jks`, so the check was holding the leak open. Same
  requirement in substance — one stable cert per run — only the key's source
  moved.
- New non-blocking `⏳ peg()` channel for migrations that can only be cleared
  by hand outside the tree. Four are open; see `docs/pending-migrations.md`.
  Non-blocking on purpose, so testing continues while they are worked through.

All four new hard guards were negative-tested (each verified to fire when
violated, then restored byte-identical).

### Test / owed — not clearable by a commit
- [ ] Purge the key from history (`git filter-repo`), force-push, re-clone
      everywhere. A `pull` after a rewrite reintroduces the old objects.
- [ ] Add the four `ANDROID_*` signing secrets, or CI fails by design.
- [ ] Rotate the E2/Supabase S3 key at the provider. Removing the text from the
      workflow does **not** revoke it.
- [ ] Decide `applicationId`: `com.example.loca_v6` is the template default,
      weighted by Play Protect and rejected by Play outright. Renaming is
      equally breaking, so bundling it with this rotation costs one reinstall
      instead of two.
- [ ] Pin `minSdk`, then drop `enableV1Signing` if it is ≥ 24.
