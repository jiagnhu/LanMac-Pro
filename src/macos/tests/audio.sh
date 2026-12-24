#!/bin/bash
# Sound coding and buffering. With --capture it also plays a tone too faint to hear and
# captures it, which needs the screen recording permission.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library -module-cache-path "$out/modules" RemoteAudio.swift tests/AudioTests.swift -o "$out/audio"
"$out/audio" "$out" "$@"
