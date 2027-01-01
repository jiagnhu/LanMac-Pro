#!/bin/bash
# Opt-in integration test of a whole connection: encryption, clipboard, files, sound,
# reconnecting, older hosts and impostors. Uses an existing Screen Recording grant, a
# virtual display with a window of its own, private clipboards, a temporary folder and
# separate ports. The part "screens" has two virtual displays. The part "relay" goes through an SSH server on this Mac, see relay.sh. With LANMAC_TEST_TONE=1 it plays a tone too faint to hear.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
# The app without its windows. Nothing real may be captured, clicked, read or asked for.
sed -e '/^final class TechPillButton/,$d' \
    -e 's/^let DEFAULT_PORT: UInt16 = 38900/let DEFAULT_PORT: UInt16 = UInt16(ProcessInfo.processInfo.environment["LANMAC_TEST_PORT"] ?? "47900")!/' \
    -e 's/^let DISCOVERY_PORT: UInt16 = 38901/let DISCOVERY_PORT: UInt16 = DEFAULT_PORT + 1/' \
    -e 's/SCContentFilter(display: \([a-z]*\), excludingWindows: [^)]*)/try await testFilter(\1)/' \
    -e 's/if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }//' \
    -e 's/CGRequestPostEventAccess()//' \
    -e '/^        injector.wakeDisplayNudge()/d' \
    -e 's/proxyPort: 10880/proxyPort: testMeshPort/' \
    -e 's/injector.handleGesture(step)/testGestures.append(step)/' \
    -e 's/injector\.handleMouseMove(/testMove(injector, /; s/injector\.handleMouseBtn(/testButton(injector, /' \
    -e 's/return d.displayID != kCGNullDirectDisplay/return (testPart != "screens" || d.displayID != CGMainDisplayID()) \&\& d.displayID != kCGNullDirectDisplay/' \
    -e 's/injector.handleGameMouse(step)/testMouse.append(step)/' \
    -e 's/LinkMemory()/LinkMemory(store: testStore)/' \
    -e 's/ScreenLock\.lock()/testLock()/; s/injector\.triggerRemoteSystemAction(0)/_ = testLock()/; s/ScreenLock\.isLocked/testLocked/' \
    -e 's/^            self.installInputGuardOnMain()$//' -e 's/w.alphaValue = 1.0/w.alphaValue = 0.01/' \
    -e 's/canEndShield: Bool { AXIsProcessTrusted() }/canEndShield: Bool { testCanEnd }/' \
    -e 's/sound?\.play(payload)/soundPackets += 1; &/' \
    -e 's/ClipboardFiles.moveToDownloads(urls)/ClipboardFiles.moveToDownloads(urls, folder: testFolder.appendingPathComponent("Downloads"))/' \
    -e 's/NSPasteboard\.general/hostBoard/g' LanDeskMac.swift > "$dir/main.swift"
cat tests/Connection.swift >> "$dir/main.swift"
sed -e 's|\[0\].appendingPathComponent("com.lanmac.desk/Transfers", isDirectory: true)|[0].appendingPathComponent("com.lanmac.desk.test", isDirectory: true)|' \
    -e 's/NSPasteboard = \.general/NSPasteboard = hostBoard/' \
    -e 's|FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)|[testFolder]|' FileExchange.swift > "$dir/FileExchange.swift"
# Both ends are in one process here. The app plays what it records.
sed 's/excludesCurrentProcessAudio = false/excludesCurrentProcessAudio = true/' RemoteAudio.swift > "$dir/RemoteAudio.swift"
if grep -Eq 'excludingWindows:|NSPasteboard\.general|CGRequest|wakeDisplayNudge\(\)$|= 3890|10880' "$dir/main.swift"; then echo "Refusing to run an unrestricted test" >&2; exit 1; fi
if grep -Eq 'ScreenLock\.lock|triggerRemoteSystemAction\(0\)' "$dir/main.swift"; then echo "Refusing to lock this Mac" >&2; exit 1; fi
# The privacy screen stays nearly transparent and blocks no input, as in privacy.sh.
if grep -Eq '^ +self.installInputGuardOnMain|alphaValue = 1' "$dir/main.swift"; then echo "Refusing to cover the screen" >&2; exit 1; fi
grep -q 'try await testFilter(display)' "$dir/main.swift"
grep -q 'testGestures.append(step)' "$dir/main.swift"
grep -q 'testMouse.append(step)' "$dir/main.swift"
grep -q 'canEndShield: Bool { testCanEnd }' "$dir/main.swift"
grep -q 'return (testPart != "screens"' "$dir/main.swift"
if grep -Eq 'injector\.handleMouse(Move|Btn)' "$dir/main.swift"; then echo "Refusing to move the mouse of this Mac" >&2; exit 1; fi
if grep -q '\.general' "$dir/FileExchange.swift"; then echo "Refusing to use the real clipboard" >&2; exit 1; fi
grep -q 'static let store = \[testFolder\]\[0\]' "$dir/FileExchange.swift"
clang -O2 RelaySocket.c -o "$dir/lanmac-relay-socket"
clang -fobjc-arc -fmodules -fmodules-cache-path="$dir/modules" -c VirtualDisplay.m -o "$dir/bridge.o"
swiftc -module-cache-path "$dir/modules" -import-objc-header VirtualDisplay.h "$dir/main.swift" "$dir/FileExchange.swift" \
    CapturePolicy.swift DirectLink.swift MeshRoute.swift OwnRelay.swift Reconnect.swift "$dir/RemoteAudio.swift" SecureLink.swift TrackpadGestures.swift "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/connection-test"
# One part after another: macOS does not list displays reliably while several virtual
# ones come and go.
# New displays keep macOS busy: a service for wallpapers uses all processors for a while, and the system may take
# long to say which displays there are. That is not what is tested here, so wait for both.
cat > "$dir/ready.swift" <<'SWIFT'
import Foundation
import ScreenCaptureKit
let done = DispatchSemaphore(value: 0)
SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { _, _ in done.signal() }
exit(done.wait(timeout: .now() + 5) == .success ? 0 : 1)
SWIFT
swiftc -module-cache-path "$dir/modules" "$dir/ready.swift" -o "$dir/ready"
calm() {
    for _ in $(seq 40); do
        ps -axo pcpu,comm | awk '/AmbientDisplayAgent$/ && $1 > 30 { busy = 1 } END { exit busy }' && "$dir/ready" && return
        sleep 1
    done
    echo "macOS is still busy with the displays, what follows may fail because of that"
}
run() {
    calm
    local work="$dir/work-$2"
    mkdir -p "$work/Downloads"
    cp "$dir/tone.wav" "$work/"
    LANMAC_TEST_PART="$1" LANMAC_TEST_PORT="$2" LANMAC_TEST_DIR="$work" LANMAC_TEST_HELPER="$dir/lanmac-relay-socket" "$dir/connection-test" -LanMacHostDisplayMode "$([ "$1" = screens ] && echo 2 || echo 1)" > "$work/log" 2>&1 || echo "FAIL part $1" >> "$work/log"
}
python3 - "$dir/tone.wav" <<'PY'
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000)
    f.writeframes(b"".join(struct.pack("<h", round(33 * math.sin(2 * math.pi * 1000 * n / 48000))) for n in range(48000 * 5)))
PY
port=47900
for part in ${LANMAC_TEST_PARTS:-chain 1 2 3 4 privacy screens relay}; do run "$part" "$port"; port=$((port + 10)); done
grep -hE 'PASS|FAIL|failed|stopped|Fatal' "$dir"/work-*/log || true
if grep -q FAIL "$dir"/work-*/log; then
    if [ -n "${LANMAC_TEST_LOGS:-}" ]; then cat "$dir"/work-*/log "$dir"/work-*/sshd.log > "$LANMAC_TEST_LOGS" 2>/dev/null || true; fi
    exit 1
fi
