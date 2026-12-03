#!/bin/bash

# Exit immediately if any command fails
set -e

echo "🚀 Starting Ubuntu Flutter and Android AVD environment setup..."

# 1. Update system and install required system dependencies
echo "📦 Installing Ubuntu system dependencies..."
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl git unzip xz-utils zip libglu1-mesa clang cmake ninja-build pkg-config libgtk-3-dev libstdc++-12-dev

# 2. Install Flutter via Snap
echo "💙 Installing Flutter SDK..."
sudo snap install flutter --classic
flutter sdk-path

# 3. Install Android Studio via Snap
echo "🤖 Installing Android Studio..."
sudo snap install android-studio --classic

# 4. Enable KVM virtualization for acceleration
echo "⚙️ Configuring hardware acceleration for Android Emulators (AVD)..."
sudo adduser $USER kvm

# 5. Provide instructions for human-interactive steps
echo "===================================================="
echo "🎉 Script automated steps completed successfully!"
echo "===================================================="
echo "⚠️  ACTION REQUIRED: Please perform these final steps manually:"
echo ""
echo " 1. Open Android Studio from your apps menu to complete the Setup Wizard."
echo " 2. Inside Android Studio, go to: Tools -> SDK Manager -> SDK Tools."
echo "    👉 Check 'Android SDK Command-line Tools (latest)' and click Apply."
echo " 3. Once installed, run this command in your terminal to accept licenses:"
echo "    👉 flutter doctor --android-licenses"
echo " 4. Open the Device Manager in Android Studio to create and launch your AVD."
echo " 5. Log out and log back into Ubuntu to apply the KVM group permissions."
echo "===================================================="

# Prompt to create a test project immediately
read -p "Would you like to create a new Flutter test project right now? (y/n): " choice
if [[ "$choice" =~ ^[Yy]$ ]]; then
    cd ~
    flutter create my_first_flutter_app
    echo "✅ Project created at ~/my_first_flutter_app"
    echo "👉 Run 'cd ~/my_first_flutter_app && flutter run' after launching your AVD."
fi
