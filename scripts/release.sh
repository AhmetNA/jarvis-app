#!/bin/bash
# Builds Jarvis.app and publishes it as a GitHub release, so people can install it without
# building. Usage: bash scripts/release.sh v1.2   (DRY_RUN=1 builds the zip but publishes nothing)
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:?Usage: bash scripts/release.sh <tag, e.g. v1.2>}"
REPO="AhmetNA/jarvis-app"
APP="build/Jarvis.app"
ZIP="build/Jarvis-arm64.zip"

# Installed apps compare this tag with their CFBundleShortVersionString to offer the update.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Jarvis/Info.plist)"
if [ "$TAG" != "v$VERSION" ]; then
    echo "Error: tag $TAG does not match CFBundleShortVersionString $VERSION in Jarvis/Info.plist."
    exit 1
fi

if [ -n "$(git status --porcelain)" ]; then
    echo "Error: commit your changes first; the release must match a pushed commit."
    exit 1
fi

# build.sh quits the running Jarvis; open it again afterwards.
if pgrep -x Jarvis >/dev/null; then
    trap 'open /Applications/Jarvis.app 2>/dev/null || true' EXIT
fi

# Releases are signed with the self-signed "Jarvis" certificate from the maintainer's
# keychain: it carries no personal details, and the same identity on every release keeps
# macOS permissions across updates. Override with SIGNING_IDENTITY=... if needed.
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Jarvis}" SKIP_INSTALL=1 bash build.sh

# An ad-hoc signature changes with every build, so macOS would ask for the microphone and
# accessibility permissions again after each update. Only a real signing identity keeps them.
SIGNATURE="$(codesign -dvv "$APP" 2>&1)"
if ! grep -q '^Authority=' <<<"$SIGNATURE"; then
    echo "Error: $APP is ad-hoc signed. Import the \"Jarvis\" signing certificate into the keychain."
    exit 1
fi
codesign --verify --deep --strict "$APP"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "==> $ZIP ($(du -h "$ZIP" | cut -f1))"

if [ "${DRY_RUN:-}" = "1" ]; then
    echo "Dry run: nothing published."
    exit 0
fi

COMMIT="$(git rev-parse HEAD)"
if [ -z "$(git branch -r --contains "$COMMIT")" ]; then
    echo "Error: push $COMMIT to GitHub first."
    exit 1
fi

gh release create "$TAG" "$ZIP" --repo "$REPO" --target "$COMMIT" \
    --title "Jarvis $TAG" --generate-notes
echo "==> Published: https://github.com/$REPO/releases/tag/$TAG"
