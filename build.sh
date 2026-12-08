#!/bin/zsh
# Builds "WA Transcriber.app".
#   --install   also copy it to /Applications and launch it
#   --release   also package it as a zip for a GitHub release
# Environment overrides: VERSION (default: the latest v* tag), FEED_URL (the Sparkle appcast).
set -euo pipefail
cd "$(dirname "$0")"

NAME="WA Transcriber"
BUNDLE_ID="app.wa-transcriber"
APP="build/$NAME.app"

# Sparkle (auto-update), downloaded once into .cache and checked against a pinned checksum.
SPARKLE_VERSION="2.10.1"
SPARKLE_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
# Public half of the EdDSA key that signs updates; the private half is the SPARKLE_PRIVATE_KEY
# repository secret, used only by the release workflow.
SPARKLE_PUBLIC_KEY="Rr1CpN8IBT0O1kJLXn5sbFAQdFvatjtl6Di1v0vb8S4="
SPARKLE_DIR=".cache/Sparkle-$SPARKLE_VERSION"

# Releases are tagged vX.Y.Z by the release workflow; a local build takes the latest tag.
VERSION="${VERSION:-$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || echo v0.0.0)}"
VERSION="${VERSION#v}"

# Updates are read from the appcast attached to this repository's latest GitHub release.
REPO="${GITHUB_REPOSITORY:-$(git remote get-url origin 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##')}"
FEED_URL="${FEED_URL:-https://github.com/$REPO/releases/latest/download/appcast.xml}"

# SwiftUI's macros (@State) ship with Xcode, not with the Command Line Tools.
macros="Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"
if [[ ! -e "$(xcode-select -p)/$macros" ]]; then
  xcode=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | head -1)
  [[ -z "$xcode" && -d /Applications/Xcode.app ]] && xcode=/Applications/Xcode.app
  if [[ -z "$xcode" || ! -e "$xcode/Contents/Developer/$macros" ]]; then
    echo "error: building needs Xcode (SwiftUI macros are missing from $(xcode-select -p))" >&2
    exit 1
  fi
  export DEVELOPER_DIR="$xcode/Contents/Developer"
fi

if [[ ! -d "$SPARKLE_DIR/Sparkle.framework" ]]; then
  echo "› Downloading Sparkle $SPARKLE_VERSION"
  mkdir -p .cache
  tarball=".cache/Sparkle-$SPARKLE_VERSION.tar.xz"
  curl -fsSL -o "$tarball" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  if [[ "$(shasum -a 256 "$tarball" | cut -d' ' -f1)" != "$SPARKLE_SHA256" ]]; then
    rm -f "$tarball"
    echo "error: Sparkle download does not match the pinned checksum" >&2
    exit 1
  fi
  rm -rf "$SPARKLE_DIR" && mkdir -p "$SPARKLE_DIR"
  tar -xf "$tarball" -C "$SPARKLE_DIR" 2>/dev/null
  rm -f "$tarball"
fi

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

echo "› Compiling $VERSION"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework AVFoundation -framework ServiceManagement -framework UserNotifications -lsqlite3 \
  -F "$SPARKLE_DIR" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  src/Core.swift src/Window.swift src/Updater.swift src/main.swift -o "$APP/Contents/MacOS/$NAME"
ditto "$SPARKLE_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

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
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>WA Transcriber</string>
  <key>SUFeedURL</key><string>$FEED_URL</string>
  <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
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
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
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
