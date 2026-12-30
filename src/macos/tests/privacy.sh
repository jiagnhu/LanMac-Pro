#!/bin/bash
# Opens and closes the windows of the privacy screen as sessions do. They stay at 1% opacity, let clicks
# through, and the input guard is cut out: nothing covers the screen and no input is blocked.
# Optional argument: another checkout's src/macos, to compare.
set -euo pipefail
tests="$(cd "$(dirname "$0")" && pwd)"
source="${1:-$tests/..}/LanDeskMac.swift"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
{
    echo 'import AppKit'
    echo 'let LANMAC_INJECTED_TAG: Int64 = 0'
    sed -n '/^private final class PrivacyShieldWindow/,/^private final class MacHostSession/p' "$source" |
        sed -e '$d' -e 's/^            self.installInputGuardOnMain()$//' -e 's/w.alphaValue = 1.0/w.alphaValue = 0.01/'
    cat "$tests/Privacy.swift"
} > "$dir/main.swift"
if grep -Eq '^ +self.installInputGuardOnMain|alphaValue = 1' "$dir/main.swift"; then echo "FAIL the test would cover the screen"; exit 1; fi
swiftc -module-cache-path "$dir/modules" "$dir/main.swift" -framework AppKit -o "$dir/privacy"
"$dir/privacy"
