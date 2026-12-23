#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

# Build only the shipping encoder. No app entry point, desktop capture or sockets.
{
    printf '%s\n' 'import Foundation' 'import CoreMedia' 'import CoreVideo' 'import VideoToolbox'
    awk '/^final class MacHostH264Encoder \{/ { found = 1 }
         found { print }
         found && /^}/ { done = 1; exit }
         END { if (!done) exit 1 }' LanDeskMac.swift
} > "$out/Encoder.swift"
swiftc -module-cache-path "$out/modules" "$out/Encoder.swift" tests/H264Decoder.swift tests/EncoderSmoke.swift -o "$out/encoder-smoke"
"$out/encoder-smoke"
