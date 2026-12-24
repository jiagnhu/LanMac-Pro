#!/bin/bash
# Tests the parts of the Windows app that run without Windows, also against the Mac app's
# code. Needs a Mac with Docker and the image mono:6.12.
set -euo pipefail
cd "$(dirname "$0")/.."
mac=../macos
out="$(mktemp -d)"
peer=
trap '[ -z "$peer" ] || kill "$peer" 2>/dev/null; rm -rf "$out"' EXIT
{
    printf '%s\n' 'import Foundation'
    grep -E '^let (PKT_|maxPacketBytes)' $mac/LanDeskMac.swift
    for name in setSocketTimeouts sendAll recvExact buildPacket readPacket; do
        awk -v start="func $name(" 'index($0, start) == 1 { found = 1 } found { print } found && /^}/ { done = 1; exit } END { if (!done) exit 1 }' $mac/LanDeskMac.swift
    done
} > "$out/Packets.swift"
{ echo 'import Foundation'; sed -n '/^struct HostVideoMetrics/,/^}/p;/^struct HostControlStatus/,/^}/p' $mac/CapturePolicy.swift; } > "$out/Metrics.swift"
swiftc -parse-as-library -module-cache-path "$out/modules" "$out/Packets.swift" $mac/SecureLink.swift $mac/FileExchange.swift $mac/RemoteAudio.swift "$out/Metrics.swift" tests/LinkPeer.swift -o "$out/peer"
mkdir "$out/work"
"$out/peer" "$out/work" > "$out/port" & peer=$!
disown
for _ in $(seq 50); do [ -s "$out/port" ] && break; sleep 0.1; done
mkdir "$out/cs"
docker run --rm --pull never -v "$PWD:/src:ro" -v "$out/cs:/out" mono:6.12 sh -c "
    csc -nologo -langversion:5 -warn:4 -out:/out/tests.exe /src/SecureLink.cs -r:System.Runtime.Serialization.dll -r:System.Drawing.dll /src/Reconnect.cs /src/FileExchange.cs /src/WinClipboard.cs /src/Sound.cs /src/VideoMetrics.cs /src/AppUpdate.cs /src/tests/*.cs &&
    mono /out/tests.exe host.docker.internal $(cat "$out/port")"
