#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Gif2mp4"
BUILD_DIR="$ROOT_DIR/.build"
TEST_BUILD_DIR="$(mktemp -d /tmp/${APP_NAME}-tests.XXXXXX)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="/tmp/$APP_NAME-build.app"
EXPORT_APP_DIR="/tmp/$APP_NAME.app"
ZIP_PATH="$DIST_DIR/$APP_NAME.zip"
CLI_DOC_SOURCE="$ROOT_DIR/CLI.md"
CLI_DOC_DEST="$DIST_DIR/Gif2mp4 CLI.md"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
INFO_PLIST="$CONTENTS_DIR/Info.plist"
EXECUTABLE=""
CLI_EXECUTABLE_SOURCE=""
CLI_EXECUTABLE_NAME="gif2mp4-cli"
ICON_SOURCE="$ROOT_DIR/Assets/AppIcon.png"
ICON_NAME="AppIcon"
ICON_TEMP_DIR="$(mktemp -d /tmp/${APP_NAME}-icon.XXXXXX)"
ICONSET_DIR="$ICON_TEMP_DIR/$ICON_NAME.iconset"
ICON_FILE="$ICON_TEMP_DIR/$ICON_NAME.icns"

cleanup() {
    rm -rf "$ICON_TEMP_DIR"
    rm -rf "$TEST_BUILD_DIR"
}

trap cleanup EXIT

ACTIVE_DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select --print-path)}"

if [[ "$ACTIVE_DEVELOPER_DIR" == "/Library/Developer/CommandLineTools" ]]; then
    echo "A full Xcode installation is required. Select it with xcode-select before building Gif2mp4." >&2
    exit 1
fi

if [[ ! -x "$ACTIVE_DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
    echo "Xcode could not be verified. Install and select a full Xcode installation before building Gif2mp4." >&2
    exit 1
fi

mkdir -p "$DIST_DIR"

swift test --scratch-path "$TEST_BUILD_DIR"
swift build -c release
BUILD_BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BUILD_BIN_DIR/$APP_NAME"
CLI_EXECUTABLE_SOURCE="$BUILD_BIN_DIR/Gif2mp4CLI"

if [[ ! -f "$CLI_DOC_SOURCE" ]]; then
    echo "Missing CLI documentation source at: $CLI_DOC_SOURCE" >&2
    exit 1
fi

if [[ ! -f "$ICON_SOURCE" ]]; then
    echo "Missing app icon source at: $ICON_SOURCE" >&2
    exit 1
fi

if ! command -v iconutil >/dev/null 2>&1; then
    echo "iconutil is required to build the app icon." >&2
    exit 1
fi

mkdir -p "$ICONSET_DIR"

create_icon() {
    local size="$1"
    local filename="$2"
    sips -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET_DIR/$filename" >/dev/null
}

create_icon 16 icon_16x16.png
create_icon 32 icon_16x16@2x.png
create_icon 32 icon_32x32.png
create_icon 64 icon_32x32@2x.png
create_icon 128 icon_128x128.png
create_icon 256 icon_128x128@2x.png
create_icon 256 icon_256x256.png
create_icon 512 icon_256x256@2x.png
create_icon 512 icon_512x512.png
create_icon 1024 icon_512x512@2x.png

iconutil -c icns "$ICONSET_DIR" -o "$ICON_FILE"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
cp "$CLI_EXECUTABLE_SOURCE" "$MACOS_DIR/$CLI_EXECUTABLE_NAME"
cp "$ICON_FILE" "$RESOURCES_DIR/$ICON_NAME.icns"
chmod +x "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$CLI_EXECUTABLE_NAME"

cat > "$INFO_PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Gif2mp4</string>
    <key>CFBundleExecutable</key>
    <string>Gif2mp4</string>
    <key>CFBundleIdentifier</key>
    <string>com.grey.gif2mp4</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Gif2mp4</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>27.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

xattr -cr "$APP_DIR"
codesign --force --deep --sign - "$APP_DIR"
xattr -cr "$APP_DIR"

rm -rf "$EXPORT_APP_DIR"
ditto --norsrc --noextattr --noqtn --noacl "$APP_DIR" "$EXPORT_APP_DIR"
chmod +x "$EXPORT_APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$EXPORT_APP_DIR/Contents/MacOS/$CLI_EXECUTABLE_NAME"

xattr -cr "$EXPORT_APP_DIR"
codesign --force --deep --sign - "$EXPORT_APP_DIR"
xattr -cr "$EXPORT_APP_DIR"
codesign --verify --deep --strict "$EXPORT_APP_DIR"

rm -f "$ZIP_PATH"
cp "$CLI_DOC_SOURCE" "$CLI_DOC_DEST"
ditto --norsrc --noextattr --noqtn --noacl -c -k --keepParent "$EXPORT_APP_DIR" "$ZIP_PATH"

# The project folder may add Finder metadata to app bundles. Keep a local copy for
# convenience, but create the distributable ZIP from the verified temporary copy.
rm -rf "$DIST_DIR/$APP_NAME.app"
ditto --norsrc --noextattr --noqtn --noacl "$EXPORT_APP_DIR" "$DIST_DIR/$APP_NAME.app"

echo "Built app bundle at: $DIST_DIR/$APP_NAME.app"
echo "Built clean export at: $EXPORT_APP_DIR"
echo "Built zip at: $ZIP_PATH"
echo "Built CLI guide at: $CLI_DOC_DEST"
echo "Launch $APP_NAME.app once after install or after moving it to refresh the terminal command: gif2mp4"
