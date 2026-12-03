#!/bin/bash

# Exit script if a command fails
set -e

echo "🔍 Locating Android SDK command-line tools..."

# Auto-detect SDK location: check common install paths before giving up.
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
    echo "❌ Error: Android SDK not found in any standard location."
    echo "   Checked:"
    echo "     - $HOME/Android/Sdk"
    echo "     - $HOME/android-dev/android-sdk"
    echo "     - /usr/local/lib/android-sdk"
    echo "     - /opt/android-sdk"
    echo ""
    echo "👉 If you installed Android Studio, open it once and let the Setup Wizard"
    echo "   install the SDK (Tools → SDK Manager → SDK Tools → 'Android SDK Command-line Tools')."
    echo "   Then re-run this script."
    exit 1
fi

export ANDROID_HOME
# Use newest cmdline-tools if available
if [ -d "$ANDROID_HOME/cmdline-tools/latest-2/bin" ]; then
  export CMDLINE_TOOLS="$ANDROID_HOME/cmdline-tools/latest-2/bin"
else
  export CMDLINE_TOOLS="$ANDROID_HOME/cmdline-tools/latest/bin"
fi
export EMULATOR_DIR="$ANDROID_HOME/emulator"

echo "✅ Found Android SDK at: $ANDROID_HOME"

# Ensure tools are present before execution
if [ ! -d "$CMDLINE_TOOLS" ] || [ ! -d "$ANDROID_HOME/platform-tools" ]; then
    echo "❌ Error: Android Command-line tools or Platform-tools missing from $ANDROID_HOME"
    echo "👉 Open Android Studio → Tools → SDK Manager → SDK Tools"
    echo "   and install 'Android SDK Command-line Tools (latest)'."
    exit 1
fi

# Define desired system image targets
PIXEL_IMAGE="system-images;android-29;google_apis;x86_64"
TV_IMAGE="system-images;android-36;android-tv;x86_64"

# Define Target Virtual Device Names
PIXEL_AVD_NAME="Pixel_API_29_2019"
TV_AVD_NAME="Android_TV_API_36_x86_64"

# Add tools temporarily to the executable path
PATH="$CMDLINE_TOOLS:$EMULATOR_DIR:$PATH"

# If emulator is missing, try to install it automatically.
if [ ! -d "$EMULATOR_DIR" ]; then
    echo "⚠️  Emulator not found at $EMULATOR_DIR"
    echo "📥 Attempting to install Android Emulator via sdkmanager..."
    if yes | sdkmanager --install "emulator" >/dev/null 2>&1; then
        echo "✅ Emulator installed successfully."
    else
        echo "❌ Failed to install emulator via sdkmanager."
        echo "👉 Open Android Studio → Tools → SDK Manager → SDK Tools"
        echo "   and install 'Android Emulator' manually, then re-run this script."
        exit 1
    fi
fi

# Function to safely download and build an AVD if missing
provision_avd() {
    local avd_name=$1
    local sys_image=$2
    local device_profile=$3
    local tag=$4

    echo "--------------------------------------------------"
    echo "Checking configuration status for: $avd_name"
    
    # Check if the named virtual device is already locally built
    if emulator -list-avds | grep -q "^${avd_name}$"; then
        echo "✅ AVD '$avd_name' is already configured and ready to test."
    else
        echo "⚠️  '$avd_name' not found. Starting download and configuration pipeline..."
        
        # 1. Update/Download system images through sdkmanager
        echo "📥 Fetching system image package: $sys_image..."
        yes | sdkmanager --install "$sys_image"

        # 2. Build template configuration file via avdmanager
        echo "⚙️ Creating virtual device configuration..."
        if [ -n "$device_profile" ]; then
            # Build with explicit hardware identity bindings (e.g. standard pixel profile)
            echo "no" | avdmanager create avd -n "$avd_name" -k "$sys_image" -d "$device_profile" --tag "$tag" --force
        else
            # Build generic or TV layout templates 
            echo "no" | avdmanager create avd -n "$avd_name" -k "$sys_image" --tag "$tag" --force
        fi
        echo "🎉 Successfully provisioned '$avd_name'!"
    fi
}

# 1. Setup the Mobile Phone environment (Pixel profile hardware mapping)
provision_avd "$PIXEL_AVD_NAME" "$PIXEL_IMAGE" "pixel" "google_apis"

# 2. Setup the Android TV environment (1080p TV profile)
provision_avd "$TV_AVD_NAME" "$TV_IMAGE" "39" "android-tv"

echo "=================================================="
echo "🚀 All target testing platforms are configured!"
echo "=================================================="
echo "You can launch your emulators via terminal using:"
echo "👉 emulator -avd $PIXEL_AVD_NAME"
echo "👉 emulator -avd $TV_AVD_NAME"
echo "=================================================="
