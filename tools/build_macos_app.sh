#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
ASSETS_DIR="$ROOT_DIR/assets"
APP_OUT="$MACOS_DIR/build/Virus.app"

if [ ! -f "$ASSETS_DIR/models.bin" ]; then
    echo "Error: extracted assets not found in $ASSETS_DIR"
    echo "Run: python3 tools/extract_virus.py --adf ~/Downloads/Virus.adf --out assets"
    exit 1
fi

echo "==> Building VirusMetal (Swift + Metal Release)..."
(cd "$MACOS_DIR" && swift build -c release)
BIN_PATH="$(cd "$MACOS_DIR" && swift build -c release --show-bin-path)/VirusMetal"

echo "==> Assembling $APP_OUT ..."
rm -rf "$APP_OUT"
mkdir -p "$APP_OUT/Contents/MacOS" "$APP_OUT/Contents/Resources/assets"

cp "$BIN_PATH" "$APP_OUT/Contents/MacOS/Virus"
chmod +x "$APP_OUT/Contents/MacOS/Virus"
cp "$ASSETS_DIR"/*.bin "$APP_OUT/Contents/Resources/assets/"

# Generate native macOS AppIcon.icns from a Metal GPU render of the launchpad
ICONSET_DIR="$MACOS_DIR/build/AppIcon.iconset"
ICON_SRC="$MACOS_DIR/build/icon_src.png"
rm -rf "$ICONSET_DIR" "$ICON_SRC"
mkdir -p "$ICONSET_DIR"
if (cd "$ROOT_DIR" && "$BIN_PATH" --headless-png "$ICON_SRC" --frames 2 >/dev/null 2>&1); then
    # Center-crop to 960x960 square focusing on the lander & launchpad
    sips --cropToHeightWidth 960 960 "$ICON_SRC" --out "$ICON_SRC" >/dev/null 2>&1 || true
    for sz in 16 32 128 256 512; do
        sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null 2>&1
        sz2=$((sz * 2))
        sips -z "$sz2" "$sz2" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1
    done
    iconutil -c icns "$ICONSET_DIR" -o "$APP_OUT/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 || true
fi
rm -rf "$ICONSET_DIR" "$ICON_SRC"

cat > "$APP_OUT/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Virus</string>
    <key>CFBundleExecutable</key>
    <string>Virus</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>org.zarch.virus.metal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Virus</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.arcade-games</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <false/>
    <key>GCSupportsControllerUserInteraction</key>
    <true/>
    <key>GCSupportedGameControllers</key>
    <array>
        <dict>
            <key>ProfileName</key>
            <string>ExtendedGamepad</string>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing $APP_OUT ..."
codesign --force --deep --sign - "$APP_OUT"

echo "==> Done! Launch with:"
echo "    open \"$APP_OUT\""
