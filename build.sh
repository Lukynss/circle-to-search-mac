#!/bin/bash
# Builds "Circle to Search.app" with plain swiftc (no Xcode project needed).
#
#   ./build.sh            build into ./build
#   ./build.sh run        build, then (re)launch the app
#   ./build.sh demo       build, then play a scripted lasso + Claude round-trip
#                         (needs no permissions; good for a first look)
#   ./build.sh install    build, copy to /Applications and launch from there
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Circle to Search.app"
BIN="$APP/Contents/MacOS/CircleToSearch"
BUNDLE_ID="local.circletosearch.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
PLIST="$APP/Contents/Info.plist"
cp Info.plist "$PLIST"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Stamp the build with the commit and repository it came from, so the app can tell
# when it has fallen behind GitHub and offer to update itself (Sources/Updater.swift).
# This only goes into the built app, never back into the repository.
COMMIT=""
DIRTY=false
REPO=""
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    COMMIT="$(git rev-parse HEAD 2>/dev/null || true)"
    if [ -n "$(git status --porcelain 2>/dev/null)" ]; then DIRTY=true; fi
    REPO="$(git remote get-url origin 2>/dev/null \
        | sed -E 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)##; s#\.git$##' || true)"
    if ! [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then REPO=""; fi
fi
plutil -insert CTSCommit -string "$COMMIT" "$PLIST"
plutil -insert CTSDirty -bool "$DIRTY" "$PLIST"
plutil -insert CTSRepository -string "$REPO" "$PLIST"
plutil -insert CTSSourceDirectory -string "$PWD" "$PLIST"

SDK_PATH="$(xcrun --show-sdk-path)"

echo "Compiling…"
swiftc -O -swift-version 5 \
    -sdk "$SDK_PATH" \
    -target "$(uname -m)-apple-macos14.0" \
    -o "$BIN" Sources/*.swift

# macOS ties the Accessibility and Screen Recording grants to the code signature.
# A real development certificate keeps them across rebuilds; an ad-hoc signature
# changes with every build, so the grants have to be given again each time.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Apple Development|Developer ID Application/ { print $2; exit }')}"
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" 2>/dev/null; then
    echo "Signed with your development certificate (permissions survive rebuilds)."
else
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
    echo "Signed ad hoc: no usable development certificate, so macOS will ask for"
    echo "the permissions again after every rebuild."
fi
echo "Built $APP"

quit_running() {
    # -a: when the app runs this script itself (its updater does), the app is an
    # ancestor of pkill, and pkill skips its own ancestors unless told otherwise.
    pkill -a -x CircleToSearch 2>/dev/null && sleep 0.4 || true
}

case "${1:-}" in
    run)
        quit_running
        open "$APP"
        echo "Running. Look for the lasso icon in the menu bar, then hold § and circle something."
        ;;
    demo)
        quit_running
        shift
        open -n "$APP" --args --demo "$@"
        ;;
    install)
        quit_running
        rm -rf "/Applications/Circle to Search.app"
        cp -R "$APP" /Applications/
        open "/Applications/Circle to Search.app"
        echo "Installed to /Applications and launched."
        ;;
    test)
        echo "Running unit tests…"
        TEST_BIN="build/CircleToSearchTests"
        TEST_SOURCES=()
        for f in Sources/*.swift; do
            [ "$(basename "$f")" = "main.swift" ] && continue
            TEST_SOURCES+=("$f")
        done
        swiftc -swift-version 5 \
            -sdk "$SDK_PATH" \
            -target "$(uname -m)-apple-macos14.0" \
            -o "$TEST_BIN" "${TEST_SOURCES[@]}" Tests/RunTests.swift
        "$TEST_BIN"
        rm -f "$TEST_BIN"
        ;;
    "") ;;
    *)
        echo "Unknown command: $1 (use run, demo, install or test)" >&2
        exit 1
        ;;
esac
