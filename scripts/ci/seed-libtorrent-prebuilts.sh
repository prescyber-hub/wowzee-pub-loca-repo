#!/usr/bin/env bash
# Seed libtorrent_flutter Android .so prebuilts from the latest green
# universal APK release on this repo (upstream GitHub release zips 404).
set -euo pipefail

VER=$(grep -E 'libtorrent_flutter:' pubspec.yaml | head -1 | sed -E 's/.*\^?([0-9]+\.[0-9]+\.[0-9]+).*/\1/')
echo "libtorrent_flutter version → ${VER}"

PKG=$(find "${HOME}/.pub-cache" -type d -path "*libtorrent_flutter-${VER}" 2>/dev/null | head -1 || true)
if [ -z "${PKG}" ]; then
  echo "Package dir not found after pub get"
  find "${HOME}/.pub-cache" -type d -name 'libtorrent_flutter-*' 2>/dev/null | head -20 || true
  exit 1
fi
echo "Package: ${PKG}"

if [ -f "${PKG}/prebuilt/android/arm64-v8a/liblibtorrent_flutter.so" ]; then
  echo "prebuilts already present"
  ls -la "${PKG}/prebuilt/android"/*/liblibtorrent_flutter.so
  exit 0
fi

REPO="${GITHUB_REPOSITORY:-prescyber-hub/wowzee-pub-loca-repo}"
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
if [ -z "${TOKEN}" ]; then
  echo "GH_TOKEN / GITHUB_TOKEN required to download release APK"
  exit 1
fi

API="https://api.github.com/repos/${REPO}/releases?per_page=15"
echo "Listing releases: ${API}"
ASSET_URL=$(curl -fsSL \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  "${API}" | python3 -c '
import sys, json
releases = json.load(sys.stdin)
for r in releases:
    for a in r.get("assets") or []:
        n = a.get("name") or ""
        if n.endswith(".apk") and "x86_64" not in n and "x64" not in n.lower():
            print(a["url"])
            raise SystemExit(0)
raise SystemExit(1)
')

echo "Downloading APK asset: ${ASSET_URL}"
curl -fsSL \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/octet-stream" \
  "${ASSET_URL}" -o /tmp/seed.apk
ls -lh /tmp/seed.apk

rm -rf /tmp/seed-apk
mkdir -p /tmp/seed-apk
unzip -o /tmp/seed.apk "lib/*/liblibtorrent_flutter.so" -d /tmp/seed-apk

for abi in arm64-v8a armeabi-v7a x86_64; do
  SRC="/tmp/seed-apk/lib/${abi}/liblibtorrent_flutter.so"
  DEST="${PKG}/prebuilt/android/${abi}"
  mkdir -p "${DEST}"
  if [ -f "${SRC}" ]; then
    cp -f "${SRC}" "${DEST}/liblibtorrent_flutter.so"
    echo "seeded ${DEST}/liblibtorrent_flutter.so ($(stat -c%s "${DEST}/liblibtorrent_flutter.so") bytes)"
  else
    echo "WARN: missing ${SRC} in APK"
  fi
done

ls -laR "${PKG}/prebuilt/android" | head -40
