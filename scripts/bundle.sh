#!/bin/sh
# Builds dist/Proximity Mac.app from a release build and signs it.
# Signs with $SIGN_IDENTITY when set (a stable certificate keeps camera and microphone permissions
# across rebuilds); otherwise ad-hoc, which macOS treats as a new app after every build.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product ProximityMac
BIN="$(swift build -c release --show-bin-path)/ProximityMac"

APP="dist/Proximity Mac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ProximityMac"
# Bundle.module looks in Contents/Resources; without this the face model is missing and enrolment crashes.
cp -R "$(dirname "$BIN")/ProximityMac_PresenceSensors.bundle" "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Use the local "Proximity Mac Dev" certificate when it exists, so rebuilds keep their permissions.
if [ -z "${SIGN_IDENTITY:-}" ] && security find-certificate -c "Proximity Mac Dev" >/dev/null 2>&1; then
    SIGN_IDENTITY="Proximity Mac Dev"
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
