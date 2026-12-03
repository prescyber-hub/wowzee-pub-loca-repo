#!/usr/bin/env bash
# Seed libtorrent_flutter Android .so prebuilts from a prior green APK release.
#
# Bootstrap: first CI run often has *no* APK releases yet. Hard-failing here
# prevents the first APK from ever existing. Default is soft-exit (warn + 0).
# Set STRICT_LIBTORRENT_SEED=1 to fail the job when seed is impossible.
set -euo pipefail

STRICT="${STRICT_LIBTORRENT_SEED:-0}"

soft_exit() {
  echo "WARNING: $*"
  if [ "$STRICT" = "1" ]; then
    echo "STRICT_LIBTORRENT_SEED=1 -> failing"
    exit 1
  fi
  echo "Continuing without seeded prebuilts (bootstrap / non-fatal)."
  exit 0
}

VER=$(grep -E 'libtorrent_flutter:' pubspec.yaml | head -1 | sed -E 's/.*\^?([0-9]+\.[0-9]+\.[0-9]+).*/\1/' || true)
if [ -z "${VER}" ]; then
  soft_exit "could not parse libtorrent_flutter version from pubspec.yaml"
fi
echo "libtorrent_flutter version → ${VER}"

PKG=$(find "${HOME}/.pub-cache" -type d -path "*libtorrent_flutter-${VER}" 2>/dev/null | head -1 || true)
if [ -z "${PKG}" ]; then
  echo "Package dir not found after pub get; searched:"
  find "${HOME}/.pub-cache" -type d -name 'libtorrent_flutter-*' 2>/dev/null | head -20 || true
  soft_exit "libtorrent_flutter-${VER} not in pub-cache"
fi
echo "Package: ${PKG}"

if [ -f "${PKG}/prebuilt/android/arm64-v8a/liblibtorrent_flutter.so" ]; then
  echo "prebuilts already present"
  ls -la "${PKG}/prebuilt/android"/*/liblibtorrent_flutter.so 2>/dev/null || true
  exit 0
fi

REPO="${GITHUB_REPOSITORY:-}"
if [ -z "${REPO}" ]; then
  soft_exit "GITHUB_REPOSITORY not set"
fi

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
if [ -z "${TOKEN}" ]; then
  soft_exit "GH_TOKEN / GITHUB_TOKEN required to download release APK"
fi

API="https://api.github.com/repos/${REPO}/releases?per_page=15"
echo "Listing releases: ${API}"

HTTP_BODY=$(mktemp)
HTTP_CODE=$(curl -sS -o "${HTTP_BODY}" -w "%{http_code}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  "${API}" || echo "000")

if [ "${HTTP_CODE}" != "200" ]; then
  echo "GitHub releases API HTTP ${HTTP_CODE}"
  head -c 800 "${HTTP_BODY}" || true
  echo
  soft_exit "cannot list releases for ${REPO} (HTTP ${HTTP_CODE})"
fi

set +e
ASSET_URL=$(python3 - "${HTTP_BODY}" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as f:
    releases = json.load(f)
if not isinstance(releases, list):
    print("unexpected JSON type: " + type(releases).__name__, file=sys.stderr)
    sys.exit(2)
for r in releases:
    for a in r.get("assets") or []:
        n = a.get("name") or ""
        if n.endswith(".apk") and "x86_64" not in n and "x64" not in n.lower():
            print(a["url"])
            sys.exit(0)
sys.exit(1)
PY
)
PY_RC=$?
set -e

if [ "$PY_RC" -ne 0 ] || [ -z "${ASSET_URL:-}" ]; then
  echo "No matching .apk asset in the last 15 releases for ${REPO}."
  python3 - "${HTTP_BODY}" <<'PY' || true
import json, sys
with open(sys.argv[1]) as f:
    releases = json.load(f)
if not isinstance(releases, list):
    print("  (not a list)")
    sys.exit(0)
if not releases:
    print("  (no releases published yet — first-build bootstrap)")
for r in releases[:10]:
    assets = [a.get("name") for a in (r.get("assets") or [])]
    print("  %s: %s" % (r.get("tag_name"), assets))
PY
  soft_exit "no prior APK to seed from"
fi

echo "Downloading APK asset: ${ASSET_URL}"
if ! curl -fsSL \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/octet-stream" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  "${ASSET_URL}" -o /tmp/seed.apk; then
  soft_exit "failed to download APK asset"
fi
ls -lh /tmp/seed.apk

rm -rf /tmp/seed-apk
mkdir -p /tmp/seed-apk
if ! unzip -o /tmp/seed.apk "lib/*/liblibtorrent_flutter.so" -d /tmp/seed-apk; then
  soft_exit "APK has no lib/*/liblibtorrent_flutter.so"
fi

SEED_COUNT=0
for abi in arm64-v8a armeabi-v7a x86_64; do
  SRC="/tmp/seed-apk/lib/${abi}/liblibtorrent_flutter.so"
  DEST="${PKG}/prebuilt/android/${abi}"
  mkdir -p "${DEST}"
  if [ -f "${SRC}" ]; then
    cp -f "${SRC}" "${DEST}/liblibtorrent_flutter.so"
    echo "seeded ${DEST}/liblibtorrent_flutter.so ($(stat -c%s "${DEST}/liblibtorrent_flutter.so") bytes)"
    SEED_COUNT=$((SEED_COUNT + 1))
  else
    echo "WARN: missing ${SRC} in APK"
  fi
done

if [ "${SEED_COUNT}" -eq 0 ]; then
  soft_exit "no ABI prebuilts extracted from APK"
fi

ls -laR "${PKG}/prebuilt/android" | head -40
echo "OK libtorrent prebuilts seeded (${SEED_COUNT} ABIs)"
