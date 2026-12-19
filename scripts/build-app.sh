#!/bin/bash
# Builds "VoiceInk Meetings.app" into ./build. Signs ad-hoc by default.
#
#   scripts/build-app.sh                       # ad-hoc signed (for local testing)
#   scripts/build-app.sh --identity <SHA1|name> [--keychain <path>]
#
# Signing with a stable local certificate (via --identity) lets macOS keep
# Microphone and System Audio Recording permissions across rebuilds.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="VoiceInk Meetings"
APP="$ROOT/build/$APP_NAME.app"
IDENTITY="-"
KEYCHAIN=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --identity) IDENTITY="$2"; shift 2 ;;
    --keychain) KEYCHAIN="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

cd "$ROOT"
swift build -c release --arch arm64 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\]' || true
BIN="$(swift build -c release --arch arm64 --show-bin-path)/VoiceInkMeetings"
[[ -x "$BIN" ]] || { echo "Build failed: $BIN missing" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VoiceInkMeetings"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.1.$BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :VIMGitCommit string $COMMIT" "$APP/Contents/Info.plist"

SIGN_ARGS=(--force --timestamp=none --options runtime --entitlements Resources/VoiceInkMeetings.entitlements --sign "$IDENTITY")
[[ -n "$KEYCHAIN" ]] && SIGN_ARGS+=(--keychain "$KEYCHAIN")
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (0.1.$BUILD_NUMBER, $COMMIT)"
