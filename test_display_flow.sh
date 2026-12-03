#!/bin/bash
# =============================================================================
# test_display_flow.sh — end-to-end smartphone→TV display test on local AVDs
#
# Pulls the LATEST signed APK from GitHub Releases, installs it on both the
# Pixel (sender) and Android TV (display) emulators, verifies each took the
# right role, bridges emulator networking, and smoke-tests the display
# endpoints. Manual playback verification is guided at the end.
#
# Prereqs: start_avds.sh has booted both AVDs; gh OR a GITHUB_TOKEN with repo
# read; ANDROID_HOME reachable (same discovery as start_avds.sh).
# =============================================================================
set -uo pipefail

REPO="garfieldotieno/loca_v6"
PKG="com.example.loca_v6"
PORT=8440
APK="/tmp/loca_v6-latest.apk"

# --garage : build a garage-mode APK locally instead of pulling the release,
#            so ENT rows are immediately in a 'Play'-ready state (no real
#            download needed to exercise the display flow). Signed with the
#            SAME keystore as CI when android/key.properties is present, so it
#            still installs over release builds.
BUILD_GARAGE=0
for arg in "$@"; do
  case "$arg" in
    --garage) BUILD_GARAGE=1 ;;
    -h|--help) echo "Usage: $0 [--garage]"; exit 0 ;;
  esac
done

log() { echo -e "\033[1;36m▶ $*\033[0m"; }
ok()  { echo -e "\033[1;32m✓ $*\033[0m"; }
err() { echo -e "\033[1;31m✗ $*\033[0m"; }
die() { err "$*"; exit 1; }

# ---- SDK discovery (mirrors start_avds.sh) ----------------------------------
if [ -z "${ANDROID_HOME:-}" ]; then
  for c in "$HOME/Android/Sdk" "$HOME/android-dev/android-sdk" "/usr/local/lib/android-sdk" "/opt/android-sdk"; do
    [ -d "$c/platform-tools" ] && { export ANDROID_HOME="$c"; break; }
  done
fi
[ -n "${ANDROID_HOME:-}" ] || die "Android SDK not found (set ANDROID_HOME)"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

# ---- 1. Get the APK: either build garage locally, or fetch the release -----
if [ "$BUILD_GARAGE" -eq 1 ]; then
  log "Building GARAGE-mode APK locally..."
  command -v flutter >/dev/null || die "flutter not on PATH (needed for --garage)"
  CFG="lib/config/app_config.dart"
  [ -f "$CFG" ] || die "Run from the repo root ($CFG not found)"

  # Flip MODE 'prod' -> 'garage'. MODE spans two lines, so target the value
  # line specifically. Always restore on exit, even on failure/Ctrl-C, so the
  # working tree is never left mutated.
  cp "$CFG" "$CFG.bak"
  restore_cfg() { [ -f "$CFG.bak" ] && mv "$CFG.bak" "$CFG" && log "Restored $CFG (MODE reverted)"; }
  trap restore_cfg EXIT INT TERM
  # The value sits on the line after "static const String MODE =":
  sed -i "/static const String MODE =/{n;s/'[a-z]*';/'garage';/}" "$CFG"
  grep -A1 "static const String MODE" "$CFG" | grep -q "'garage'" \
    || die "Failed to set MODE=garage (file format changed?)"
  ok "MODE set to garage"

  # Sign with the CI keystore if it's present, so the garage APK installs
  # over release builds. Otherwise Gradle debug-signs it (fine for a fresh
  # install, but it won't upgrade a release-signed app -- warn).
  if [ -f android/key.properties ] && ls android/*.jks >/dev/null 2>&1; then
    ok "Release keystore present — garage APK will be release-signed"
  else
    err "No android/key.properties + .jks — garage APK will be DEBUG-signed."
    err "It will NOT install over a release build; uninstall first if needed."
  fi

  # Ensure deps are resolved before building (a fresh clone/reset often has
  # no .dart_tool yet -- the usual cause of a first-build failure).
  log "flutter pub get..."
  flutter pub get 2>&1 | tail -8 || die "pub get failed"

  log "flutter build apk --release (verbose — full output below)..."
  set -o pipefail
  if ! flutter build apk --release --verbose 2>&1 | tee /tmp/garage_build.log; then
    err "flutter build failed. Full log: /tmp/garage_build.log"
    err "Last 40 lines:"
    tail -40 /tmp/garage_build.log
    restore_cfg; trap - EXIT INT TERM
    die "Garage build failed (see above / /tmp/garage_build.log)"
  fi
  set +o pipefail
  BUILT="build/app/outputs/flutter-apk/app-release.apk"
  [ -s "$BUILT" ] || die "Build reported success but produced no APK"
  cp "$BUILT" "$APK"
  restore_cfg; trap - EXIT INT TERM
  ok "Garage APK built → $APK ($(du -h "$APK" | cut -f1))"
else
  log "Fetching latest release APK from $REPO..."
  API="https://api.github.com/repos/$REPO/releases/latest"
  AUTH=()
  [ -n "${GITHUB_TOKEN:-}" ] && AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
  DL_URL=$(curl -s "${AUTH[@]}" -H "User-Agent: loca-test" "$API" \
    | grep -o '"browser_download_url": *"[^"]*app-release.apk"' \
    | head -1 | sed 's/.*"browser_download_url": *"//; s/"$//')
  [ -n "$DL_URL" ] || die "Could not resolve latest release asset. Set GITHUB_TOKEN (private repo)."
  TAG=$(curl -s "${AUTH[@]}" -H "User-Agent: loca-test" "$API" | grep -o '"tag_name": *"[^"]*"' | head -1 | sed 's/.*: *"//; s/"//')
  log "Latest release: $TAG"
  curl -sL "${AUTH[@]}" -H "User-Agent: loca-test" "$DL_URL" -o "$APK" || die "Download failed"
  [ -s "$APK" ] || die "Downloaded APK is empty"
  ok "APK downloaded ($(du -h "$APK" | cut -f1)) → $APK"
fi

# ---- 2. Identify the two emulators ------------------------------------------
log "Identifying booted emulators..."
adb start-server >/dev/null 2>&1
mapfile -t DEVICES < <(adb devices | grep -w "device" | grep "emulator" | awk '{print $1}')
[ "${#DEVICES[@]}" -ge 2 ] || die "Need 2 emulators booted; found ${#DEVICES[@]}. Run ./start_avds.sh first."

PIXEL=""; TV=""
for d in "${DEVICES[@]}"; do
  # TV images expose the leanback feature — the same signal DeviceRole._detect() uses.
  if adb -s "$d" shell pm list features 2>/dev/null | grep -qiE "leanback|software.tv"; then
    TV="$d"; else PIXEL="$d"; fi
done
[ -n "$PIXEL" ] && [ -n "$TV" ] || die "Could not distinguish Pixel vs TV. Pixel='$PIXEL' TV='$TV'"
ok "Sender (Pixel): $PIXEL   |   Display (TV): $TV"

# ---- 3. Install on both -----------------------------------------------------
for d in "$PIXEL" "$TV"; do
  log "Installing on $d..."
  # -r reinstall keeps data; -d allows downgrade; -g grants runtime perms.
  # Because every published build now shares ONE signing key, -r works across
  # builds (the whole point of the keystore work).
  if ! adb -s "$d" install -r -g "$APK" 2>/tmp/install_$d.log; then
    err "Reinstall failed on $d, trying clean install (data will be wiped)..."
    adb -s "$d" uninstall "$PKG" >/dev/null 2>&1
    adb -s "$d" install -g "$APK" || { cat /tmp/install_$d.log; die "Install failed on $d"; }
  fi
  ok "Installed on $d"
done

# ---- 4. Force clean role detection, then launch -----------------------------
# Clear the cached is_display_bot pref so _detect() runs fresh on this boot.
log "Launching apps (roles auto-detect: TV→kiosk via leanback, Pixel→sender)..."
for d in "$PIXEL" "$TV"; do
  adb -s "$d" shell am force-stop "$PKG" >/dev/null 2>&1
  adb -s "$d" shell pm clear "$PKG" >/dev/null 2>&1   # fresh SharedPreferences → clean detection
  adb -s "$d" shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
done
log "Waiting 25s for both microservers to bind :$PORT..."
sleep 25

# ---- 5. Confirm each role from logcat ---------------------------------------
check_role() {
  local dev="$1" want="$2"
  local role
  role=$(adb -s "$dev" logcat -d 2>/dev/null | grep -oE "Device role: (DISPLAY BOT|STANDARD)" | tail -1)
  echo "   $dev → ${role:-<not logged>}"
  echo "$role" | grep -q "$want"
}
log "Verifying roles from logcat..."
check_role "$TV" "DISPLAY BOT" && ok "TV is DISPLAY BOT" || err "TV role wrong — display flow will not work"
check_role "$PIXEL" "STANDARD"  && ok "Pixel is STANDARD" || err "Pixel role wrong"

# ---- 6. Bridge emulator networking ------------------------------------------
# CRUCIAL: the two emulators cannot reach each other's 10.0.2.15 directly.
# We forward each emulator's :8440 to a distinct HOST port, so from the host
# we can hit both, and (via adb reverse) each emulator can reach the host.
log "Bridging networking (host loopback ↔ each emulator)..."
adb -s "$PIXEL" forward tcp:18440 tcp:$PORT >/dev/null   # host:18440 → Pixel :8440
adb -s "$TV"    forward tcp:18441 tcp:$PORT >/dev/null   # host:18441 → TV    :8440
# So the SENDER (Pixel) can dial the DISPLAY (TV) via the host, expose host:18441
# back into the Pixel as its own localhost-ish target:
adb -s "$PIXEL" reverse tcp:28441 tcp:18441 >/dev/null   # Pixel :28441 → host:18441 → TV :8440
ok "Forwards: host:18440→Pixel  host:18441→TV   |   reverse: Pixel:28441→TV"

# ---- 7. Smoke-test the endpoints from the host ------------------------------
log "Smoke-testing display endpoints..."
TV_STATUS=$(curl -s "http://localhost:18441/api/v1/display/status" 2>/dev/null)
if echo "$TV_STATUS" | grep -q "BOT_DISPLAY_MODE"; then
  ok "TV /display/status reachable: $TV_STATUS"
else
  err "TV /display/status not reachable — is the TV app in kiosk mode with microserver up?"
fi
PIXEL_PING=$(curl -s "http://localhost:18440/api/status" 2>/dev/null || echo "")
[ -n "$PIXEL_PING" ] && ok "Pixel microserver reachable" || err "Pixel microserver not reachable"

# ---- 8. Guided manual test --------------------------------------------------
cat <<GUIDE

$(echo -e "\033[1;33m")============================================================
 MANUAL TEST — the automatable part is done; playback needs eyes
============================================================$(echo -e "\033[0m")

Roles, install, networking and endpoint reachability are verified above.
The two remaining things need the UI and a real video, so do them by hand:

 1. PAIRING (records _displayClientIp on the sender)
    On the Pixel, run the /share handshake pointed at the TV. Because of the
    NAT bridge, the TV is reachable from the Pixel at:  127.0.0.1:28441
    (not its 10.0.2.x). If the share UI takes a host/IP, use that.

 2. PLAY ON DISPLAY
    Swipe to the Streaming page on the Pixel.
    • If you built with --garage: the ENT rows are already there, and the
      3rd row ('Garage Movie — Play') is in the completed/Play state with no
      real download needed. Its button reads 'Play on display' once paired.
    • Prod build: you need a real ent.movies/ent.tv_shows item at 'completed'
      first (re-run with --garage for the fast path).
    Tap 'Play on display'. Watch:
      • Pixel: should end on green "Playing on display" (real, status-checked)
      • TV logcat:  adb -s $TV logcat | grep DisplayKiosk
        expect: "launched player for http://...:8440/api/v1/torrents/.../download"

 LIVE STATE (now backed by real kiosk stage, not hardcoded):
    watch -n1 'curl -s http://localhost:18441/api/v1/display/status'

 TEARDOWN:
    adb -s $PIXEL forward --remove-all; adb -s $TV forward --remove-all
    adb kill-server   # stops emulators' adb link (emulators keep running)

GUIDE
