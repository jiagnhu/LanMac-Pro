#!/bin/bash
# File and picture transfer between two in-process ends. Uses a temporary folder and a
# clipboard of its own, never the real clipboard or Downloads.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
mkdir "$out/work"
swiftc -parse-as-library -module-cache-path "$out/modules" FileExchange.swift tests/FileExchangeTests.swift -o "$out/files"
"$out/files" "$out/work"
