#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Win11USBCreator"
BUNDLE_DIR="$SCRIPT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building ${APP_NAME} (release)..."
cd "$SCRIPT_DIR"
mkdir -p "$SCRIPT_DIR/.build/release"
BIN_PATH="$SCRIPT_DIR/.build/release/${APP_NAME}"
SDK_PATH="$(xcrun --show-sdk-path)"
ARCH="$(uname -m)"

swiftc -O -parse-as-library -disable-sandbox \
    -sdk "$SDK_PATH" \
    -target "${ARCH}-apple-macosx14.0" \
    -framework SwiftUI \
    -framework AppKit \
    -framework WebKit \
    -framework UniformTypeIdentifiers \
    "$SCRIPT_DIR"/Sources/Win11USBCreator/*.swift \
    -o "$BIN_PATH"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "Packaging ${BUNDLE_DIR}..."
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Win11USBCreator</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.Win11USBCreator</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Windows 11 USB Creator</string>
    <key>CFBundleDisplayName</key>
    <string>Windows 11 USB Creator</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$BUNDLE_DIR" 2>/dev/null || true

echo "Done! App bundle created at: $BUNDLE_DIR"
