#!/bin/bash
# Run without arguments to install into Applications. Offline packaging:
# LANMAC_BUILD_ONLY=1 LANMAC_APP_PATH="/existing/dir/LanMac Pro.app" \
# LANMAC_EASYTIER_DIR="/path/to/MacOS" LANMAC_ICON_PATH="/path/to/AppIcon.icns" \
# /bin/bash build_mac_app.command
# LANMAC_SIGN_IDENTITY="Apple Development: ..." signs with a stable identity.
# macOS then keeps the screen recording and accessibility grants after updates.
set -euo pipefail
umask 077

fail() { echo "LanMac Pro: $*" >&2; exit 1; }
src="$(cd "$(dirname "$0")" && pwd -P)"
build_only="${LANMAC_BUILD_ONLY:-0}"
case "$build_only" in 0|1) ;; *) fail "LANMAC_BUILD_ONLY must be 0 or 1." ;; esac
case "${1:-}" in ""|--lan) ;; *) fail "Usage: build_mac_app.command [--lan]" ;; esac
[ "$#" -le 1 ] || fail "Usage: build_mac_app.command [--lan]"
if [ "$build_only" = 1 ] && [ -z "${LANMAC_APP_PATH:-}" ]; then
    fail "Set LANMAC_APP_PATH to a staging .app outside the Desktop."
fi

if [ -w /Applications ]; then applications=/Applications; else applications="$HOME/Applications"; mkdir -p "$applications"; fi
target="${LANMAC_APP_PATH:-$applications/LanMac Pro.app}"
[[ "$target" == *.app ]] || fail "The destination must end in .app."
parent="$(cd "$(dirname "$target")" && pwd -P)" || fail "Create the destination's parent directory first."
target="$parent/$(basename "$target")"
if [ "$build_only" = 1 ] && [ -d "$HOME/Desktop" ]; then
    desktop="$(cd "$HOME/Desktop" && pwd -P)"
    case "$parent/" in "$desktop/"*) fail "Use a staging directory outside the Desktop." ;; esac
fi
identifier=com.lanmac.desk
version=5.2.10
[ ! -L "$target" ] || fail "Refusing to replace a symlink."
if [ -e "$target" ]; then
    [ -x "$target/Contents/MacOS/LanDeskMac" ] &&
        [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" = "$identifier" ] ||
        fail "Refusing to replace a different app or folder."
fi
is_certified() { /usr/bin/codesign -d -r- "$1" 2>/dev/null | grep -q 'certificate leaf'; }
if [ "$build_only" = 0 ]; then
    for id in $(/usr/bin/pgrep -U "$UID" -x LanDeskMac || true); do
        running="$(/bin/ps -o comm= -p "$id" || true)"
        case "$running" in ""|"$target/"*) ;; *) fail "Quit the other copy first: ${running%/Contents/*}" ;; esac
    done
fi
sources=(LanDeskMac.swift AppInstall.swift CapturePolicy.swift DirectLink.swift FileExchange.swift KnownDevices.swift MeshRoute.swift MeshSocket.c OwnRelay.swift RealCard.h Reconnect.swift RelaySocket.c
         RemoteAudio.swift SecureLink.swift SystemShortcuts.swift TrackpadGestures.swift VirtualDisplay.h VirtualDisplay.m)
for file in "${sources[@]}"; do
    [ -r "$src/$file" ] || fail "Missing source: $file"
done
# EasyTier may only be passed on together with these.
licenses="$src/../../licenses"
for file in EasyTier.txt LGPL-3.0.txt GPL-3.0.txt; do
    [ -s "$licenses/$file" ] || fail "Missing license: $file"
done
# Stop only a process whose executable is inside the app being updated.
stop_installed_tool() {
    local id exe="$target/Contents/MacOS/$1" attempt
    for id in $(/usr/bin/pgrep -U "$UID" -x "$1" || true); do
        if /usr/sbin/lsof -nP -a -p "$id" -d txt -Fn | grep -Fx "n$exe" >/dev/null; then
            /bin/kill -TERM "$id" || true
            for attempt in {1..30}; do
                if ! /bin/kill -0 "$id" 2>/dev/null; then break; fi
                sleep 0.1
            done
            if /bin/kill -0 "$id" 2>/dev/null; then fail "Close $exe and retry."; fi
        fi
    done
}

# Reuse an up-to-date local installation when the LAN launcher is invoked.
if [ "$build_only" = 0 ] && [ "${1:-}" = --lan ] && [ -x "$target/Contents/MacOS/LanDeskMac" ]; then
    installed="$target/Contents/MacOS/LanDeskMac"
    current="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$target/Contents/Info.plist" || true)"
    for file in "${sources[@]}" build_mac_app.command; do
        if [ "$src/$file" -nt "$installed" ]; then current=""; fi
    done
    if [ "$current" = "$version" ] && /usr/bin/codesign --verify --deep --strict "$target"; then
        stop_installed_tool LanDeskMac
        stop_installed_tool easytier-core
        open "$target" --args --lan
        exit 0
    fi
fi
if [ "$build_only" = 0 ]; then
    if [ -z "${LANMAC_SIGN_IDENTITY:-}" ] && [ "${LANMAC_ALLOW_ADHOC:-0}" != 1 ] && is_certified "$target"; then
        fail "The installed app is signed with a certificate. An unsigned build would lose its permissions and in-app updates. Set LANMAC_SIGN_IDENTITY, or LANMAC_ALLOW_ADHOC=1 to go ahead."
    fi
fi

arch="$(uname -m)"
case "$arch" in
    arm64) et_arch=aarch64 ;;
    x86_64) et_arch=x86_64 ;;
    *) fail "Unsupported architecture: $arch" ;;
esac
triple="$arch-apple-macosx12.3"
et_dir="${LANMAC_EASYTIER_DIR:-}"
has_easytier() { [ -x "$1/easytier-core" ] && [ -x "$1/easytier-cli" ]; }
if [ -n "$et_dir" ]; then
    has_easytier "$et_dir" || fail "LANMAC_EASYTIER_DIR needs executable easytier-core and easytier-cli."
elif has_easytier "$src"; then
    et_dir="$src"
elif has_easytier "$target/Contents/MacOS"; then
    et_dir="$target/Contents/MacOS"
elif [ "$build_only" = 1 ]; then
    fail "Offline build requires LANMAC_EASYTIER_DIR or local EasyTier binaries."
fi
icon="${LANMAC_ICON_PATH:-}"
if [ -z "$icon" ]; then
    icon="$src/../../assets/LanMac.png"
    if [ -f "$src/LanMac.png" ]; then icon="$src/LanMac.png"; fi
fi
[ -s "$icon" ] || fail "Missing app icon: $icon"
case "$icon" in *.png|*.icns) ;; *) fail "Use a PNG or ICNS app icon." ;; esac

# Build entirely in a fresh directory on the destination volume. No mesh.conf
# is packaged. LanMac reads the user's own Application Support profile.
stage="$(mktemp -d "$parent/.lanmac-build.XXXXXXXX")"
bundle="$stage/LanMac Pro.app"
previous="$stage/previous.app"
cleanup() {
    if [ -e "$previous" ] && [ ! -e "$target" ]; then
        mv -n "$previous" "$target" || return
    fi
    if [ -e "$previous" ] && [ -e "$bundle" ]; then
        echo "Previous build preserved at $previous" >&2
        return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
bin="$bundle/Contents/MacOS"
resources="$bundle/Contents/Resources"
mkdir -p "$bin" "$resources"
if [ -z "$et_dir" ]; then
    release=v2.6.4
    sub="easytier-macos-$et_arch"
    archive="$sub-$release.zip"
    echo "Downloading EasyTier $release from the official release."
    curl --fail --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 20 \
        -o "$stage/easytier.zip" "https://github.com/EasyTier/EasyTier/releases/download/$release/$archive"
    if [ "$arch" = arm64 ]; then
        digest=4be1882d1aa36d31c1d6ba0596f2cf8a097e371f8da124212324b2e0f8df7e4b
        [ "$(shasum -a 256 "$stage/easytier.zip" | awk '{print $1}')" = "$digest" ] ||
            fail "EasyTier archive checksum mismatch."
    fi
    for tool in easytier-core easytier-cli; do
        unzip -p "$stage/easytier.zip" "$sub/$tool" > "$bin/$tool"
    done
else
    cp "$et_dir/easytier-core" "$et_dir/easytier-cli" "$bin/"
fi
for tool in easytier-core easytier-cli; do
    chmod u+x "$bin/$tool"
    /usr/bin/lipo -verify_arch "$arch" "$bin/$tool"
done

echo "[1/3] Compiling LanMac Pro $version for $triple"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
cp "$src/LanDeskMac.swift" "$stage/main.swift"
clang -target "$triple" -isysroot "$sdk" -O2 -fobjc-arc -fmodules \
    -fmodules-cache-path="$stage/clang-modules" -c "$src/VirtualDisplay.m" -o "$stage/VirtualDisplay.o"
swiftc -target "$triple" -sdk "$sdk" -O -module-cache-path "$stage/swift-modules" \
    -import-objc-header "$src/VirtualDisplay.h" "$stage/main.swift" "$src/CapturePolicy.swift" "$src/KnownDevices.swift" "$src/MeshRoute.swift" "$src/DirectLink.swift" "$src/SystemShortcuts.swift" "$src/TrackpadGestures.swift" "$src/AppInstall.swift" \
    "$src/SecureLink.swift" "$src/Reconnect.swift" "$src/FileExchange.swift" "$src/RemoteAudio.swift" "$src/OwnRelay.swift" \
    "$stage/VirtualDisplay.o" -framework AppKit -framework CoreGraphics -framework IOKit -o "$bin/LanDeskMac"

clang -target "$triple" -isysroot "$sdk" -O2 -Wall -Werror -dynamiclib -install_name @rpath/libmeshsocket.dylib \
    "$src/MeshSocket.c" -o "$bin/libmeshsocket.dylib"
clang -target "$triple" -isysroot "$sdk" -O2 -Wall -Werror "$src/RelaySocket.c" -o "$bin/lanmac-relay-socket"

echo "[2/3] Packaging resources"
if [[ "$icon" == *.icns ]]; then
    cp "$icon" "$resources/AppIcon.icns"
else
    iconset="$stage/AppIcon.iconset"
    mkdir "$iconset"
    for n in 16 32 128 256 512; do
        sips -z "$n" "$n" "$icon" --out "$iconset/icon_${n}x${n}.png" >/dev/null
        m=$((n * 2))
        sips -z "$m" "$m" "$icon" --out "$iconset/icon_${n}x${n}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
fi
# Read-only, because a change would break the signature.
mkdir "$resources/Licenses"
install -m 444 "$licenses"/{EasyTier,LGPL-3.0,GPL-3.0}.txt "$resources/Licenses/"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>LanDeskMac</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleName</key><string>LanMac Pro</string>
    <key>CFBundleDisplayName</key><string>LanMac Pro</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>12.3</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
echo "[3/3] Signing and verifying"
sign_as="${LANMAC_SIGN_IDENTITY:--}"
chmod -R go+rX "$bundle" # Other accounts on this Mac may open it too.
/usr/bin/codesign --force --sign "$sign_as" --identifier "$identifier.meshsocket" "$bin/libmeshsocket.dylib"
/usr/bin/codesign --force --sign "$sign_as" --identifier "$identifier.relaysocket" "$bin/lanmac-relay-socket"
/usr/bin/codesign --force --sign "$sign_as" --identifier "$identifier" "$bundle"
if [ "$sign_as" = - ]; then
    echo "Ad-hoc signature: macOS asks for screen recording and accessibility again after every update."
fi
/usr/bin/codesign --verify --deep --strict "$bundle"

if [ -e "$target" ]; then
    if [ "$build_only" = 0 ]; then
        stop_installed_tool LanDeskMac
        stop_installed_tool easytier-core
    fi
    mv -n "$target" "$previous"
fi
[ ! -e "$target" ] || fail "Destination already exists."
mv -n "$bundle" "$target"
[ ! -e "$bundle" ] || fail "Failed to install the new build."
echo "Built $target"
if [ "$build_only" = 0 ] && [ -e "$HOME/Desktop/LanMac Pro.app" ] && [ "$parent" != "$HOME/Desktop" ]; then
    echo "An older copy is still on the Desktop. Move it to the Trash."
fi
if [ "$build_only" = 0 ]; then
    if [ "${1:-}" = --lan ]; then
        open "$target" --args --lan
    else
        open "$target"
    fi
fi
