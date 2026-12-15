#!/usr/bin/env bash
# Create a stable upload keystore for release APKs / Play App Signing.
# Run once from the loca_v6 repo root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/android/upload-keystore.jks"
PROPS="$ROOT/android/key.properties"

if [[ -f "$OUT" ]]; then
  echo "Already exists: $OUT"
  echo "Refusing to overwrite. Delete it only if you intentionally rotate keys."
  exit 1
fi

echo "Creating upload keystore at $OUT"
keytool -genkey -v \
  -keystore "$OUT" \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias loca_upload \
  -storepass "${STORE_PASSWORD:-loca_upload_change_me}" \
  -keypass "${KEY_PASSWORD:-loca_upload_change_me}" \
  -dname "CN=Loca Upload, OU=Mobile, O=Wowzee, L=Nairobi, C=KE"

cat > "$PROPS" <<EOF
storePassword=${STORE_PASSWORD:-loca_upload_change_me}
keyPassword=${KEY_PASSWORD:-loca_upload_change_me}
keyAlias=loca_upload
storeFile=upload-keystore.jks
EOF

echo ""
echo "Wrote $PROPS"
echo "Add android/key.properties and android/*.jks to .gitignore if missing."
echo "Build: flutter build apk --release"
echo "Or AAB for Play: flutter build appbundle --release"
