#!/bin/bash
# Opens and closes the windows of the privacy screen as sessions do. They stay at 1% opacity, let clicks
# through, and the input guard is cut out: nothing covers the screen and no input is blocked. The lock is made
# up: this Mac is not locked.
# With LANMAC_PRIVACY_FULL=1 it is opaque, but only on a virtual display, over an app that is full screen there.
# That needs an existing Screen Recording grant and macOS 14.
# Then an optional argument is another checkout's src/macos, to compare.
set -euo pipefail
tests="$(cd "$(dirname "$0")" && pwd)"
source="${1:-$tests/..}/LanDeskMac.swift"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"; defaults delete lanmac-privacy-test 2>/dev/null || true; rm -f ~/Library/Preferences/lanmac-privacy-test.plist' EXIT
full="${LANMAC_PRIVACY_FULL:-}"
shield() { sed -n '/^private final class PrivacyShieldWindow/,/^private final class MacHostSession/p' "$source" | sed -e '$d' -e 's/^            self.installInputGuardOnMain()$//'; }
{
    echo 'import AppKit'
    echo 'let LANMAC_INJECTED_TAG: Int64 = 0'
    if [ -n "$full" ]; then
        shield | sed 's/NSScreen\.screens/testScreens()/g'
        if grep -q 'var coversScreens' "$source"; then echo 'private func makeShield() -> MacPrivacyShield { MacPrivacyShield(lock: { _ in }, isLocked: { false }) }'
        else echo 'extension MacPrivacyShield { var coversScreens: Bool { isActive } }; private func makeShield() -> MacPrivacyShield { MacPrivacyShield() }'; fi # before 5.4
        cat "$tests/PrivacyFull.swift"
    else
        shield | sed 's/w.alphaValue = 1.0/w.alphaValue = 0.01/'
        cat "$tests/Privacy.swift"
    fi
} > "$dir/main.swift"
if grep -Eq 'ScreenLock\.lock\(\)' "$dir/main.swift"; then echo "FAIL the test would lock this Mac"; exit 1; fi
if grep -Eq '^ +self.installInputGuardOnMain' "$dir/main.swift"; then echo "FAIL the test would block input"; exit 1; fi
if [ -z "$full" ]; then
    if grep -q 'alphaValue = 1' "$dir/main.swift"; then echo "FAIL the test would cover the screen"; exit 1; fi
    swiftc -module-cache-path "$dir/modules" "$dir/main.swift" -framework AppKit -o "$dir/lanmac-privacy-test"
    "$dir/lanmac-privacy-test"; exit
fi
if [ "$(grep -c 'NSScreen\.screens' "$dir/main.swift")" != 1 ]; then echo "FAIL the test would cover the screen"; exit 1; fi
mkdir "$dir/app"; cp "$tests/FullScreenApp.swift" "$dir/app/main.swift"
clang -fobjc-arc -fmodules -fmodules-cache-path="$dir/modules" -c "$tests/../VirtualDisplay.m" -o "$dir/bridge.o"
swiftc -module-cache-path "$dir/modules" -import-objc-header "$tests/../VirtualDisplay.h" "$dir/app/main.swift" "$dir/bridge.o" -framework AppKit -framework CoreGraphics -o "$dir/full-screen-app"
swiftc -module-cache-path "$dir/modules" "$dir/main.swift" -framework AppKit -framework ScreenCaptureKit -o "$dir/privacy"
"$dir/privacy" "$dir/full-screen-app"
