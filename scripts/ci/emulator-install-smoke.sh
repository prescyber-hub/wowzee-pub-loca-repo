#!/usr/bin/env bash
# Installs the CI APK on a clean emulator and reports the installer's exact
# result. Used by the install-smoke job in flutter-apk-build.yml.
set -uo pipefail

APK="$(find "${1:-apk}" -name '*.apk' | head -1)"
if [ -z "$APK" ]; then
  echo "::error title=No APK::nothing to install under ${1:-apk}"
  exit 1
fi
echo "Installing $APK ($(stat -c%s "$APK") bytes)"
adb wait-for-device

out="$(adb install -r "$APK" 2>&1)"
echo "$out"
if echo "$out" | grep -q '^Success'; then
  adb shell dumpsys package com.example.loca_v6 | grep -E 'versionCode|targetSdk|primaryCpuAbi' | head -4
  echo "✅ installs cleanly on Android 14 (x86_64)"
  exit 0
fi

code="$(echo "$out" | grep -oE 'INSTALL_[A-Z_]+' | head -1)"
reason="$(echo "$out" | grep -E 'Failure' | tail -1)"
echo "::error title=APK does not install (${code:-unknown})::${reason:-$out}"
echo "--- PackageManager log ---"
adb logcat -d | grep -iE 'PackageManager|PackageInstaller|installd|NativeLibraryHelper' | tail -80
exit 1
