<#
.SYNOPSIS
    Build LanMac Pro for Windows (pure .NET 4.x csc.exe, zero Visual Studio required).
.PARAMETER BundleEasyTier
    Download official EasyTier v2.6.4 (if not cached in .\easytier\) and embed all 5 runtime files
    inside one single standalone dist\LanMacPro.exe (~13.4 MB).
.PARAMETER Release
    Path to a text file with release notes. Also writes the two files that belong to a GitHub release into dist\:
    LanMac-Pro-<version>-windows-x64.exe and latest-windows.json, which the app reads to find updates.
    The version is set in src\windows\AppUpdate.cs and must match the tag, such as v5.0.3.
    Every later release needs both files too: the app only looks at the latest one.
.PARAMETER MeshConfig
    Optional path to a local mesh.conf file to embed as a build-time resource (defaults to .\mesh.conf if present).
#>
param(
    [switch]$BundleEasyTier,
    [string]$MeshConfig = ".\mesh.conf",
    [string]$Release = "",
    [string]$EasyTierVersion = "v2.6.4"
)

$ErrorActionPreference = 'Stop'
if ($Release) {
    $notes = [System.IO.File]::ReadAllText((Resolve-Path $Release).Path, [System.Text.Encoding]::UTF8).Trim()
    $BundleEasyTier = $true
}
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "Cannot find .NET Framework 64-bit csc.exe at $csc" }

New-Item -ItemType Directory -Force -Path "$root\dist" | Out-Null
$cscArgs = @(
    '/nologo', '/optimize+', '/warn:4', '/target:winexe', '/platform:x64',
    "/win32icon:$root\assets\LanMac.ico",
    '/reference:System.Runtime.Serialization.dll', '/reference:System.Drawing.dll'
)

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

    $licensePath = Join-Path $root 'dist\licenses.txt'
    $texts = @('EasyTier.txt', 'LGPL-3.0.txt', 'GPL-3.0.txt') | ForEach-Object { [System.IO.File]::ReadAllText((Join-Path $root "licenses\$_"), [System.Text.Encoding]::UTF8) }
    [System.IO.File]::WriteAllText($licensePath, (($texts -join "`n`n----------------------------------------`n`n") -replace "`r?`n", "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    $cscArgs += "/resource:$licensePath,LanMac.license"
}

# A published app must not contain a private network.
if (-not $Release -and (Test-Path $MeshConfig)) {
    $resolvedMesh = (Resolve-Path $MeshConfig).Path
    Write-Host "Embedding local mesh config: $resolvedMesh"
    $cscArgs += "/resource:$resolvedMesh,LanMac.mesh"
}

$outExe = Join-Path $root 'dist\LanMacPro.exe'
$cscArgs += @(
    "/out:$outExe",
    "$root\src\windows\LanMacClient.cs",
    "$root\src\windows\WinHostEngine.cs",
    "$root\src\windows\SecureLink.cs",
    "$root\src\windows\Reconnect.cs",
    "$root\src\windows\FileExchange.cs",
    "$root\src\windows\WinClipboard.cs",
    "$root\src\windows\Sharing.cs",
    "$root\src\windows\Sound.cs",
    "$root\src\windows\VideoMetrics.cs",
    "$root\src\windows\Features.cs",
    "$root\src\windows\AppUpdate.cs"
)

Write-Host "Compiling LanMacPro.exe..."
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Compilation failed with exit code $LASTEXITCODE" }
Write-Host ("SUCCESS! Built {0} ({1:N2} MB)" -f $outExe, ((Get-Item $outExe).Length / 1MB))

if ($Release) {
    $version = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($outExe).FileVersion -replace '^(\d+\.\d+\.\d+)\.0$', '$1'
    $name = "LanMac-Pro-$version-windows-x64.exe"
    $package = Join-Path $root "dist\$name"
    Copy-Item -Force $outExe $package
    $feed = [ordered]@{
        version = $version
        notes = $notes
        x64 = [ordered]@{
            url = "https://github.com/jiagnhu/LanMac-Pro/releases/download/v$version/$name"
            size = (Get-Item $package).Length
            sha256 = (Get-FileHash -Algorithm SHA256 $package).Hash.ToLowerInvariant()
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $root 'dist\latest-windows.json'), ($feed | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Add dist\$name and dist\latest-windows.json to the GitHub release v$version."
}
