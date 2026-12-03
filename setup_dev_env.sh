#!/bin/bash
#
# ==============================================================
# Complete Android + Flutter + NDK Development Environment Setup
# ==============================================================
# This script installs the full development stack for building
# the loca_v6 (Wowzee) Flutter project on a fresh Linux system.
#
# It installs:
#   - System dependencies (curl, wget, git, unzip, etc.)
#   - Java JDK 17 (required for Gradle 8.x / AGP 8.x)
#   - Android SDK Command-Line Tools (latest)
#   - Android SDK platforms, build-tools, NDK, cmake
#   - Flutter SDK (stable channel)
#   - Project dependencies (flutter pub get)
#
# All output is logged to a timestamped file in /tmp for review.
#
# Usage:
#   chmod +x setup_dev_env.sh
#   ./setup_dev_env.sh
#
# The script can be re-run safely; it skips already-installed
# components when possible.
# ==============================================================

set -euo pipefail

# ----- Bash guard: re-exec with bash if invoked via sh -----------------------
if [ -z "${BASH_VERSION:-}" ]; then
    if command -v bash >/dev/null 2>&1; then
        exec bash "$0" "$@"
    else
        echo "ERROR: This script requires Bash. Install bash or run with: bash $0" >&2
        exit 1
    fi
fi

# ----- Configuration (tweak as needed) --------------------------------------

# Project root (directory where this script lives)
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Installation root (all toolchains go here)
INSTALL_ROOT="${INSTALL_ROOT:-$HOME/android-dev}"

# Java
JAVA_VERSION="${JAVA_VERSION:-17}"          # JDK 17 is verified with AGP 8.9 + Gradle 8.12

# Android SDK
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$INSTALL_ROOT/android-sdk}"
SDKMANAGER="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager"

# SDK components (pinned to stable versions; adjust as needed)
SDK_BUILD_TOOLS="${SDK_BUILD_TOOLS:-35.0.0}"
SDK_PLATFORMS="${SDK_PLATFORMS:-android-35}"
SDK_NDK_VERSION="${SDK_NDK_VERSION:-27.0.12077973}"   # Matches Flutter 3.x NDK default
SDK_CMAKE_VERSION="${SDK_CMAKE_VERSION:-3.22.1}"

# Flutter
FLUTTER_ROOT="${FLUTTER_ROOT:-$INSTALL_ROOT/flutter}"
FLUTTER_CHANNEL="${FLUTTER_CHANNEL:-stable}"

# ----- Logging System -------------------------------------------------------
# Everything gets written to both stdout and a dated log file.

LOG_DIR="${LOG_DIR:-/tmp/loca_setup_logs}"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/setup_$(date +%Y%m%d_%H%M%S).log"

# Redirect stdout+stderr through tee; also keep fd 3 for raw tty control
exec > >(tee -ai "$LOG_FILE") 2>&1

# Colours
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
NC='\033[0m'

# ----- Timestamp helpers ----------------------------------------------------

SCRIPT_START=$(date +%s)

# ----- Detect terminal ------------------------------------------------------
if [ -t 1 ]; then
    HAS_TTY=1
else
    HAS_TTY=0
fi

ts() {
    date '+%Y-%m-%d %H:%M:%S'
}

# Log levels
log_info()   { echo -e "${BLUE}[$(ts) INFO]${NC}   $*"; }
log_ok()     { echo -e "${GREEN}[$(ts) OK]${NC}     $*"; }
log_warn()   { echo -e "${YELLOW}[$(ts) WARN]${NC}  $*"; }
log_err()    { echo -e "${RED}[$(ts) ERROR]${NC}  $*"; }
log_step()   { echo -e "${MAGENTA}${BOLD}[$(ts) STEP]${NC}   $*"; }
log_sub()    { echo -e "${CYAN}[$(ts)  ..]${NC}    $*"; }
log_raw()    { echo -e "$*"; }

# ----- Spinner for long operations ------------------------------------------

spinner() {
    local pid=$1
    local msg=$2
    local delay=0.1
    local spinstr='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    while kill -0 "$pid" 2>/dev/null; do
        for i in $(seq 0 9); do
            printf "\r${CYAN}[%s]${NC} %s ... %s" "$(ts)" "$msg" "${spinstr:$i:1}"
            sleep $delay
        done
    done
    printf "\r${GREEN}[%s]${NC} %s ... ${GREEN}done${NC}\n" "$(ts)" "$msg"
}

# ----- Wrapper: run a command with live + spinner feedback ------------------
# Usage: run_with_spinner "Descriptive message" command arg1 arg2 ...

run_with_spinner() {
    local msg=$1
    shift
    log_sub "$msg"
    ("$@" > /dev/null 2>&1) &
    local pid=$!
    spinner "$pid" "$msg"
    wait "$pid"
    local rc=$?
    if [ $rc -ne 0 ]; then
        log_err "Command failed (exit $rc): $*"
        exit $rc
    fi
}

# ----- Banner ---------------------------------------------------------------

show_banner() {
    log_raw ""
    log_raw "${BLUE}${BOLD}┌─────────────────────────────────────────────────────┐${NC}"
    log_raw "${BLUE}${BOLD}│                                                         │${NC}"
    log_raw "${BLUE}${BOLD}│  Complete Android + Flutter + NDK Setup                │${NC}"
    log_raw "${BLUE}${BOLD}│  Project: ${NC}loca_v6 ${YELLOW}(Wowzee)${NC}                │${NC}"
    log_raw "${BLUE}${BOLD}│                                                         │${NC}"
    log_raw "${BLUE}${BOLD}│  Started: $(ts)                │${NC}"
    log_raw "${BLUE}${BOLD}│  Log:     ${NC}$LOG_FILE${NC}      "
    log_raw "${BLUE}${BOLD}│                                                         │${NC}"
    log_raw "${BLUE}${BOLD}└─────────────────────────────────────────────────────┘${NC}"
    log_raw ""
}

# ----- Pre-flight -----------------------------------------------------------

pre_flight() {
    log_step "Pre-flight checks …"

    # OS detection
    if [ ! -f /etc/os-release ]; then
        log_err "This script is designed for Linux (Debian/Ubuntu)."
        exit 1
    fi
    # shellcheck source=/dev/null
    . /etc/os-release
    if [ "$ID" != "ubuntu" ] && [ "$ID" != "debian" ]; then
        log_warn "Your OS is '$ID' – the package manager commands assume apt."
        log_warn "Proceed at your own risk."
    fi

    # Not root
    if [ "$(id -u)" -eq 0 ]; then
        log_err "Do NOT run this script as root. Run as a normal user."
        exit 1
    fi

    # Disk space
    local available
    available=$(df --output=avail "$HOME" 2>/dev/null | tail -1)
    log_info "Disk space available in $HOME: $((available / 1024 / 1024)) GB"
    if [ "$available" -lt 5000000 ]; then
        log_warn "Low disk space (< 5 GB). Installation may fail."
    fi

    log_ok "Pre-flight passed (OS: $ID $VERSION_ID)."
}

# ----- System Packages ------------------------------------------------------

install_system_packages() {
    log_step "Installing system dependencies …"

    log_sub "Updating package lists …"
    sudo apt-get update -qq 2>&1 | tail -2 || true

    local packages=(
        curl wget git unzip zip xz-utils lsb-release software-properties-common
        ninja-build pkg-config clang cmake
        libgl1-mesa-dev libglu1-mesa-dev
        libgtk-3-dev liblzma-dev libstdc++-12-dev libsecret-1-dev
        libjsoncpp-dev libwebp-dev libssl-dev python3
    )
    # Audio/video libs (for Flutter linux desktop & plugins that depend on ffmpeg)
    local av_packages=(
        libavformat-dev libavcodec-dev libswresample-dev libavutil-dev
    )

    log_info "Installing ${#packages[@]} packages (apt-get install) …"
    sudo apt-get install -y -qq "${packages[@]}" "${av_packages[@]}" 2>&1 | tail -5 || true

    # Verify key tools
    for tool in curl wget git unzip zip cmake ninja clang pkg-config; do
        if command -v "$tool" >/dev/null 2>&1; then
            log_ok "$tool: $(command -v "$tool")"
        else
            log_warn "$tool not found after install"
        fi
    done

    log_ok "System packages installed."
}

# ----- Java ----------------------------------------------------------------

install_java() {
    log_step "Installing Java JDK $JAVA_VERSION (OpenJDK) …"

    # Check if Java is already installed and matching version
    if command -v java >/dev/null 2>&1; then
        local current_ver
        current_ver=$(java -version 2>&1 | head -1 | grep -oP 'version "\K[0-9]+')
        if [ "$current_ver" = "$JAVA_VERSION" ]; then
            log_ok "Java JDK $JAVA_VERSION already installed: $(java -version 2>&1 | head -1 | tr -d '\n')"
            return
        fi
        log_info "Found Java version $current_ver, need $JAVA_VERSION. Upgrading …"
    fi

    # Install Ubuntu's openjdk package (always available in official repos)
    log_info "Installing openjdk-${JAVA_VERSION}-jdk from Ubuntu repos …"
    sudo apt-get install -y -qq "openjdk-${JAVA_VERSION}-jdk" 2>&1 | tail -5 || {
        log_err "Failed to install openjdk-${JAVA_VERSION}-jdk. Try: sudo apt-get update && sudo apt-get install openjdk-${JAVA_VERSION}-jdk"
        exit 1
    }

    # Verify
    if command -v java >/dev/null 2>&1; then
        local installed_ver
        installed_ver=$(java -version 2>&1 | head -1 | grep -oP 'version "\K[0-9]+')
        if [ "$installed_ver" = "$JAVA_VERSION" ]; then
            log_ok "Java JDK $JAVA_VERSION installed successfully."
            log_info "$(java -version 2>&1 | head -1)"
        else
            log_warn "Installed Java version $installed_ver (requested $JAVA_VERSION). This should still work."
            log_info "$(java -version 2>&1 | head -1)"
        fi
    else
        log_err "Java installation failed: 'java' command not found after install."
        exit 1
    fi
}

# ----- Android SDK ---------------------------------------------------------

install_android_sdk() {
    log_step "Installing Android SDK to $ANDROID_SDK_ROOT …"

    mkdir -p "$ANDROID_SDK_ROOT"

    # --- Command-line tools ---
    if [ ! -f "$SDKMANAGER" ]; then
        log_info "Downloading Android command-line tools …"
        local cmdline_url="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"
        local tmp_zip="/tmp/cmdline-tools.zip"
        local tmp_dir="/tmp/cmdline-tools-tmp"

        wget -q --show-progress "$cmdline_url" -O "$tmp_zip"
        log_info "Extracting command-line tools …"
        mkdir -p "$tmp_dir"
        unzip -q "$tmp_zip" -d "$tmp_dir"
        mkdir -p "$ANDROID_SDK_ROOT/cmdline-tools"
        mv "$tmp_dir/cmdline-tools" "$ANDROID_SDK_ROOT/cmdline-tools/latest"
        rm -f "$tmp_zip"
        rm -rf "$tmp_dir"
        log_ok "Command-line tools installed at $SDKMANAGER"
    else
        log_ok "Command-line tools already present."
    fi

    # --- Licenses ---
    log_info "Accepting SDK licenses …"
    yes | "$SDKMANAGER" --licenses >/dev/null 2>&1 || true
    log_ok "SDK licenses accepted."

    # --- Install packages with individual progress ---
    local packages=(
        "platform-tools"
        "build-tools;${SDK_BUILD_TOOLS}"
        "platforms;${SDK_PLATFORMS}"
        "ndk;${SDK_NDK_VERSION}"
        "cmake;${SDK_CMAKE_VERSION}"
    )

    for pkg in "${packages[@]}"; do
        # Short display name
        local display_name
        display_name=$(echo "$pkg" | tr ';' ' ')

        # Check if already installed
        if "$SDKMANAGER" --list_installed 2>/dev/null | grep -q "$pkg"; then
            log_ok "SDK $display_name already installed."
            continue
        fi

        log_info "Installing SDK $display_name …"
        "$SDKMANAGER" --install "$pkg" 2>&1 | while IFS= read -r line; do
            # Suppress progress bars but show percentage and name
            if echo "$line" | grep -E '^\[' >/dev/null 2>&1; then
                # Extract percentage from lines like "[==   ] 45% ..."
                local pct
                pct=$(echo "$line" | grep -oE '[0-9]+(?=%)' || true)
                if [ -n "$pct" ]; then
                    printf "\r${CYAN}[%s]${NC}  Installing %-30s %3d%%" "$(ts)" "$display_name" "$pct"
                fi
            else
                # Print non-progress lines
                [ -n "$line" ] && echo "  $line"
            fi
        done
        printf "\n"
        log_ok "SDK $display_name installed."
    done

    # Show installed SDK packages
    log_info "Installed SDK packages:"
    "$SDKMANAGER" --list_installed 2>/dev/null | grep -v "^\[=" | head -30 | sed 's/^/  /'
    log_ok "Android SDK packages installed."
}

# ----- Flutter ------------------------------------------------------------

install_flutter() {
    log_step "Installing Flutter SDK ($FLUTTER_CHANNEL channel) …"

    if [ -d "$FLUTTER_ROOT/.git" ]; then
        log_ok "Flutter SDK already cloned."
        log_info "Updating Flutter SDK …"
        git -C "$FLUTTER_ROOT" fetch --tags 2>&1
        git -C "$FLUTTER_ROOT" checkout "$FLUTTER_CHANNEL" 2>&1
        git -C "$FLUTTER_ROOT" pull 2>&1
    else
        log_info "Cloning Flutter SDK (this may take a while) …"
        mkdir -p "$INSTALL_ROOT"
        git clone --depth 1 -b "$FLUTTER_CHANNEL" \
            https://github.com/flutter/flutter.git "$FLUTTER_ROOT" 2>&1
    fi

    log_info "Running 'flutter precache' to pre-download artifacts …"
    "$FLUTTER_ROOT/bin/flutter" precache 2>&1

    log_ok "Flutter SDK installed at $FLUTTER_ROOT."
    log_ok "Flutter version: $("$FLUTTER_ROOT/bin/flutter" --version 2>&1 | head -3)"
}

# ----- Environment Variables -----------------------------------------------

setup_environment() {
    log_step "Setting up environment variables …"

    local env_file="$HOME/.loca_dev_env"

    cat > "$env_file" <<EOF
# ---- Loca_v6 Development Environment ----
# Source this file with: source \$HOME/.loca_dev_env

export ANDROID_SDK_ROOT="$ANDROID_SDK_ROOT"
export ANDROID_HOME="$ANDROID_SDK_ROOT"
export FLUTTER_ROOT="$FLUTTER_ROOT"
export NDK_HOME="$ANDROID_SDK_ROOT/ndk/${SDK_NDK_VERSION}"

# Add to PATH
export PATH="\$FLUTTER_ROOT/bin:\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$PATH"
EOF

    log_info "Wrote environment file: $env_file"

    # Source it now for the remainder of this script
    # shellcheck disable=SC1090
    source "$env_file"

    # Also append to .bashrc if not already there
    if ! grep -q "source \$HOME/.loca_dev_env" "$HOME/.bashrc" 2>/dev/null; then
        {
            echo ""
            echo "# Loca_v6 development environment"
            echo "if [ -f \"\$HOME/.loca_dev_env\" ]; then"
            echo "    source \"\$HOME/.loca_dev_env\""
            echo "fi"
        } >> "$HOME/.bashrc"
        log_ok "Added source line to ~/.bashrc"
    else
        log_ok "~/.bashrc already sources the env file."
    fi

    # Verify PATH is set up
    log_info "PATH now includes:"
    echo "$PATH" | tr ':' '\n' | grep -E "(flutter|android|platform-tools)" | sed 's/^/  /'

    log_ok "Environment variables configured."
}

# ----- Project Setup -------------------------------------------------------

setup_project() {
    log_step "Setting up project dependencies …"

    cd "$PROJECT_DIR"

    log_info "Running 'flutter pub get' …"
    "$FLUTTER_ROOT/bin/flutter" pub get 2>&1

    log_ok "Project dependencies resolved."
}

# ----- Verify --------------------------------------------------------------

verify_installation() {
    log_step "Verifying installation with 'flutter doctor' …"
    log_raw ""
    "$FLUTTER_ROOT/bin/flutter" doctor -v 2>&1
    log_raw ""

    # Quick sanity checks
    log_raw ""
    log_info "${BOLD}=== Verification Summary ===${NC}"
    log_raw ""
    log_info "Java:        $(java -version 2>&1 | head -1)"
    log_info "Android SDK: $ANDROID_SDK_ROOT"
    local ndk_dir
    ndk_dir=$(ls -d "$ANDROID_SDK_ROOT/ndk/"* 2>/dev/null | head -1 || echo "not found")
    log_info "NDK:         $ndk_dir"
    log_info "Flutter:     $FLUTTER_ROOT"
    log_info "Flutter bin: $(command -v flutter 2>/dev/null || echo 'not in PATH')"
    log_raw ""
}

# ----- Main ----------------------------------------------------------------

main() {
    show_banner

    local total_start
    total_start=$(date +%s)

    pre_flight
    install_system_packages
    install_java
    install_android_sdk
    install_flutter
    setup_environment
    setup_project
    verify_installation

    local total_end
    total_end=$(date +%s)
    local elapsed=$((total_end - total_start))
    local minutes=$((elapsed / 60))
    local seconds=$((elapsed % 60))

    log_raw ""
    log_raw "${GREEN}${BOLD}┌─────────────────────────────────────────────────────┐${NC}"
    log_raw "${GREEN}${BOLD}│  ✅  SETUP COMPLETE!                               │${NC}"
    log_raw "${GREEN}${BOLD}├─────────────────────────────────────────────────────┤${NC}"
    printf "${GREEN}${BOLD}│${NC}  Total time:  %02d min %02d sec                         ${GREEN}${BOLD}│${NC}\n" $minutes $seconds
    log_raw "${GREEN}${BOLD}├─────────────────────────────────────────────────────┤${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  Log saved to:                                      ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  $LOG_FILE  │${NC}"
    log_raw "${GREEN}${BOLD}├─────────────────────────────────────────────────────┤${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  What was installed:                                ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}    • Java JDK ${JAVA_VERSION} (OpenJDK)                 ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}    • Android SDK                                      ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}      - Build-tools ${SDK_BUILD_TOOLS}                    ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}      - Platform ${SDK_PLATFORMS}                         ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}      - NDK ${SDK_NDK_VERSION}                             ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}      - CMake ${SDK_CMAKE_VERSION}                         ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}    • Flutter SDK (${FLUTTER_CHANNEL})                       ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}├─────────────────────────────────────────────────────┤${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  Next steps:                                          ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  1. Open a NEW terminal (or 'source ~/.bashrc')       ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  2. Run 'flutter devices' to check devices            ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}│${NC}  3. Run 'flutter run' from the project directory      ${GREEN}${BOLD}│${NC}"
    log_raw "${GREEN}${BOLD}└─────────────────────────────────────────────────────┘${NC}"
    log_raw ""
    log_info "Full log available at: $LOG_FILE"
    log_raw ""
}

main "$@"