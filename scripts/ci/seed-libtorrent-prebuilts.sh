#!/usr/bin/env bash
# Seed libtorrent_flutter Android .so prebuilts.
#
# pub.dev does not ship the .so files. Upstream GitHub release zips for
# ayman708-UX/libtorrent_flutter currently 404, so Gradle falls through to a
# from-source CMake build that fails on CI (~6+ minutes wasted).
#
# Order:
#   1) already present under pub-cache prebuilt/
#   2) LIBTORRENT_SEED_APK_URL (direct URL to a known-good universal APK)
#   3) latest .apk asset on this repo's GitHub Releases
#   4) soft/hard exit depending on STRICT_LIBTORRENT_SEED
set -euo pipefail

STRICT="${STRICT_LIBTORRENT_SEED:-0}"

soft_or_die() {
  echo "WARNING: $*"
  if [ "$STRICT" = "1" ]; then
    echo "STRICT_LIBTORRENT_SEED=1 -> failing (no prebuilts; source build will fail)"
    exit 1
  fi
  echo "Continuing without prebuilts. assembleRelease will likely fail at CMake."
  echo "Fix: set secret LIBTORRENT_SEED_APK_URL to a prior green universal APK URL,"
  echo "  or publish a Release on this repo with an .apk asset, then re-run."
  exit 0
}

VER=$(grep -E 'libtorrent_flutter:' pubspec.yaml | head -1 | sed -E 's/.*\^?([0-9]+\.[0-9]+\.[0-9]+).*/\1/' || true)
if [ -z "${VER}" ]; then
  soft_or_die "could not parse libtorrent_flutter version from pubspec.yaml"
fi
echo "libtorrent_flutter version → ${VER}"

PKG=$(find "${HOME}/.pub-cache" -type d -path "*libtorrent_flutter-${VER}" 2>/dev/null | head -1 || true)
if [ -z "${PKG}" ]; then
  find "${HOME}/.pub-cache" -type d -name 'libtorrent_flutter-*' 2>/dev/null | head -20 || true
  soft_or_die "libtorrent_flutter-${VER} not in pub-cache (run flutter pub get first)"
fi
echo "Package: ${PKG}"

has_prebuilts() {
  [ -f "${PKG}/prebuilt/android/arm64-v8a/liblibtorrent_flutter.so" ]
}

if has_prebuilts; then
  echo "prebuilts already present"
  ls -la "${PKG}/prebuilt/android"/*/liblibtorrent_flutter.so 2>/dev/null || true
  exit 0
fi

seed_from_apk() {
  local apk="$1"
  echo "Seeding from APK: $apk ($(wc -c < "$apk") bytes)"
  rm -rf /tmp/seed-apk
  mkdir -p /tmp/seed-apk
  if ! unzip -o "$apk" "lib/*/liblibtorrent_flutter.so" -d /tmp/seed-apk; then
    echo "APK has no lib/*/liblibtorrent_flutter.so"
    return 1
  fi
  local n=0
  for abi in arm64-v8a armeabi-v7a x86_64; do
    local SRC="/tmp/seed-apk/lib/${abi}/liblibtorrent_flutter.so"
    local DEST="${PKG}/prebuilt/android/${abi}"
    mkdir -p "${DEST}"
    if [ -f "${SRC}" ]; then
      cp -f "${SRC}" "${DEST}/liblibtorrent_flutter.so"
      echo "seeded ${DEST}/liblibtorrent_flutter.so ($(stat -c%s "${DEST}/liblibtorrent_flutter.so") bytes)"
      n=$((n + 1))
    fi
  done
  [ "$n" -gt 0 ]
}

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"

# --- 2) explicit APK URL (best for new repos with no Releases yet) ---
if [ -n "${LIBTORRENT_SEED_APK_URL:-}" ]; then
  echo "LIBTORRENT_SEED_APK_URL is set — downloading..."
  if curl -fsSL \
      ${TOKEN:+-H "Authorization: Bearer ${TOKEN}"} \
      -H "Accept: application/octet-stream" \
      "${LIBTORRENT_SEED_APK_URL}" -o /tmp/seed.apk; then
    if seed_from_apk /tmp/seed.apk && has_prebuilts; then
      echo "OK seeded from LIBTORRENT_SEED_APK_URL"
      exit 0
    fi
  else
    echo "download from LIBTORRENT_SEED_APK_URL failed"
  fi
fi

# --- 3) this repo's GitHub Releases ---
REPO="${GITHUB_REPOSITORY:-}"
if [ -n "${REPO}" ] && [ -n "${TOKEN}" ]; then
  API="https://api.github.com/repos/${REPO}/releases?per_page=15"
  echo "Listing releases: ${API}"
  HTTP_BODY=$(mktemp)
  HTTP_CODE=$(curl -sS -o "${HTTP_BODY}" -w "%{http_code}" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "${API}" || echo "000")
  if [ "${HTTP_CODE}" = "200" ]; then
    ASSET_URL=$(python3 - "${HTTP_BODY}" <<'PY' || true
import json, sys
with open(sys.argv[1]) as f:
    releases = json.load(f)
if not isinstance(releases, list):
    sys.exit(1)
for r in releases:
    for a in r.get("assets") or []:
        n = a.get("name") or ""
        if n.endswith(".apk") and "x86_64" not in n and "x64" not in n.lower():
            print(a["url"])
            sys.exit(0)
sys.exit(1)
PY
)
    if [ -n "${ASSET_URL:-}" ]; then
      echo "Downloading release APK asset..."
      if curl -fsSL \
          -H "Authorization: Bearer ${TOKEN}" \
          -H "Accept: application/octet-stream" \
          -H "X-GitHub-Api-Version: 2022-11-28" \
          "${ASSET_URL}" -o /tmp/seed.apk \
        && seed_from_apk /tmp/seed.apk && has_prebuilts; then
        echo "OK seeded from repo release APK"
        exit 0
      fi
    else
      echo "No matching .apk on last 15 releases for ${REPO}"
    fi
  else
    echo "Releases API HTTP ${HTTP_CODE}"
    head -c 400 "${HTTP_BODY}" || true
    echo
  fi
fi

# --- 4) optional upstream plugin release zips (often 404) ---
for abi in arm64-v8a armeabi-v7a x86_64; do
  ZIP_URL="https://github.com/ayman708-UX/libtorrent_flutter/releases/download/v${VER}/android-native-lib-${abi}.zip"
  DEST="${PKG}/prebuilt/android/${abi}"
  mkdir -p "${DEST}"
  if curl -fsSL -L --max-time 60 "${ZIP_URL}" -o "/tmp/lt-${abi}.zip"; then
    unzip -o "/tmp/lt-${abi}.zip" -d "${DEST}" || true
    # zip may contain the .so at root or nested
    find "${DEST}" -name 'liblibtorrent_flutter.so' -exec cp -f {} "${DEST}/liblibtorrent_flutter.so" \;
  fi
done
if has_prebuilts; then
  echo "OK seeded from upstream plugin release zips"
  exit 0
fi

soft_or_die "no libtorrent Android prebuilts available"
