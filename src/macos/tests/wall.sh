#!/bin/bash
# The wall of the app with a made-up computer in the local network and a made-up tunnel.
# Shows no window, lets nobody control this Mac, and uses other ports, settings and folders
# than the app.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'pkill -f "$dir/easytier-core" || true; rm -rf "$dir"; defaults delete lanmac-wall-test 2>/dev/null || true' EXIT
sed -e '/^\/\/ MARK: - Entry Point/,$d' \
    -e 's/^let DEFAULT_PORT: UInt16 = 38900/let DEFAULT_PORT: UInt16 = 39900/; s/^let DISCOVERY_PORT: UInt16 = 38901/let DISCOVERY_PORT: UInt16 = 39901/' \
    -e 's/hostServer\.start(pin: [A-Za-z.]*)/()/; s/HostSpeaker\.shared\.restoreAll()//; s/FileExchange\.removeOldFiles()//' \
    -e 's/NSApp\.setActivationPolicy(\.regular)/NSApp.setActivationPolicy(.prohibited)/; s/NSApp\.activate(ignoringOtherApps: true)//; s/refreshUpdateButton(); window\.makeKeyAndOrderFront(nil)/refreshUpdateButton()/; s/makeKeyAndOrderFront(nil)/orderOut(nil)/' \
    -e 's/^            showAddHostSheet()$//; s/^        checkForUpdate(manual: false)$//; s/self?\.offerInstall(canSkip: true)//; s/\.runModal()/.answer()/' \
    -e 's/^        FileManager\.default\.homeDirectoryForCurrentUser.*LanMac", isDirectory: true)$/        URL(fileURLWithPath: CommandLine.arguments[1])/; s/easytier-core\.\*mac_unified_wan/no-such-process/; s/NSPasteboard\.general/testPasteboard/' \
    -e 's/myIP: myLocalIp/myIP: "" \/* the made-up computer has it *\//' LanDeskMac.swift > "$dir/main.swift"
cat tests/Wall.swift >> "$dir/main.swift"
if grep -Eq '= 3890|hostServer\.start\(|makeKeyAndOrderFront|Policy\(\.regular|activate\(ignoring|runModal|Application Support|homeDirectory|core\.\*mac|NSPasteboard\.general' "$dir/main.swift"; then echo "Refusing to run an unrestricted test" >&2; exit 1; fi
clang -fobjc-arc -fmodules -fmodules-cache-path="$dir/modules" -c VirtualDisplay.m -o "$dir/bridge.o"
swiftc -module-cache-path "$dir/modules" -import-objc-header VirtualDisplay.h "$dir/main.swift" AppInstall.swift CapturePolicy.swift DirectLink.swift FileExchange.swift \
    KnownDevices.swift MeshRoute.swift Reconnect.swift RemoteAudio.swift SecureLink.swift SystemShortcuts.swift TrackpadGestures.swift "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/lanmac-wall-test"
mkdir "$dir/mesh"
printf '#!/bin/sh\necho "$$" >> "%s/started"\nwhile sleep 0.2; do :; done\n' "$dir/mesh" > "$dir/easytier-core"
printf '#!/bin/sh\nexec cat "%s/peers"\n' "$dir/mesh" > "$dir/easytier-cli"
chmod +x "$dir/easytier-core" "$dir/easytier-cli"
env -u LANMAC_MESH_NAME -u LANMAC_MESH_SECRET "$dir/lanmac-wall-test" "$dir/mesh"
