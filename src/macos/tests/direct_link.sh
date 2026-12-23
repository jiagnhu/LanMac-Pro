#!/bin/bash
# Cable discovery and the host listener, on the loopback interface only.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library -module-cache-path "$out/modules" DirectLink.swift tests/DirectLinkTests.swift -o "$out/direct"
"$out/direct"
