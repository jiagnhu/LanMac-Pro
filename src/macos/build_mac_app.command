#!/bin/bash
set -e
cd "$(dirname "$0")"

ET_VER="v2.6.4"
APP_DIR="$HOME/Desktop/LanMac Pro.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

echo "========================================================"
echo "  LanMac Pro - Build Native macOS Desktop App"
echo "  Target: $APP_DIR"
echo "========================================================"

mkdir -p "$MACOS_DIR" "$RES_DIR"

if [ ! -f "$MACOS_DIR/LanDeskMac" ] || [ LanDeskMac.swift -nt "$MACOS_DIR/LanDeskMac" ]; then
    echo "[1/3] Compiling native Swift binary (ScreenCaptureKit + VideoToolbox)..."
    swiftc -O LanDeskMac.swift -o "$MACOS_DIR/LanDeskMac" || {
        echo "Compile failed: please run 'xcode-select --install' first."
        read -p "Press Enter to exit..."
        exit 1
    }
    chmod +x "$MACOS_DIR/LanDeskMac"
fi

if [ ! -x "$MACOS_DIR/easytier-core" ] || [ ! -x "$MACOS_DIR/easytier-cli" ]; then
    if [ -x "./easytier-core" ] && [ -x "./easytier-cli" ]; then
        cp "./easytier-core" "$MACOS_DIR/easytier-core"
        cp "./easytier-cli" "$MACOS_DIR/easytier-cli"
    else
        ARCH="$(uname -m)"
        if [ "$ARCH" = "arm64" ]; then
            ET_PKG="easytier-macos-aarch64-${ET_VER}.zip"
            ET_SUB="easytier-macos-aarch64"
        else
            ET_PKG="easytier-macos-x86_64-${ET_VER}.zip"
            ET_SUB="easytier-macos-x86_64"
        fi
        echo "[2/3] Downloading official EasyTier ${ET_VER} ($ARCH)..."
        URL="https://github.com/EasyTier/EasyTier/releases/download/${ET_VER}/${ET_PKG}"
        curl -fSL --connect-timeout 20 "$URL" -o easytier.zip || \
            curl -fSL --connect-timeout 20 "https://ghfast.top/$URL" -o easytier.zip
        unzip -oq easytier.zip -d _et_tmp
        cp "_et_tmp/${ET_SUB}/easytier-core" "$MACOS_DIR/easytier-core"
        cp "_et_tmp/${ET_SUB}/easytier-cli" "$MACOS_DIR/easytier-cli"
        rm -rf _et_tmp easytier.zip
    fi
    chmod +x "$MACOS_DIR/easytier-core" "$MACOS_DIR/easytier-cli"
    xattr -dr com.apple.quarantine "$MACOS_DIR/easytier-core" "$MACOS_DIR/easytier-cli" 2>/dev/null || true
fi

# Copy optional local mesh.conf into App Resources (never committed to Git)
for MC in "../../mesh.conf" "./mesh.conf"; do
    if [ -f "$MC" ]; then
        cp "$MC" "$RES_DIR/mesh.conf"
        echo "      Embedded local mesh.conf into App Resources."
        break
    fi
done

# Build native AppIcon.icns
ICON_PNG=""
[ -f "../../assets/LanMac.png" ] && ICON_PNG="../../assets/LanMac.png"
[ -f "./LanMac.png" ] && ICON_PNG="./LanMac.png"
if [ -n "$ICON_PNG" ] && command -v iconutil >/dev/null 2>&1; then
    ICONSET="/tmp/LanMac_$$.iconset"
    rm -rf "$ICONSET" && mkdir -p "$ICONSET"
    sips -z 16 16     "$ICON_PNG" --out "$ICONSET/icon_16x16.png"      >/dev/null 2>&1 || true
    sips -z 32 32     "$ICON_PNG" --out "$ICONSET/icon_16x16@2x.png"   >/dev/null 2>&1 || true
    sips -z 32 32     "$ICON_PNG" --out "$ICONSET/icon_32x32.png"      >/dev/null 2>&1 || true
    sips -z 64 64     "$ICON_PNG" --out "$ICONSET/icon_32x32@2x.png"   >/dev/null 2>&1 || true
    sips -z 128 128   "$ICON_PNG" --out "$ICONSET/icon_128x128.png"    >/dev/null 2>&1 || true
    sips -z 256 256   "$ICON_PNG" --out "$ICONSET/icon_128x128@2x.png" >/dev/null 2>&1 || true
    sips -z 256 256   "$ICON_PNG" --out "$ICONSET/icon_256x256.png"    >/dev/null 2>&1 || true
    sips -z 512 512   "$ICON_PNG" --out "$ICONSET/icon_256x256@2x.png" >/dev/null 2>&1 || true
    sips -z 512 512   "$ICON_PNG" --out "$ICONSET/icon_512x512.png"    >/dev/null 2>&1 || true
    iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns" 2>/dev/null || true
    rm -rf "$ICONSET"
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>LanDeskMac</string>
    <key>CFBundleIdentifier</key>
    <string>com.lanmac.desk</string>
    <key>CFBundleName</key>
    <string>LanMac Pro</string>
    <key>CFBundleDisplayName</key>
    <string>LanMac Pro</string>
    <key>CFBundleVersion</key>
    <string>4.0</string>
    <key>CFBundleShortVersionString</key>
    <string>4.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.3</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "[3/3] Signing and launching $APP_DIR..."
xattr -dr com.apple.quarantine "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - --identifier "com.lanmac.desk" "$APP_DIR" 2>/dev/null || true
touch "$APP_DIR"

pkill -x LanDeskMac 2>/dev/null || true
sleep 0.2
open "$APP_DIR"
echo "Done! Launch LanMac Pro directly from your Desktop."