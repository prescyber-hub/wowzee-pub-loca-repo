#!/usr/bin/env bash
# Guard for "App not installed as package appears to be invalid".
#
# That one installer message has had six different causes in this repo
# (see docs/sprint-burst_2026-10-12.md, -10-14.md, -10-15.md). Each fix held
# until something else quietly undid it or a different cause surfaced.
# This script pins every fix that can be checked from source, so a change
# that reopens one fails here -- in CI, at commit time, and at the end of a
# Claude Code session -- instead of on a phone.
#
# Usage:
#   scripts/ci/check-apk-share.sh          # exit 1 on any violation (CI, pre-commit)
#   scripts/ci/check-apk-share.sh --hook   # exit 2, report on stderr (Claude Code Stop hook)
set -uo pipefail

MODE="${1:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SERVER="$ROOT/lib/micro-server.dart"
PAGE3="$ROOT/lib/page3.dart"
WORKFLOW="$ROOT/.github/workflows/flutter-apk-build.yml"

fail=0
problems=()
pending=()
bad() { problems+=("$1"); fail=1; }
# A migration we have decided on but not finished. Reported on every run --
# commit, push, end of session -- but never blocks, because these are cleared
# by hand outside the tree (history rewrite, repo secrets, a package rename)
# and blocking on them would stop the testing they exist to support.
# Each entry should name what clears it.
peg() { pending+=("$1"); }
# Code only: comments quote the old bad patterns on purpose. Filtered once
# into variables -- piping into `grep -q` under pipefail reports a MATCH as
# failure (grep -q exits early, the upstream grep dies of SIGPIPE), which
# would silently skip exactly the regressions this script exists to catch.
code() { grep -vE '^[[:space:]]*//' "$1" || true; }

[ -f "$SERVER" ] || { echo "check-apk-share: $SERVER not found" >&2; exit 0; }
server_code="$(code "$SERVER")"
page3_code=""
[ -f "$PAGE3" ] && page3_code="$(code "$PAGE3")"

# Body of handleDownloadApk only (up to the debug-response helper after it).
download_body="$(awk '/^Future<void> handleDownloadApk\(/{p=1} /^Future<void> _serveDebugResponse\(/{p=0} p' <<<"$server_code")"
[ -n "$download_body" ] || bad "handleDownloadApk() not found in micro-server.dart"

# 1. Exact size on the wire. Without Content-Length the TV keeps a truncated
#    APK as if whole. (2026-10-15)
grep -q 'headers.contentLength = length' <<<"$download_body" \
  || bad "/download-apk must set headers.contentLength (truncated APKs pass as complete without it)"

# 2. Backpressure + honest progress: addStream, never a bare add() loop that
#    buffers the whole APK and reports it "sent". (2026-10-15)
grep -q 'addStream(' <<<"$download_body" \
  || bad "/download-apk must stream with response.addStream() (backpressure, real progress)"
if grep -qE 'response\.add\(chunk\)' <<<"$server_code"; then
  bad "found response.add(chunk) in micro-server.dart: buffers the APK in memory and fakes progress"
fi

# 3. One connection, never ranges. A same-size, wrong-content download
#    (sha256 ee5f4acd... on the phone vs CI's a1d4434f..., build 299) is what
#    a parallel-slice / resumed download stitched back wrongly looks like;
#    browsers only do that when the server advertises Range. (2026-10-15)
grep -q "acceptRangesHeader, 'none'" <<<"$download_body" \
  || bad "/download-apk must send Accept-Ranges: none (no parallel/resumed splicing)"
if grep -q 'partialContent' <<<"$download_body"; then
  bad "/download-apk must not answer with 206: serve the APK whole on one connection"
fi

# 4. One server, one engine: no shared bind between isolates. (2026-10-15)
if grep -qE '^[[:space:]]*shared:[[:space:]]*true' <<<"$server_code" \
   || grep -qE 'HttpServer\.bind[A-Za-z]*\(.*shared:[[:space:]]*true' <<<"$server_code"; then
  bad "HttpServer bind uses shared: true -- two isolates, two engines, split share session"
fi

# 5. Downgrade guard: refuse to share an older build to a newer receiver --
#    Android reports VERSION_DOWNGRADE as "package appears to be invalid".
#    (2026-10-15; a /share-only cause -- it does not explain a fresh CI
#    APK failing, see the emulator install job in the workflow for that)
grep -q "_receiverRejectsAsDowngrade(" "$SERVER" \
  || bad "share Prepare must run _receiverRejectsAsDowngrade() (older APK -> newer receiver = 'invalid')"
grep -q "'version_code'" "$SERVER" \
  || bad "/api/status must report version_code (the downgrade guard reads it off the receiver)"

# 6. The sender's face trusts only the server's 'complete'. (2026-10-15)
if grep -qE 'sent >= total' <<<"$page3_code"; then
  bad "page3.dart treats sent >= total as done; only status == 'complete' (flushed) counts"
fi

# 7a. Play on display — phone-strict preload (2026-10-16).
#     TV pulls sequential Range segments FROM THE PHONE ONLY until ~30%
#     (PlaybackCacheService.start + readyFraction), then plays local proxy
#     with direct streamUrl fallback. The old ban on the cache was for
#     unbounded per-piece blocking; the gated path is intentional.
#     Phone file route must still support Range (206) for the cache.
KIOSK="$ROOT/lib/widgets/display_kiosk.dart"
if [ -f "$KIOSK" ]; then
  kiosk_code="$(code "$KIOSK")"
  # Multiline-safe: instance\n.start( must still count as preload.
  if ! tr '\n' ' ' <<<"$kiosk_code" | grep -qE 'PlaybackCacheService\.instance[[:space:]]*\.start\('; then
    bad "display_kiosk.dart must phone-strict preload via PlaybackCacheService.start"
  fi
  grep -q 'readyFraction' <<<"$kiosk_code" \
    || bad "PlaybackCacheService.start must use readyFraction (~30% from phone before play)"
  grep -qE 'player\.open\(Media\(' <<<"$kiosk_code" \
    || bad "display_kiosk.dart must open Media(...) after preload (cache URL or phone streamUrl)"
fi
serve_body="$(awk '/^Future<void> _torrentServeFile\(/{p=1} p&&/^}/{print; p=0} p' <<<"$server_code")"
grep -q 'partialContent' <<<"$serve_body" \
  || bad "_torrentServeFile must keep Range/206 (TV seek and normal-speed playback need it)"

if [ -f "$WORKFLOW" ]; then
  # 7. Monotonic versionCode, or every newer device sees older builds as
  #    downgrades. (2026-10-12)
  grep -q -- '--build-number=${{ github.run_number }}' "$WORKFLOW" \
    || bad "CI must build with --build-number=\${{ github.run_number }} (monotonic versionCode)"
  # 8. Stable signing key. (2026-10-12; reworked 2026-10-24)
  #    This used to demand the workflow reference the COMMITTED
  #    android/app/ci-upload.jks. That invariant pinned a key, and the
  #    passwords protecting it, inside the repo -- so the check was holding
  #    the leak open. The requirement is unchanged in substance (one stable
  #    cert for every run, never a per-runner debug key); only the source of
  #    the key moved to repo secrets.
  # Comments are stripped first: the step's own explanation names the retired
  # key deliberately, so matching raw text would flag the documentation.
  workflow_code="$(grep -vE '^[[:space:]]*#' "$WORKFLOW" || true)"
  grep -q 'ANDROID_KEYSTORE_B64' <<<"$workflow_code" \
    || bad "CI must take the signing keystore from secrets.ANDROID_KEYSTORE_B64 (never a committed .jks)"
  if grep -qE 'ci-upload\.jks' <<<"$workflow_code"; then
    bad "workflow still uses the retired, compromised ci-upload.jks"
  fi
  # 8b. No signing password may be written in the workflow. They were literals
  #     here until 2026-10-24, which is why the key had to be rotated.
  if grep -qE '^[[:space:]]*(storePassword|keyPassword)=[^$]' <<<"$workflow_code"; then
    bad "workflow hardcodes a signing password: pass it through secrets"
  fi
  # 9. Strict apksigner, and zip alignment (apksigner does not check it).
  #    (2026-10-14, 2026-10-15)
  grep -q 'apksigner" verify' "$WORKFLOW" || grep -q 'apksigner verify' "$WORKFLOW" \
    || bad "CI 'Verify APK integrity' must run apksigner verify"
  grep -q 'zipalign' "$WORKFLOW" \
    || bad "CI 'Verify APK integrity' must run zipalign -c (page-aligned native libs)"
  # 10. Every build publishes the sha256 of the bytes apksigner verified, so
  #     a damaged copy is provable in one command. (2026-10-15: build 299 on
  #     the phone failed "v2 digest of contents did not verify" -- altered
  #     after CI, not a build defect)
  grep -q 'sha256sum "$UNIVERSAL_DST"' "$WORKFLOW" \
    || bad "CI must publish the APK's sha256 (proves whether a device copy was damaged after CI)"
  # 11. Only the universal APK is published as latest. (2026-10-14)
  if grep -nE 'x86_64.*latest\.apk|latest\.apk.*x86_64' "$WORKFLOW" >/dev/null; then
    bad "CI publishes an x86_64-only APK as latest.apk"
  fi
fi

# ---- Standing dev rules (2026-10-15) ----------------------------------------
# 12. Screen capture stays PAUSED until we finish (we test from screenshots).
#     DEV-PEG: drop this check when production re-enables FLAG_SECURE.
#     Prefer the real applicationId MainActivity (com.wowzee.loca); the
#     legacy com.example.loca_v6 path may be a one-line stub after package moves.
MAIN_ACT=""
for cand in \
  "android/app/src/main/kotlin/com/wowzee/loca/MainActivity.kt" \
  "android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt"
do
  if [ -f "$cand" ] && grep -q 'const val SECURE_SCREEN' "$cand" 2>/dev/null; then
    MAIN_ACT="$cand"
    break
  fi
done
if [ -n "$MAIN_ACT" ]; then
  grep -q 'const val SECURE_SCREEN = false' "$MAIN_ACT" \
    || bad "screen capture must stay paused in dev (MainActivity SECURE_SCREEN = false)"
elif [ -f "android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt" ] \
  || [ -f "android/app/src/main/kotlin/com/wowzee/loca/MainActivity.kt" ]; then
  bad "screen capture must stay paused in dev (MainActivity SECURE_SCREEN = false)"
fi
# 13. The in-app update UX stays on the landing card (build 303 behaviour):
#     AppUpdateService checked on start/resume, its state drives the chip.
#     onChipTap is often split across lines in dartfmt output — match that form.
PAGE3="lib/page3.dart"
if [ -f "$PAGE3" ]; then
  p3=$(cat "$PAGE3")
  grep -q 'AppUpdateService.instance.addListener(_onAppUpdateChanged)' <<<"$p3" \
    || bad "landing card must listen to AppUpdateService (update shown on the card)"
  grep -q '_landingUpdateUi()' <<<"$p3" \
    || bad "landing card must render the update state (_landingUpdateUi)"
  # Dartfmt may split the ternary across lines; flatten whitespace so the
  # logical onChipTap form matches regardless of line breaks.
  p3_flat="$(tr '\n' ' ' <<<"$p3")"
  if ! grep -qE 'onChipTap:[[:space:]]*_landCapture == _LandCapture.none \? update\?\.onTap' <<<"$p3_flat" \
    && ! grep -qE '_landCapture == _LandCapture.none[[:space:]]*\?[[:space:]]*update\?\.onTap' <<<"$p3_flat"; then
    bad "landing chip must stay the update action (tap to download / install)"
  fi
fi

# ---- Kiosk reachability (2026-10-24) ----------------------------------------
# 13b. The TV must be able to start its own kiosk. :8440 exists only while the
#      app runs, and nothing can launch it from outside any more: network ADB
#      went in 4c2cb76 (Play Protect "remote access tool" signature) and DIAL
#      launches only by REGISTERED app name, so a sideloaded APK gets a 404 no
#      matter what it is called -- proven on the Google TV Streamer, which
#      answers 200 for YouTube and 404 for all three of our ids. Losing the
#      boot receiver puts the display back to "not reachable" with no
#      remaining way in, and that reads as a network fault for days.
MANIFEST="$ROOT/android/app/src/main/AndroidManifest.xml"
BOOT_RECV="$ROOT/android/app/src/main/kotlin/com/loca_v6/tvremote/KioskBootReceiver.kt"
if [ -f "$MANIFEST" ]; then
  grep -q 'KioskBootReceiver' "$MANIFEST" \
    || bad "manifest must register KioskBootReceiver (without it nothing can start the kiosk on a TV)"
  grep -q 'RECEIVE_BOOT_COMPLETED' "$MANIFEST" \
    || bad "manifest must keep RECEIVE_BOOT_COMPLETED (kiosk autostart)"
  grep -q 'MY_PACKAGE_REPLACED' "$MANIFEST" \
    || bad "boot receiver must also catch MY_PACKAGE_REPLACED (every APK update stops the kiosk)"
fi
if [ -f "$BOOT_RECV" ]; then
  grep -q 'FEATURE_LEANBACK' "$BOOT_RECV" \
    || bad "KioskBootReceiver must gate on leanback/TV so phones never autostart a kiosk"
fi

# ---- Signing-material containment (2026-10-24) ------------------------------
# 14. No signing material tracked, ever again. .gitignore ignored these and
#     then un-ignored two of them by name, so android/key.properties (with its
#     passwords) and android/app/ci-upload.jks sat in the repo from fc360d4.
#     These are hard failures, not pegs: it is a one-line .gitignore edit to
#     reopen, and reopening it re-publishes the app signing key.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  tracked_keys="$(git -C "$ROOT" ls-files -- \
      '*key.properties' '*.jks' '*.keystore' '*.p12' '*.pepk' 2>/dev/null || true)"
  if [ -n "$tracked_keys" ]; then
    bad "signing material is tracked again: $(tr '\n' ' ' <<<"$tracked_keys")"
  fi
fi
if grep -qE '^[[:space:]]*!.*(key\.properties|\.jks|\.keystore)' "$ROOT/.gitignore" 2>/dev/null; then
  bad ".gitignore un-ignores signing material (a '!' exception) -- that is how the key got committed"
fi

# ---- Pending migrations (opened 2026-10-24) ---------------------------------
# Decided, not finished. Reported every run so they cannot be forgotten;
# non-blocking so field testing continues while they are worked through.

# P1. The rotated-away key is still reachable in history. Untracking the file
#     does not remove it from past commits, so the old key remains extractable
#     by anyone with read access until history is rewritten.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  # Captured into a variable, NOT piped into grep -q: under pipefail a match
  # makes grep exit early, git dies of SIGPIPE, and the pipeline reports
  # failure -- so the peg would silently never fire. Same trap as the note on
  # code() above.
  key_history="$(git -C "$ROOT" log --all --format=%h -- \
      'android/app/ci-upload.jks' 'android/key.properties' 2>/dev/null || true)"
  if [ -n "$key_history" ]; then
    peg "old signing key still reachable in git history ($(wc -l <<<"$key_history" | tr -d ' ') commit(s)) -- clear with: git filter-repo --invert-paths --path android/app/ci-upload.jks --path android/key.properties, then force-push and have every clone re-clone"
  fi
fi

# P2. Package name. com.example.* is the Android template default; Play
#     Protect weights it heavily and Play will not accept the package at all.
#     Changing it is as breaking as the key rotation, so the two belong in one
#     migration rather than two.
APP_GRADLE="$ROOT/android/app/build.gradle.kts"
if [ -f "$APP_GRADLE" ] && grep -qE 'applicationId\s*=\s*"com\.example\.' "$APP_GRADLE"; then
  peg "applicationId is still com.wowzee.loca -- rename with the key rotation, not after it (both break in-place updates; doing them together costs one migration)"
fi

# P3. The literals are out of the workflow, but removing text revokes nothing.
#     The OLD project's S3 pair (ehaumqgqalhymlxyxexj / wowzee-bot) was public
#     for as long as it sat in a tracked file, and it stays valid until it is
#     deleted in that project's dashboard.
# Captured, never piped into grep -q: under pipefail a match makes grep exit
# early, git dies of SIGPIPE and the pipeline reports failure, so the peg would
# silently never fire. Third time this trap has bitten in this file -- see the
# note on code() at the top.
e2_history="$(git -C "$ROOT" log --all --format=%h -S'E2_ACCESS_KEY' \
    -- "$WORKFLOW" 2>/dev/null || true)"
if [ -n "$e2_history" ]; then
  peg "the OLD project's S3 key pair is still in git history and remains VALID until revoked in the ehaumqgqalhymlxyxexj dashboard -- deleting the text did not revoke it"
fi
# P3b. Hard: a credential literal must never come back. Only non-secret values
#      (bucket, region, public base, endpoint) may keep a `||` default.
# Matches only the YAML form `${{ secrets.X || 'literal' }}`. A bare shell
# `||` between two test expressions is ordinary control flow and must not trip
# this -- the step's own "are the secrets set" guard is written that way.
if grep -qE 'secrets\.(E2_ACCESS_KEY|E2_SECRET|SUPABASE_SERVICE_ROLE_KEY)[[:space:]]*\|\|' "$WORKFLOW" 2>/dev/null; then
  bad 'workflow gives a credential a literal fallback; use secrets with no default'
fi
if grep -qE "sb_secret_[A-Za-z0-9]" "$WORKFLOW" 2>/dev/null; then
  bad "a Supabase secret key is written into the workflow"
fi

# P4. Signing scheme. V1 (JAR) signing is only needed below API 24 and is the
#     scheme behind the Janus tampering class. minSdk is not pinned here (it
#     inherits flutter.minSdkVersion), so V1 cannot be dropped safely until it
#     is known.
if [ -f "$APP_GRADLE" ] && grep -q 'enableV1Signing = true' "$APP_GRADLE"; then
  if grep -qE 'minSdk\s*=\s*flutter\.minSdkVersion' "$APP_GRADLE"; then
    peg "V1 signing is on and minSdk is unpinned -- pin minSdk explicitly, then drop enableV1Signing if it is >= 24"
  fi
fi

if [ "${#pending[@]}" -gt 0 ]; then
  {
    echo "⏳ check-apk-share: ${#pending[@]} pending migration(s) -- not blocking:"
    for p in "${pending[@]}"; do echo "   - $p"; done
    echo "   Detail: docs/pending-migrations.md"
  } >&2
fi

if [ "$fail" -eq 0 ]; then
  [ "$MODE" = "--hook" ] || echo "✅ check-apk-share: all APK-install invariants hold"
  exit 0
fi

{
  echo "❌ check-apk-share: a change reopens a known 'package appears to be invalid' cause:"
  for p in "${problems[@]}"; do echo "   - $p"; done
  echo "   History: docs/sprint-burst_2026-10-15.md ('package appears to be invalid' entry)."
} >&2
[ "$MODE" = "--hook" ] && exit 2
exit 1
