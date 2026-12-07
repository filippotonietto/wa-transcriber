#!/bin/zsh
# Builds "WA Transcriber.app".
#   --install   also copy it to /Applications and launch it
#   --release   also package it as a zip for a GitHub release
set -euo pipefail
cd "$(dirname "$0")"

NAME="WA Transcriber"
BUNDLE_ID="app.wa-transcriber"
VERSION="1.0.0"
APP="build/$NAME.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "› Compiling"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework AVFoundation -framework ServiceManagement -framework UserNotifications -lsqlite3 \
  src/Core.swift src/Window.swift src/main.swift -o "$APP/Contents/MacOS/$NAME"

echo "› Icon"
swift scripts/make_icon.swift build/AppIcon.iconset >/dev/null
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cp worker/worker.py "$APP/Contents/Resources/worker.py"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>WA Transcriber</string>
</dict></plist>
EOF

echo "› Signing (ad-hoc, stable designated requirement)"
# An ad-hoc signature's default designated requirement is the cdhash, which changes
# on every build, so macOS would revoke Full Disk Access after each rebuild.
# Pinning the requirement to the bundle identifier keeps the permission valid.
codesign --force --sign - --timestamp=none \
  --requirements "=designated => identifier \"$BUNDLE_ID\"" "$APP"

if [[ " $* " == *" --release "* ]]; then
  ZIP="build/WA-Transcriber-$VERSION.zip"
  echo "› Packaging $ZIP"
  ditto -c -k --norsrc --keepParent "$APP" "$ZIP"
fi

if [[ " $* " == *" --install "* ]]; then
  echo "› Installing to /Applications"
  osascript -e "tell application \"$NAME\" to quit" 2>/dev/null || true
  pkill -x "$NAME" 2>/dev/null || true
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" "/Applications/"
  open "/Applications/$NAME.app"
fi
echo "✓ $APP"
