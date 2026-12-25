<#
.SYNOPSIS
    Package (and optionally publish) a secret-free Windows x64 GitHub Release for LanMac Pro.
    Generates dist\LanMac-Pro-<ver>-win-x64.zip and dist\latest-win.json for in-app auto-updates.
.EXAMPLE
    .\release_win.ps1 -NotesFile .\notes.md
    .\release_win.ps1 -NotesFile .\notes.md -Publish
#>
param(
    [string]$NotesFile = "",
    [switch]$Publish,
    [string]$EasyTierVersion = "v2.6.4"
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# 1. Read authoritative version from SecureLink.cs
$secPath = Join-Path $root 'src\windows\SecureLink.cs'
$secText = Get-Content -Raw -Encoding UTF8 -Path $secPath
if ($secText -notmatch 'AppVersion\s*=\s*"([^"]+)"') {
    throw "Could not parse LanProto.AppVersion from $secPath"
}
$version = $Matches[1]

# 2. Read release notes
$notesText = ""
if (-not [string]::IsNullOrWhiteSpace($NotesFile)) {
    if (-not (Test-Path -LiteralPath $NotesFile)) {
        throw "Release notes file not found: $NotesFile"
    }
    $notesText = (Get-Content -Raw -Encoding UTF8 -Path $NotesFile).Trim()
}

# 3. Verify required license files
$licFiles = @('EasyTier.txt', 'LGPL-3.0.txt', 'GPL-3.0.txt', 'Concentus.txt')
foreach ($lf in $licFiles) {
    $lp = Join-Path $root ("licenses\" + $lf)
    if (-not (Test-Path -LiteralPath $lp) -or (Get-Item -LiteralPath $lp).Length -eq 0) {
        throw "Missing required license file: $lp"
    }
}
$etLicText = Get-Content -Raw -Encoding UTF8 -Path (Join-Path $root 'licenses\EasyTier.txt')
if ($etLicText -notmatch [Regex]::Escape($EasyTierVersion)) {
    throw "licenses\EasyTier.txt does not mention $EasyTierVersion"
}

# 4. Build guaranteed secret-free standalone EXE (BundleEasyTier + Concentus, explicitly NO MeshConfig)
Write-Host "Building secret-free release binary LanMacPro.exe v$version..."
& "$root\build_windows.ps1" -BundleEasyTier -MeshConfig "" -EasyTierVersion $EasyTierVersion

$exePath = Join-Path $root 'dist\LanMacPro.exe'
if (-not (Test-Path -LiteralPath $exePath)) { throw "Expected build output not found: $exePath" }

# 5. Verify PE ProductVersion & embedded manifest resources (MUST NOT contain LanMac.mesh!)
$fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($exePath)
$prodVer = ($fvi.ProductVersion -replace '\+.*$', '').Trim()
if ($prodVer -ne $version) {
    throw "Built EXE ProductVersion ($prodVer) does not match SecureLink.cs AppVersion ($version)"
}

$asm = [System.Reflection.Assembly]::Load([System.IO.File]::ReadAllBytes($exePath))
$resNames = $asm.GetManifestResourceNames()
if ($resNames -contains 'LanMac.mesh') {
    throw "SECURITY ABORT: dist\LanMacPro.exe contains embedded LanMac.mesh private credentials!"
}
if ($resNames -notcontains 'LanMac.easytier') {
    throw "dist\LanMacPro.exe is missing embedded LanMac.easytier runtime!"
}
if ($resNames -notcontains 'LanMac.concentus') {
    throw "dist\LanMacPro.exe is missing embedded LanMac.concentus Opus codec!"
}

# 6. Package dist\LanMac-Pro-<version>-win-x64.zip with clean forward-slash entries
$zipName = "LanMac-Pro-$version-win-x64.zip"
$zipPath = Join-Path $root ("dist\" + $zipName)
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

$zipStream = [System.IO.File]::Create($zipPath)
try {
    $archive = New-Object System.IO.Compression.ZipArchive($zipStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
    try {
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $exePath, 'LanMacPro.exe', [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
        foreach ($lf in $licFiles) {
            $lp = Join-Path $root ("licenses\" + $lf)
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $lp, ("licenses/" + $lf), [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    } finally { $archive.Dispose() }
} finally { $zipStream.Dispose() }

# Verify archive integrity
$checkArch = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $exeEntry = $checkArch.GetEntry('LanMacPro.exe')
    if ($null -eq $exeEntry -or $exeEntry.Length -ne (Get-Item -LiteralPath $exePath).Length) {
        throw "Zip verification failed for $zipPath"
    }
} finally { $checkArch.Dispose() }

# 7. Write dist\latest-win.json (UTF-8 without BOM, matching latest-mac.json schema)
$zipBytes = (Get-Item -LiteralPath $zipPath).Length
$zipSha = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$downloadUrl = "https://github.com/jiagnhu/LanMac-Pro/releases/download/v$version/$zipName"

$feedObj = [ordered]@{
    version       = $version
    notes         = $notesText
    minimumSystem = "10.0.17763"
    files         = [ordered]@{
        x64 = [ordered]@{
            url    = $downloadUrl
            size   = [long]$zipBytes
            sha256 = $zipSha
        }
    }
}
$feedJson = ($feedObj | ConvertTo-Json -Compress -Depth 5) + "`n"
$feedPath = Join-Path $root 'dist\latest-win.json'
[System.IO.File]::WriteAllText($feedPath, $feedJson, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ("Packaged {0} ({1:N2} MB, sha256={2})" -f $zipPath, ($zipBytes / 1MB), $zipSha)
Write-Host ("Feed:     {0}" -f $feedPath)

if (-not $Publish) { exit 0 }

# 8. Publish to GitHub Release v<version> (uploads alongside Mac assets if tag already exists)
$dirty = & git status --porcelain
if ($dirty) { throw "Commit your changes first. A release must match a clean git commit." }
$commit = (& git rev-parse HEAD).Trim()
& git -c http.sslBackend=schannel fetch -q origin
& git merge-base --is-ancestor $commit origin/main
if ($LASTEXITCODE -ne 0) { throw "Push commit $commit to origin/main before publishing a release." }

$tag = "v$version"
$prevErrPref = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& gh release view $tag *> $null
$releaseExists = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $prevErrPref

if ($releaseExists) {
    Write-Host "Release $tag already exists; uploading Windows assets with --clobber..."
    & gh release upload $tag $zipPath $feedPath --clobber
    if ($LASTEXITCODE -ne 0) { throw "gh release upload failed with exit code $LASTEXITCODE" }
} else {
    if ([string]::IsNullOrWhiteSpace($NotesFile) -or -not (Test-Path -LiteralPath $NotesFile)) {
        throw "Release $tag does not exist yet. Provide -NotesFile <path> to create it."
    }
    Write-Host "Creating GitHub Release $tag..."
    & gh release create $tag $zipPath $feedPath --target $commit --title "LanMac Pro $version" --notes-file $NotesFile
    if ($LASTEXITCODE -ne 0) { throw "gh release create failed with exit code $LASTEXITCODE" }
}
Write-Host "Published Windows release assets for $tag!"
$assets = & gh release view $tag --json assets --jq ".assets[].name"
if ($assets -notcontains 'latest-mac.json') {
    Write-Warning "Next, run release_mac.sh for $version. Until then, Macs find no updates: apps only look at the latest release."
}
