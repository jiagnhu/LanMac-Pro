#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"; defaults delete lanmac.test.known 2>/dev/null || true' EXIT
swiftc -module-cache-path "$out/modules" CapturePolicy.swift KnownDevices.swift MeshRoute.swift SystemShortcuts.swift TrackpadGestures.swift Reconnect.swift tests/main.swift -o "$out/policy"
"$out/policy"
flags=(-fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -framework Foundation -framework CoreGraphics -framework ColorSync -Wall -Wextra -Werror)
clang "${flags[@]}" VirtualDisplay.m tests/VirtualDisplayProbe.m -o "$out/probe"
"$out/probe" "$@"
clang "${flags[@]}" -DLM_DISABLE_VIRTUAL_DISPLAY VirtualDisplay.m tests/VirtualDisplayProbe.m -o "$out/unavailable"
"$out/unavailable" --expect-unsupported
