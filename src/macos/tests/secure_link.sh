#!/bin/bash
# Key agreement, PIN proofs and packet protection over local socket pairs.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
# The shipping packet functions, without the app.
{
    printf '%s\n' 'import Foundation'
    grep -E '^let (PKT_|maxPacketBytes)' LanDeskMac.swift
    for name in setSocketTimeouts sendAll recvExact buildPacket readPacket; do
        awk -v start="func $name(" 'index($0, start) == 1 { found = 1 } found { print } found && /^}/ { done = 1; exit } END { if (!done) exit 1 }' LanDeskMac.swift
    done
} > "$out/Packets.swift"
swiftc -O -parse-as-library -module-cache-path "$out/modules" "$out/Packets.swift" SecureLink.swift tests/SecureLinkTests.swift -o "$out/secure"
"$out/secure"
