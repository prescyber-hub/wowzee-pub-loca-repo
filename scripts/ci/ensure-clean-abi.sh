#!/usr/bin/env bash
set -euo pipefail

GRADLE_FILE="android/app/build.gradle.kts"

if [[ ! -f "$GRADLE_FILE" ]]; then
  echo "❌ $GRADLE_FILE not found (are you running from the repo root?)"
  exit 1
fi

echo "→ Checking $GRADLE_FILE for unsupported x86 abiFilters…"

# Detect any occurrence of x86 inside abiFilters
if grep -qE 'abiFilters.*(x86|"x86")' "$GRADLE_FILE"; then
  echo "⚠️  Found abiFilters that include x86 – removing it"
  echo "   (Flutter has no release engine for 32-bit x86)"

  # 1. Delete the entire line that only contains the bad abiFilters statement
  sed -i \
    -e '/abiFilters\s*\+?=\s*listOf("x86")/d' \
    -e '/abiFilters\s*\+?=\s*listOf(\s*"x86"\s*)/d' \
    -e '/abiFilters\s*=\s*listOf("x86")/d' \
    "$GRADLE_FILE"

  # 2. Also strip "x86" if it appears inside a larger listOf(...)
  sed -i \
    -e 's/,\s*"x86"//g' \
    -e 's/"x86",\s*//g' \
    -e 's/listOf(\s*"x86"\s*)/listOf()/g' \
    "$GRADLE_FILE"

  # 3. Ensure the protective comment exists near the ndk block
  if ! grep -q 'Flutter does not ship a release engine for 32-bit x86' "$GRADLE_FILE"; then
    # Insert the comment right after the opening ndk { line
    sed -i '/ndk\s*{/a\            // Flutter does not ship a release engine for 32-bit x86 – do not add "x86" here' \
      "$GRADLE_FILE" || true
  fi

  echo "✅ abiFilters cleaned"
  echo "---- resulting diff ----"
  git diff -- "$GRADLE_FILE" || true
else
  echo "✅ No unsupported x86 abiFilters found – nothing to change"
fi
