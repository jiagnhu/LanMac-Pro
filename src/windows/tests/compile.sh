#!/bin/bash
# Compiles the Windows app without Windows, limited to what csc.exe of .NET 4 understands.
# Needs Docker and the image mono:6.12. The result is only checked, not kept.
set -euo pipefail
cd "$(dirname "$0")/.."
docker run --rm --pull never --network none -v "$PWD:/src:ro" mono:6.12 \
    csc -nologo -langversion:5 -warn:4 -target:winexe -platform:x64 -nowarn:CS1701 \
    -r:System.Runtime.Serialization.dll -r:System.Drawing.dll -r:System.IO.Compression.dll -r:System.IO.Compression.FileSystem.dll \
    -out:/tmp/LanMacPro.exe '/src/*.cs'
echo "PASS the Windows app compiles"
