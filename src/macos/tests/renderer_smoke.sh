#!/bin/bash
# Build just the shipping codecs, without any host, networking or app startup code.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
extract() {
    awk -v name="$1" '
      $1=="final" && $2=="class" && $3==name { found=1 }
      found { print }
      found && /^}/ { done=1; exit }
      END { if (!done) exit 1 }
    ' "$2"
}
{
    printf '%s\n' 'import AppKit' 'import AVFoundation' 'import VideoToolbox' 'import QuartzCore'
    extract MacHostH264Encoder LanDeskMac.swift
    extract H264HardwareRenderer "${1:-LanDeskMac.swift}"
} > "$dir/Codecs.swift"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx12.3" -module-cache-path "$dir/modules" "$dir/Codecs.swift" tests/RendererSmoke.swift -o "$dir/renderer-smoke"
"$dir/renderer-smoke"
