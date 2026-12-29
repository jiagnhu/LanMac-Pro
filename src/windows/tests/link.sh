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
swiftc -parse-as-library -module-cache-path "$out/modules" "$out/Packets.swift" $mac/SecureLink.swift $mac/FileExchange.swift "$out/Metrics.swift" tests/LinkPeer.swift -o "$out/peer"
mkdir "$out/work"
"$out/peer" "$out/work" > "$out/port" & peer=$!
disown
for _ in $(seq 50); do [ -s "$out/port" ] && break; sleep 0.1; done
# The functions of Windows in these files are replaced by the ones in StandIn.cs.
mkdir "$out/cs"
{ echo 'using static StandIn;'; perl -0pe 's/\[DllImport\("(bcrypt|kernel32)\.dll"[^\]]*\]\s*private static extern [^;]*;//g; s/private struct BCRYPT_/internal struct BCRYPT_/' SecureLink.cs; } > "$out/cs/SecureLink.cs"
{ echo 'using static StandIn;'; perl -pe 's/\[DllImport[^\]]*\] private static extern uint RegisterClipboardFormat[^;]*;//' FileExchange.cs; } > "$out/cs/FileExchange.cs"
for v in 5.2.7 5.2.6; do echo "[assembly: System.Reflection.AssemblyInformationalVersion(\"$v\")] class P { static void Main() { } }" > "$out/cs/$v.txt"; done
refs="-r:System.Runtime.Serialization.dll -r:System.Drawing.dll -r:System.IO.Compression.dll -r:System.IO.Compression.FileSystem.dll"
docker run --rm --pull never -v "$PWD:/src:ro" -v "$out/cs:/cs:ro" mono:6.12 sh -c "
    csc -nologo -platform:x64 -resource:/src/WinUpdater.cs -out:/tmp/new.exe /cs/5.2.7.txt &&
    csc -nologo -platform:x64 -resource:/src/WinUpdater.cs -out:/tmp/other.exe /cs/5.2.6.txt &&
    csc -nologo -warn:4 -nowarn:CS1701 -out:/tmp/tests.exe $refs /cs/*.cs /src/VideoMetrics.cs /src/WinUpdater.cs /src/KnownDevices.cs /src/MeshIdentity.cs /src/tests/*.cs &&
    mono /tmp/tests.exe host.docker.internal $(cat "$out/port")"
