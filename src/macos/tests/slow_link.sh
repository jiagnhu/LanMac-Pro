#!/bin/bash
# Opt-in local capture test. Optional argument: another checkout's src/macos.
set -euo pipefail
tests="$(cd "$(dirname "$0")" && pwd)"
cd "${1:-$tests/..}"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
modules="$dir/modules"
# Compile just the authenticated session. No TCP/UDP, input injection,
# clipboard access or general screen capture is allowed in this executable.
sed -e '/^final class MacHostServer/,$d' \
    -e '/^func getLocalIPv4/,/^}/d' \
    -e '/^func connectTcp/,/^}/d' \
    -e '/^func connectViaSocks5/,/^}/d' \
    -e '/^final class MacInputInjector/,/^}/d' \
    -e '/injector\.wakeDisplayNudge()/d' \
    -e '/injector\.releaseAllInputs()/d' \
    -e '/case PKT_MOUSE_MOVE:/,/case PKT_REQ_KEYFRAME:/{/case PKT_REQ_KEYFRAME:/!d;}' \
    -e '/injector\.trigger/d' \
    -e '/case PKT_CLIP_TEXT:/,/case PKT_PING:/{/case PKT_PING:/!d;}' \
    -e '/let cc = NSPasteboard.general.changeCount/,/^            }$/d' \
    -e 's/cfg.showsCursor = true/cfg.showsCursor = false/' \
    -e 's/guard let \([a-zA-Z]*\) = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }/&; guard acceptTestFrame(\1) else { return }/' \
    -e 's/SCContentFilter(display: \([a-z]*\), excludingWindows: [^)]*)/try await testFilter(\1)/' \
    LanDeskMac.swift > "$dir/main.swift"
grep -q 'try await testFilter(display)' "$dir/main.swift"
grep -q 'guard acceptTestFrame(' "$dir/main.swift"
# Reuse the smoke test's virtual-screen window and process/window ID checks.
# Keep green reserved for the very last static image.
sed -n '/^private var testID:/,/^private extension MacHostSession/p' "$tests/StreamSmoke.swift" |
    sed -e '/^private extension MacHostSession/d' \
        -e 's/window.backgroundColor = NSColor(calibratedHue:.*$/window.backgroundColor = phaseColor()/' \
        -e 's/guard display.displayID == testID, testID > 0 else/let (testID, testNumber) = display.displayID == secondID ? (secondID, secondNumber) : (testID, testNumber)\
    guard display.displayID == testID, testID > 0 else/' \
        -e 's/^private var testID: .*/&; private var secondID: CGDirectDisplayID = 0, secondNumber: CGWindowID = 0/' \
        -e 's/window.orderFrontRegardless()/window.ignoresMouseEvents = true; window.orderFrontRegardless()/' >> "$dir/main.swift"
cat "$tests/H264Decoder.swift" "$tests/${LANMAC_PROBE:-SlowLink}.swift" >> "$dir/main.swift"
if grep -En 'excludingWindows:|NSPasteboard|\.post\(tap:|Darwin\.(connect|socket)\(|cfg.showsCursor = true' "$dir/main.swift"; then
    echo "Refusing to run an unrestricted probe" >&2
    exit 1
fi
test "$(grep -c 'SCContentFilter(' "$dir/main.swift")" = 1
grep -Fq 'SCContentFilter(display: display, including: [window])' "$dir/main.swift"
clang -fobjc-arc -fmodules -fmodules-cache-path="$modules" -c VirtualDisplay.m -o "$dir/bridge.o"
flags=(-module-cache-path "$modules" -import-objc-header VirtualDisplay.h)
if [[ $# == 1 ]] && ! grep -q '^struct HostVideoMetrics' CapturePolicy.swift; then flags+=(-D LEGACY_HOST); fi
if grep -q '^func automaticStart(fast: Bool, wan' CapturePolicy.swift; then flags+=(-D LANMAC_WAN_START); fi
if grep -q 'own: Bool = false, channel' LanDeskMac.swift; then flags+=(-D LANMAC_OWN_RELAY); fi
if grep -q 'side: (screen' LanDeskMac.swift; then flags+=(-D LANMAC_SCREENS); fi
sources=(CapturePolicy.swift)
for file in FileExchange.swift RemoteAudio.swift SecureLink.swift TrackpadGestures.swift; do if [ -f "$file" ]; then sources+=("$file"); fi; done
swiftc -O "${flags[@]}" "$dir/main.swift" "${sources[@]}" "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/slow-link"
if [[ "${BUILD_ONLY:-0}" != 1 ]]; then "$dir/slow-link"; fi
