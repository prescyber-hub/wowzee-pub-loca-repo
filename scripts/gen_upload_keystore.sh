#!/usr/bin/env bash
# Generate stable upload keystore + android/key.properties for release / CI.
# Run from loca_v6 repo root:
#   bash scripts/gen_upload_keystore.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ ! -d "$ROOT/android" ]; then
  echo "Run from loca_v6 root (directory android/ required). Current ROOT=$ROOT"
  exit 1
fi

AND="$ROOT/android"
OUT_JKS="$AND/upload-keystore.jks"
OUT_PROPS="$AND/key.properties"
ALIAS="${KEY_ALIAS:-loca_upload}"
STORE_PASS="${STORE_PASSWORD:-}"
KEY_PASS="${KEY_PASSWORD:-}"

if [ -f "$OUT_JKS" ]; then
  echo "Refusing to overwrite existing $OUT_JKS"
  exit 1
fi

if [ -z "$STORE_PASS" ]; then
  STORE_PASS=$(openssl rand -base64 24 | tr -d '/+=' | head -c 24)
fi
if [ -z "$KEY_PASS" ]; then
  KEY_PASS="$STORE_PASS"
fi

echo "Creating $OUT_JKS (alias=$ALIAS)"
keytool -genkeypair -v \
  -keystore "$OUT_JKS" \
  -storetype JKS \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias "$ALIAS" \
  -storepass "$STORE_PASS" \
  -keypass "$KEY_PASS" \
  -dname "CN=Loca Upload, OU=Mobile, O=Wowzee, L=Nairobi, C=KE"

umask 077
cat > "$OUT_PROPS" <<EOF
storePassword=${STORE_PASS}
keyPassword=${KEY_PASS}
keyAlias=${ALIAS}
storeFile=upload-keystore.jks
EOF
chmod 600 "$OUT_PROPS" "$OUT_JKS"

echo ""
echo "Wrote $OUT_JKS and $OUT_PROPS"
echo ""
echo "GitHub Actions secrets:"
echo "  ANDROID_KEYSTORE_B64=\$(base64 -w0 android/upload-keystore.jks)"
echo "  ANDROID_KEYSTORE_PASSWORD=(storePassword in key.properties)"
echo "  ANDROID_KEY_PASSWORD=(keyPassword in key.properties)"
echo "  ANDROID_KEY_ALIAS=${ALIAS}"
echo ""
echo "Do NOT commit upload-keystore.jks or key.properties."
