#!/bin/bash
# Opt-in integration test of a whole connection: encryption, clipboard, files, sound,
# reconnecting, older hosts and impostors. Uses an existing Screen Recording grant, a
# virtual display with a window of its own, private clipboards, a temporary folder and
# separate ports. With LANMAC_TEST_TONE=1 it plays a tone too faint to hear.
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
    -e 's/injector.handleGesture(step)/testGestures.append(step)/' \
    -e 's/LinkMemory()/LinkMemory(store: testStore)/' \
    -e 's/sound?\.play(payload)/soundPackets += 1; &/' \
    -e 's/ClipboardFiles.moveToDownloads(urls)/ClipboardFiles.moveToDownloads(urls, folder: testFolder.appendingPathComponent("Downloads"))/' \
    -e 's/NSPasteboard\.general/hostBoard/g' LanDeskMac.swift > "$dir/main.swift"
cat tests/Connection.swift >> "$dir/main.swift"
sed -e 's|\[0\].appendingPathComponent("com.lanmac.desk/Transfers", isDirectory: true)|[0].appendingPathComponent("com.lanmac.desk.test", isDirectory: true)|' \
    -e 's/NSPasteboard = \.general/NSPasteboard = hostBoard/' \
    -e 's|FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)|[testFolder]|' FileExchange.swift > "$dir/FileExchange.swift"
# Both ends are in one process here. The app plays what it records.
sed 's/excludesCurrentProcessAudio = false/excludesCurrentProcessAudio = true/' RemoteAudio.swift > "$dir/RemoteAudio.swift"
if grep -Eq 'excludingWindows:|NSPasteboard\.general|CGRequest|wakeDisplayNudge\(\)$|= 3890' "$dir/main.swift"; then echo "Refusing to run an unrestricted test" >&2; exit 1; fi
grep -q 'try await testFilter(display)' "$dir/main.swift"
grep -q 'testGestures.append(step)' "$dir/main.swift"
if grep -q '\.general' "$dir/FileExchange.swift"; then echo "Refusing to use the real clipboard" >&2; exit 1; fi
grep -q 'static let store = \[testFolder\]\[0\]' "$dir/FileExchange.swift"
clang -fobjc-arc -fmodules -fmodules-cache-path="$dir/modules" -c VirtualDisplay.m -o "$dir/bridge.o"
swiftc -module-cache-path "$dir/modules" -import-objc-header VirtualDisplay.h "$dir/main.swift" "$dir/FileExchange.swift" \
    CapturePolicy.swift DirectLink.swift Reconnect.swift "$dir/RemoteAudio.swift" SecureLink.swift TrackpadGestures.swift "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/connection-test"
# One part after another: macOS does not list displays reliably while several virtual
# ones come and go.
run() {
    local work="$dir/work-$2"
    mkdir -p "$work/Downloads"
    cp "$dir/tone.wav" "$work/"
    LANMAC_TEST_PART="$1" LANMAC_TEST_PORT="$2" LANMAC_TEST_DIR="$work" "$dir/connection-test" -LanMacHostDisplayMode 1 > "$work/log" 2>&1 || echo "FAIL part $1" >> "$work/log"
}
python3 - "$dir/tone.wav" <<'PY'
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000)
    f.writeframes(b"".join(struct.pack("<h", round(33 * math.sin(2 * math.pi * 1000 * n / 48000))) for n in range(48000 * 5)))
PY
port=47900
for part in ${LANMAC_TEST_PARTS:-chain 1 2 3 4}; do run "$part" "$port"; port=$((port + 10)); done
grep -hE 'PASS|FAIL|failed|stopped|Fatal' "$dir"/work-*/log || true
if grep -q FAIL "$dir"/work-*/log; then
    if [ -n "${LANMAC_TEST_LOGS:-}" ]; then cat "$dir"/work-*/log > "$LANMAC_TEST_LOGS"; fi
    exit 1
fi
