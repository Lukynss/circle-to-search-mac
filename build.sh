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

mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

echo "Compiling…"
swiftc -O -swift-version 5 \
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
    pkill -x CircleToSearch 2>/dev/null && sleep 0.4 || true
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
    "") ;;
    *)
        echo "Unknown command: $1 (use run, demo or install)" >&2
        exit 1
        ;;
esac
