<#
.SYNOPSIS
    Build LanMac Pro for Windows (pure .NET 4.x csc.exe, zero Visual Studio required).
.PARAMETER BundleEasyTier
    Download official EasyTier v2.6.4 (if not cached in .\easytier\) and embed all 5 runtime files
    inside one single standalone dist\LanMacPro.exe (~13.5 MB).
.PARAMETER SkipOpus
    Skip embedding pure-C# Concentus 1.1.7 Opus codec (~125 KB gzipped). Decoding still works via
    Windows 10/11 built-in Microsoft Opus Audio Decoder MFT, while host Opus encoding requires Concentus.
.PARAMETER MeshConfig
    Optional path to a local mesh.conf file to embed as a build-time resource (defaults to .\mesh.conf if present).
#>
param(
    [switch]$BundleEasyTier,
    [switch]$SkipOpus,
    [string]$MeshConfig = ".\mesh.conf",
    [string]$EasyTierVersion = "v2.6.4"
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "Cannot find .NET Framework 64-bit csc.exe at $csc" }

New-Item -ItemType Directory -Force -Path "$root\dist" | Out-Null
$cscArgs = @(
    '/nologo', '/optimize+', '/warn:4', '/target:winexe', '/platform:x64',
    '/r:System.Drawing.dll',
    '/r:System.Runtime.Serialization.dll',
    '/r:System.IO.Compression.dll',
    '/r:System.IO.Compression.FileSystem.dll',
    "/win32icon:$root\assets\LanMac.ico"
)

# Embed pure-managed Concentus 1.1.7 Opus codec (RFC 6716 48kHz stereo encode/decode, loaded 100% in memory)
if (-not $SkipOpus) {
    $depsDir = Join-Path $root 'deps'
    $concDll = Join-Path $depsDir 'Concentus.dll'
    $expectedSha = 'B536A1E869D447147333864451C51CEAB4804957857DD97914751FBA32EBE0CC'
    if (-not (Test-Path $concDll)) {
        New-Item -ItemType Directory -Force -Path $depsDir | Out-Null
        $nupkgUrl = 'https://api.nuget.org/v3-flatcontainer/concentus/1.1.7/concentus.1.1.7.nupkg'
        $nupkgZip = Join-Path $root 'dist\concentus_117.zip'
        $tmpC = Join-Path $root 'dist\_conc_tmp'
        Write-Host "Downloading Concentus 1.1.7 (BSD-3-Clause pure C# Opus codec)..."
        Invoke-WebRequest -Uri $nupkgUrl -OutFile $nupkgZip -UseBasicParsing
        if (Test-Path $tmpC) { Remove-Item -Recurse -Force $tmpC }
        Expand-Archive -Path $nupkgZip -DestinationPath $tmpC -Force
        $found = Get-ChildItem -Path $tmpC -Recurse -Filter 'Concentus.dll' | Where-Object { $_.FullName -match 'portable-net45' } | Select-Object -First 1
        if (-not $found) { throw "Concentus.dll (net45) not found in package" }
        Copy-Item -Force $found.FullName $concDll
        Remove-Item -Recurse -Force $tmpC, $nupkgZip
    }
    $actualSha = (Get-FileHash $concDll -Algorithm SHA256).Hash
    if ($actualSha -ne $expectedSha) {
        throw "Concentus.dll SHA-256 mismatch! Expected $expectedSha, got $actualSha"
    }
    $concGz = Join-Path $root 'dist\concentus_bundle.gz'
    $fs = [System.IO.File]::Create($concGz)
    try {
        $gz = New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionLevel]::Optimal)
        try {
            $raw = [System.IO.File]::ReadAllBytes($concDll)
            $gz.Write($raw, 0, $raw.Length)
        } finally { $gz.Dispose() }
    } finally { $fs.Dispose() }
    $cscArgs += "/resource:$concGz,LanMac.concentus"
}

if ($BundleEasyTier) {
    $etDir = Join-Path $root 'easytier'
    $reqFiles = @('easytier-core.exe', 'easytier-cli.exe', 'Packet.dll', 'wintun.dll', 'WinDivert64.sys')
    $missing = $reqFiles | Where-Object { -not (Test-Path (Join-Path $etDir $_)) }
    if ($missing.Count -gt 0) {
        New-Item -ItemType Directory -Force -Path $etDir | Out-Null
        $zipUrl = "https://github.com/EasyTier/EasyTier/releases/download/$EasyTierVersion/easytier-windows-x86_64-$EasyTierVersion.zip"
        $zipPath = Join-Path $root 'dist\easytier_win.zip'
        Write-Host "Downloading EasyTier $EasyTierVersion..."
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing
        $tmpEx = Join-Path $root 'dist\_et_tmp'
        if (Test-Path $tmpEx) { Remove-Item -Recurse -Force $tmpEx }
        Expand-Archive -Path $zipPath -DestinationPath $tmpEx -Force
        foreach ($f in $reqFiles) {
            $found = Get-ChildItem -Path $tmpEx -Recurse -Filter $f | Select-Object -First 1
            if (-not $found) { throw "Required EasyTier file $f not found in archive" }
            Copy-Item -Force $found.FullName (Join-Path $etDir $f)
        }
        Remove-Item -Recurse -Force $tmpEx, $zipPath
    }

    $bundlePath = Join-Path $root 'dist\easytier_bundle.gz'
    Write-Host "Packing embedded EasyTier bundle..."
    $fs = [System.IO.File]::Create($bundlePath)
    try {
        $gz = New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionLevel]::Optimal)
        try {
            $bw = New-Object System.IO.BinaryWriter($gz, [System.Text.Encoding]::UTF8)
            $bw.Write([int]$reqFiles.Count)
            foreach ($f in $reqFiles) {
                $nb = [System.Text.Encoding]::UTF8.GetBytes($f)
                $db = [System.IO.File]::ReadAllBytes((Join-Path $etDir $f))
                $bw.Write([int]$nb.Length); $bw.Write($nb)
                $bw.Write([int]$db.Length); $bw.Write($db)
            }
            $bw.Flush()
        } finally { $gz.Dispose() }
    } finally { $fs.Dispose() }
    $cscArgs += "/resource:$bundlePath,LanMac.easytier"

    # Shown by the menu item for licenses
    $licensePath = Join-Path $root 'dist\licenses.txt'
    $texts = @('EasyTier.txt', 'LGPL-3.0.txt', 'GPL-3.0.txt', 'Concentus.txt') | ForEach-Object { [System.IO.File]::ReadAllText((Join-Path $root "licenses\$_"), [System.Text.Encoding]::UTF8) }
    [System.IO.File]::WriteAllText($licensePath, (($texts -join "`n`n----------------------------------------`n`n") -replace "`r?`n", "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    $cscArgs += "/resource:$licensePath,LanMac.license"
}

if (-not [string]::IsNullOrWhiteSpace($MeshConfig) -and (Test-Path $MeshConfig)) {
    $resolvedMesh = (Resolve-Path $MeshConfig).Path
    Write-Host "Embedding local mesh config: $resolvedMesh"
    $cscArgs += "/resource:$resolvedMesh,LanMac.mesh"
}

$appVer = '5.2.10'
$secText = Get-Content -Raw -Path "$root\src\windows\SecureLink.cs"
if ($secText -match 'AppVersion\s*=\s*"([^"]+)"') { $appVer = $Matches[1] }

$outExe = Join-Path $root 'dist\LanMacPro.exe'
$cscArgs += @(
    "/out:$outExe",
    "$root\src\windows\LanMacClient.cs",
    "$root\src\windows\WinHostEngine.cs",
    "$root\src\windows\SecureLink.cs",
    "$root\src\windows\KnownDevices.cs",
    "$root\src\windows\MeshIdentity.cs",
    "$root\src\windows\FileExchange.cs",
    "$root\src\windows\RemoteAudio.cs",
    "$root\src\windows\PrivacyShield.cs",
    "$root\src\windows\WinUpdater.cs",
    "$root\src\windows\Features.cs",
    "$root\src\windows\VideoMetrics.cs"
)

Write-Host "Compiling LanMacPro.exe (v$appVer)..."
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Compilation failed with exit code $LASTEXITCODE" }
Write-Host ("SUCCESS! Built {0} ({1:N2} MB)" -f $outExe, ((Get-Item $outExe).Length / 1MB))
