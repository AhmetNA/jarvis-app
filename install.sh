#!/bin/bash
# Jarvis — one-line install & update script
# Usage: curl -fsSL https://raw.githubusercontent.com/AhmetNA/jarvis-app/main/install.sh | bash
# Build from source instead of downloading the ready app: ... | bash -s -- --source
set -e

REPO="https://github.com/AhmetNA/jarvis-app.git"
ZIP_URL="https://github.com/AhmetNA/jarvis-app/releases/latest/download/Jarvis-arm64.zip"
INSTALL_DIR="$HOME/.jarvis"

echo "==> Jarvis installer"

# Check requirements
if [[ "$(uname -m)" != "arm64" ]]; then
    echo "Error: Jarvis requires Apple Silicon (M1/M2/M3/M4)."
    exit 1
fi

finish() {
    echo ""
    echo "  Jarvis is ready! Look for the Jarvis icon in your menu bar."
    echo "  Hold Fn (Globe), speak, release to transcribe."
    echo ""
    echo "  To update later, run this same command again."
}

install_release() {
    local tmp
    tmp="$(mktemp -d)"
    echo "==> Downloading the latest Jarvis release..."
    if ! curl -fL --progress-bar -o "$tmp/Jarvis.zip" "$ZIP_URL"; then
        rm -rf "$tmp"
        return 1
    fi
    pkill -x Jarvis 2>/dev/null && echo "==> Quit running Jarvis" || true
    rm -rf /Applications/Jarvis.app
    ditto -x -k "$tmp/Jarvis.zip" /Applications
    rm -rf "$tmp"
    # curl does not mark downloads as quarantined; clear it anyway in case something did.
    xattr -dr com.apple.quarantine /Applications/Jarvis.app 2>/dev/null || true
    echo "==> Installed at /Applications/Jarvis.app"
    open /Applications/Jarvis.app
}

install_source() {
    if ! xcode-select -p &>/dev/null; then
        echo "Error: Xcode Command Line Tools required. Run: xcode-select --install"
        exit 1
    fi

    pkill -x Jarvis 2>/dev/null && echo "==> Quit running Jarvis" || true

    if [ -d "$INSTALL_DIR/.git" ]; then
        echo "==> Updating existing install..."
        cd "$INSTALL_DIR"
        git pull --ff-only
    else
        echo "==> Cloning Jarvis..."
        rm -rf "$INSTALL_DIR"
        git clone "$REPO" "$INSTALL_DIR"
        cd "$INSTALL_DIR"
    fi

    echo "==> Building..."
    bash build.sh   # installs to /Applications and launches the app
}

if [ "${1:-}" = "--source" ]; then
    install_source
elif ! install_release; then
    echo "==> No ready release found; building from source instead."
    install_source
fi
finish
