#!/bin/bash
set -e

echo "🔍 Locating Android SDK..."

ANDROID_HOME=""
for candidate in \
  "$HOME/Android/Sdk" \
  "$HOME/android-dev/android-sdk" \
  "/usr/local/lib/android-sdk" \
  "/opt/android-sdk"
do
  if [ -d "$candidate/cmdline-tools/latest/bin" ] && [ -d "$candidate/platform-tools" ]; then
    ANDROID_HOME="$candidate"
    break
  fi
done

if [ -z "$ANDROID_HOME" ]; then
    echo "❌ Android SDK not found."
    exit 1
fi

export ANDROID_HOME
# Use newest cmdline-tools if available
if [ -d "$ANDROID_HOME/cmdline-tools/latest-2/bin" ]; then
  export CMDLINE_TOOLS="$ANDROID_HOME/cmdline-tools/latest-2/bin"
else
  export CMDLINE_TOOLS="$ANDROID_HOME/cmdline-tools/latest/bin"
fi
export PATH="$CMDLINE_TOOLS:$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$PATH"

PIXEL_AVD="Pixel_API_29_2019"
TV_AVD="Android_TV_API_36_x86_64"

# Check if already running
already_running() {
  adb devices 2>/dev/null | grep -q "emulator"
}

if already_running; then
  echo "✅ Emulator already running:"
  adb devices
  exit 0
fi

echo "🚀 Starting emulators..."

# Start Pixel (smartphone)
nohup emulator -avd "$PIXEL_AVD" -no-snapshot -netdelay none -netspeed full -no-metrics -accel on -gpu swiftshader_indirect > /tmp/emulator_pixel.log 2>&1 &
PIXEL_PID=$!

# Start TV
nohup emulator -avd "$TV_AVD" -no-snapshot -netdelay none -netspeed full -no-metrics -accel on -gpu swiftshader_indirect > /tmp/emulator_tv.log 2>&1 &
TV_PID=$!

echo "📱 Pixel PID: $PIXEL_PID"
echo "📺 TV PID: $TV_PID"
echo "⏳ Waiting for boot (this takes ~60-90s)..."

# Wait for devices
adb wait-for-device

# Poll until both are online
PIXEL_READY=0
TV_READY=0
for i in $(seq 1 90); do
  DEVICES=$(adb devices 2>/dev/null | grep -v "List" | grep "emulator" | awk '{print $1}')
  for dev in $DEVICES; do
    STATE=$(adb -s "$dev" get-state 2>/dev/null || echo "unknown")
    if [ "$STATE" = "device" ]; then
      NAME=$(adb -s "$dev" shell getprop ro.product.model 2>/dev/null | tr -d '\r')
      echo "✅ $dev ($NAME) is online"
      if [[ "$NAME" == *"Pixel"* ]] || [[ "$dev" == *"5554"* ]] || [[ "$dev" == *"5556"* ]]; then
        PIXEL_READY=1
      fi
      if [[ "$NAME" == *"TV"* ]] || [[ "$NAME" == *"Android TV"* ]]; then
        TV_READY=1
      fi
    fi
  done
  if [ $PIXEL_READY -eq 1 ] && [ $TV_READY -eq 1 ]; then
    break
  fi
  sleep 2
done

echo ""
echo "=================================================="
echo "📱 Emulator Status:"
adb devices | grep -v "List"
echo ""
echo "📋 Tips:"
echo "  • To stop all: adb kill-server"
echo "  • Logs: tail -f /tmp/emulator_pixel.log /tmp/emulator_tv.log"
echo "=================================================="

