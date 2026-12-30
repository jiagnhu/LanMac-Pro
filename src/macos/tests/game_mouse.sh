#!/bin/bash
# The game mouse on the controlled Mac. The shipping code, but what it would do to this Mac is only written down.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
{
    printf '%s\n' 'import AppKit' 'import CoreGraphics' 'var posted: [CGEvent] = []' 'var pointer = CGPoint(x: 400, y: 300)' \
        'extension Notification.Name { static let takeShortcutsBack = Notification.Name("none") }'
    sed -n '/^let LANMAC_INJECTED_TAG/p; /^let winVKToMacKeyCode/,/^]/p' LanDeskMac.swift
    sed -n '/^final class MacInputInjector {/,/^}/p' LanDeskMac.swift |
        sed -e 's/\([a-z]*\)\.post(tap: \.cghidEventTap)/posted.append(\1)/g' -e 's/CGEvent(source: nil)?\.location/Optional(pointer)/g'
    cat tests/GameMouse.swift
} > "$dir/main.swift"
if grep -Eq '\.post\(tap|CGEvent\(source|IOPMAssertionDeclareUserActivity' "$dir/main.swift"; then echo "Refusing to run an unrestricted test" >&2; exit 1; fi
swiftc -module-cache-path "$dir/modules" "$dir/main.swift" TrackpadGestures.swift -o "$dir/game-mouse"
"$dir/game-mouse"
