#!/bin/sh
# Builds build/URMix.app, signed with the local Apple Development identity when there is one so
# macOS keeps its permission grants (Accessibility, audio capture) across rebuilds.
# `./build-app.sh install` also puts it in /Applications and restarts it from there.
set -e
cd "$(dirname "$0")"
swift build -c release
APP=build/URMix.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/URMix "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.urmix</string>
    <key>CFBundleName</key><string>URMix</string>
    <key>CFBundleExecutable</key><string>URMix</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Shows Live Spectra For The Interface Inputs.</string>
    <key>NSAudioCaptureUsageDescription</key><string>Shows Live Spectra For Computer Playback.</string>
</dict>
</plist>
EOF
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')
codesign --force --sign "${IDENTITY:--}" "$APP"
if [ "$1" = install ]; then
    pkill -x URMix || true
    # Launching while the old copy is still quitting fails.
    while pgrep -x URMix >/dev/null; do sleep 0.2; done
    sleep 1
    rm -rf /Applications/URMix.app
    cp -R "$APP" /Applications/
    APP=/Applications/URMix.app
    open "$APP"
fi
echo "$APP"
