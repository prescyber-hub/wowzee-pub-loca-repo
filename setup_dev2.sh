#!/bin/bash
#
# ==============================================================
# Complete Android + Flutter + NDK Development Environment Setup
# ==============================================================
# Fixed & Improved for Ubuntu (especially Flutter installation)
# ==============================================================

set -euo pipefail

# Re-exec with bash if needed
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

# ====================== CONFIGURATION ======================
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_ROOT="${INSTALL_ROOT:-$HOME/android-dev}"

ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$INSTALL_ROOT/android-sdk}"
FLUTTER_ROOT="${FLUTTER_ROOT:-$INSTALL_ROOT/flutter}"
FLUTTER_CHANNEL="${FLUTTER_CHANNEL:-stable}"

JAVA_VERSION="${JAVA_VERSION:-17}"
SDK_BUILD_TOOLS="${SDK_BUILD_TOOLS:-35.0.0}"
SDK_PLATFORMS="${SDK_PLATFORMS:-android-35}"
SDK_NDK_VERSION="${SDK_NDK_VERSION:-27.0.12077973}"
SDK_CMAKE_VERSION="${SDK_CMAKE_VERSION:-3.22.1}"

LOG_DIR="${LOG_DIR:-/tmp/loca_setup_logs}"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/setup_$(date +%Y%m%d_%H%M%S).log"

exec > >(tee -ai "$LOG_FILE") 2>&1

# ====================== COLORS & HELPERS ======================
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

log_info()  { echo -e "${BLUE}[$(date '+%H:%M:%S') INFO]${NC}   $*"; }
log_ok()    { echo -e "${GREEN}[$(date '+%H:%M:%S') OK]${NC}     $*"; }
log_warn()  { echo -e "${YELLOW}[$(date '+%H:%M:%S') WARN]${NC}  $*"; }
log_err()   { echo -e "${RED}[$(date '+%H:%M:%S') ERROR]${NC}  $*"; }
log_step()  { echo -e "${MAGENTA}${BOLD}[$(date '+%H:%M:%S') STEP]${NC}   $*"; }

# ====================== MAIN FUNCTIONS ======================

pre_flight() {
    log_step "Pre-flight checks"
    if [ "$(id -u)" -eq 0 ]; then
        log_err "Do not run as root!"
        exit 1
    fi
    log_ok "Pre-flight passed"
}

install_system_packages() {
    log_step "Installing system dependencies"
    sudo apt-get update -qq
    sudo apt-get install -y curl wget git unzip xz-utils clang cmake ninja-build \
        pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev libsecret-1-dev \
        libglu1-mesa-dev libgtk-3-dev libavformat-dev libavcodec-dev \
        libswresample-dev libavutil-dev
    log_ok "System packages installed"
}

install_java() {
    log_step "Installing OpenJDK $JAVA_VERSION"
    sudo apt-get install -y openjdk-${JAVA_VERSION}-jdk
    java -version
    log_ok "Java installed"
}

install_android_sdk() {
    log_step "Installing Android SDK"
    mkdir -p "$ANDROID_SDK_ROOT/cmdline-tools"

    if [ ! -f "$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager" ]; then
        log_info "Downloading command-line tools..."
        wget -q --show-progress https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip -O /tmp/cmdline.zip
        unzip -q /tmp/cmdline.zip -d /tmp
        mv /tmp/cmdline-tools "$ANDROID_SDK_ROOT/cmdline-tools/latest"
        rm -f /tmp/cmdline.zip
    fi

    export ANDROID_SDK_ROOT
    SDKMANAGER="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager"

    yes | "$SDKMANAGER" --licenses >/dev/null 2>&1 || true

    for pkg in "platform-tools" "build-tools;${SDK_BUILD_TOOLS}" "platforms;${SDK_PLATFORMS}" \
               "ndk;${SDK_NDK_VERSION}" "cmake;${SDK_CMAKE_VERSION}"; do
        log_info "Installing $pkg ..."
        "$SDKMANAGER" --install "$pkg" --sdk_root="$ANDROID_SDK_ROOT" | tail -10
    done
    log_ok "Android SDK ready"
}

install_flutter() {
    log_step "Installing Flutter SDK ($FLUTTER_CHANNEL)"

    if [ -d "$FLUTTER_ROOT" ] && [ ! -d "$FLUTTER_ROOT/.git" ]; then
        log_warn "Removing incomplete Flutter directory..."
        rm -rf "$FLUTTER_ROOT"
    fi

    if [ ! -d "$FLUTTER_ROOT" ]; then
        log_info "Downloading official Flutter tarball..."
        mkdir -p "$INSTALL_ROOT"

        # Use latest stable (you can update this URL when a new version releases)
        FLUTTER_TARBALL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.41.9-stable.tar.xz"

        wget -q --show-progress "$FLUTTER_TARBALL" -O /tmp/flutter.tar.xz
        tar -xf /tmp/flutter.tar.xz -C "$INSTALL_ROOT"
        rm -f /tmp/flutter.tar.xz
        log_ok "Flutter extracted successfully"
    else
        log_ok "Flutter already present"
        # Try to update only if it's a git repo
        if [ -d "$FLUTTER_ROOT/.git" ]; then
            (cd "$FLUTTER_ROOT" && git pull --ff-only 2>/dev/null || true)
        fi
    fi

    # Precache - Fixed: removed invalid --no-analytics flag
    log_info "Running flutter precache (this can take 5-15 minutes)..."
    "$FLUTTER_ROOT/bin/flutter" precache --universal

    log_ok "Flutter version: $("$FLUTTER_ROOT/bin/flutter" --version | head -n 1)"
}

setup_environment() {
    log_step "Setting up environment variables"

    local env_file="$HOME/.loca_dev_env"
    cat > "$env_file" <<EOF
export ANDROID_SDK_ROOT="$ANDROID_SDK_ROOT"
export ANDROID_HOME="$ANDROID_SDK_ROOT"
export FLUTTER_ROOT="$FLUTTER_ROOT"
export NDK_HOME="$ANDROID_SDK_ROOT/ndk/${SDK_NDK_VERSION}"

export PATH="\$FLUTTER_ROOT/bin:\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$PATH"
EOF

    # shellcheck source=/dev/null
    source "$env_file"

    if ! grep -q ".loca_dev_env" "$HOME/.bashrc"; then
        echo -e "\n# Loca_v6 dev environment" >> "$HOME/.bashrc"
        echo "source \"\$HOME/.loca_dev_env\"" >> "$HOME/.bashrc"
    fi

    log_ok "Environment configured. Run: source ~/.bashrc"
}

verify() {
    log_step "Running flutter doctor"
    "$FLUTTER_ROOT/bin/flutter" doctor -v
}

main() {
    echo -e "${BLUE}${BOLD}=== Loca_v6 Flutter + Android Setup ===${NC}\n"
    pre_flight
    install_system_packages
    install_java
    install_android_sdk
    install_flutter
    setup_environment
    verify

    echo -e "\n${GREEN}${BOLD}✅ SETUP COMPLETE!${NC}"
    echo "Open a **new terminal** or run: source ~/.bashrc"
    echo "Then: flutter devices"
}

main "$@"