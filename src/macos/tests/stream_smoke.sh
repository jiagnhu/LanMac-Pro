#!/bin/bash
# Opt-in integration test. Uses an existing Screen Recording grant, creates a
# temporary display and captures only a synthetic window owned by this process.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
modules="$dir/modules"
# Drop the server and GUI entry point, restrict the capture filter to the test
# window and disable the clipboard timer's data source and cursor wake event.
sed -e '/^final class MacHostServer/,$d' \
    -e 's/let filter = SCContentFilter(display: display, excludingWindows: \[\])/let filter = try await testFilter(display)/' \
    -e 's/CGDisplayCopyDisplayMode(id)?.pixelWidth ?? .*$/3840/' \
    -e 's/let cc = NSPasteboard.general.changeCount/let cc = -1/' \
    -e '/^        injector.wakeDisplayNudge()/d' LanDeskMac.swift > "$dir/main.swift"
cat tests/StreamSmoke.swift tests/H264Decoder.swift >> "$dir/main.swift"
if grep -Eq 'excludingWindows:|let cc = NSPasteboard|injector.wakeDisplayNudge' "$dir/main.swift"; then exit 1; fi
grep -q 'try await testFilter(display)' "$dir/main.swift"
# The virtual display has 1920 pixels. Pretend to more to reach the larger levels.
grep -A1 'func nativePixelWidth' "$dir/main.swift" | grep -q '^    3840$'
clang -fobjc-arc -fmodules -fmodules-cache-path="$modules" -c VirtualDisplay.m -o "$dir/bridge.o"
swiftc -module-cache-path "$modules" -import-objc-header VirtualDisplay.h "$dir/main.swift" CapturePolicy.swift FileExchange.swift RemoteAudio.swift SecureLink.swift TrackpadGestures.swift "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/stream-probe"
"$dir/stream-probe"
