#!/bin/bash
# The wall of the app with a made-up computer in the local network and a made-up tunnel.
# Shows no window, lets nobody control this Mac, and uses other ports, settings, folders and
# keychain items than the app. The relay server is an SSH server on this Mac, see relay.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
sshd=""
trap 'pkill -f "$dir/easytier-core" || true; [ -z "$sshd" ] || kill "$sshd" 2>/dev/null || true; rm -rf "$dir"; defaults delete lanmac-wall-test 2>/dev/null || true' EXIT
sed -e '/^\/\/ MARK: - Entry Point/,$d' \
    -e 's/^let DEFAULT_PORT: UInt16 = 38900/let DEFAULT_PORT: UInt16 = 39900/; s/^let DISCOVERY_PORT: UInt16 = 38901/let DISCOVERY_PORT: UInt16 = 39901/' \
    -e 's/hostServer\.start(pin: [A-Za-z.]*)/()/; s/HostSpeaker\.shared\.restoreAll()//; s/FileExchange\.removeOldFiles()//' \
    -e 's/NSApp\.setActivationPolicy(\.regular)/NSApp.setActivationPolicy(.prohibited)/; s/NSApp\.activate(ignoringOtherApps: true)//; s/refreshUpdateButton(); window\.makeKeyAndOrderFront(nil)/refreshUpdateButton()/; s/makeKeyAndOrderFront(nil)/orderOut(nil)/; s/orderFront(nil)/orderOut(nil)/' \
    -e 's/^            showAddHostSheet()$//; s/^        checkForUpdate(manual: false)$//; s/self?\.offerInstall(canSkip: true)//; s/\.runModal()/.answer()/' \
    -e 's/^        FileManager\.default\.homeDirectoryForCurrentUser.*LanMac", isDirectory: true)$/        URL(fileURLWithPath: CommandLine.arguments[1])/; s/easytier-core\.\*mac_unified_wan/no-such-process/; s/NSPasteboard\.general/testPasteboard/' \
    -e 's/"com\.lanmac\.desk\.relay"/"com.lanmac.wall-test.relay"/; s/NSApp\.stopModal(withCode: \.OK)/isDone = true/; s/sender\.miniaturize(nil)/isDone = true/' \
    -e 's/myIP: myLocalIp/myIP: "" \/* the made-up computer has it *\//' LanDeskMac.swift > "$dir/main.swift"
cat tests/Wall.swift >> "$dir/main.swift"
if grep -Eq '= 3890|hostServer\.start\(|makeKeyAndOrderFront|orderFront\(|Policy\(\.regular|activate\(ignoring|runModal|Application Support|homeDirectory|core\.\*mac|desk\.relay|stopModal\(withCode: \.OK|sender\.miniaturize|NSPasteboard\.general' "$dir/main.swift"; then echo "Refusing to run an unrestricted test" >&2; exit 1; fi
clang -O2 RelaySocket.c -o "$dir/lanmac-relay-socket"
clang -fobjc-arc -fmodules -fmodules-cache-path="$dir/modules" -c VirtualDisplay.m -o "$dir/bridge.o"
swiftc -module-cache-path "$dir/modules" -import-objc-header VirtualDisplay.h "$dir/main.swift" AppInstall.swift CapturePolicy.swift DirectLink.swift FileExchange.swift \
    KnownDevices.swift MeshRoute.swift OwnRelay.swift Reconnect.swift RemoteAudio.swift SecureLink.swift SystemShortcuts.swift TrackpadGestures.swift "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/lanmac-wall-test"
mkdir "$dir/mesh"
printf '#!/bin/sh\necho "$$" >> "%s/started"\nwhile sleep 0.2; do :; done\n' "$dir/mesh" > "$dir/easytier-core"
printf '#!/bin/sh\ncase " $* " in *" -v "*) exec cat "%s/details";; esac\nexec cat "%s/peers"\n' "$dir/mesh" "$dir/mesh" > "$dir/easytier-cli"
chmod +x "$dir/easytier-core" "$dir/easytier-cli"
ssh-keygen -q -t ed25519 -N "" -C "" -f "$dir/host"
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
printf '%s\n' "ListenAddress 127.0.0.1" "Port $port" "HostKey $dir/host" "PidFile $dir/pid" "AuthorizedKeysFile $dir/mesh/keys" "StrictModes no" \
    "UsePAM no" "PasswordAuthentication no" "KbdInteractiveAuthentication no" > "$dir/sshd.conf"
/usr/sbin/sshd -D -f "$dir/sshd.conf" -E "$dir/sshd.log" & sshd=$!
export LANMAC_TEST_SSH="$port"
env -u LANMAC_MESH_NAME -u LANMAC_MESH_SECRET "$dir/lanmac-wall-test" "$dir/mesh" || { tail -8 "$dir/sshd.log"; exit 1; }
