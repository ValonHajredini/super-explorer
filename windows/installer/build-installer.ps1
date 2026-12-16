<#
.SYNOPSIS
  Builds the release package of Super Explorer for Windows: a Release publish folder, a portable zip and — when Inno Setup 6 is
  installed — the per-user installer. Nothing is installed, registered or uploaded by this script.

.DESCRIPTION
  Output goes to windows\installer\out\:
    stage\                          the published Release app (no test seams), plus LICENSE.txt
    SuperExplorer-<version>-portable.zip
    SuperExplorer-<version>-setup.exe   (only when ISCC.exe is found: Inno Setup 6, https://jrsoftware.org/isinfo.php)

  Signing happens only when a certificate is supplied: SIGN_PFX (path to a .pfx) and SIGN_PFX_PASSWORD in the environment, or
  -SignPfx / -SignPassword. The certificate is never stored and never read from the repository. Without one the files are left
  UNSIGNED and verify-package.ps1 says so. A purchased code-signing certificate is the owner's decision; without one SmartScreen
  warns on every download.

.EXAMPLE
  .\installer\build-installer.ps1
  $env:SIGN_PFX = 'C:\keys\me.pfx'; $env:SIGN_PFX_PASSWORD = '...'; .\installer\build-installer.ps1
#>
param(
    [string]$SignPfx = $env:SIGN_PFX,
    [string]$SignPassword = $env:SIGN_PFX_PASSWORD,
    [string]$TimestampUrl = 'http://timestamp.digicert.com',
    # Where Inno Setup's compiler is, when it is not in a standard place.
    [string]$Iscc = $env:ISCC_PATH
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$windows = Split-Path $here -Parent
$repo = Split-Path $windows -Parent
$out = Join-Path $here 'out'
$stage = Join-Path $out 'stage'

$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue).Source
if (-not $dotnet) { $dotnet = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe' }
if (-not (Test-Path $dotnet)) { throw 'The .NET SDK was not found.' }

# one version: the repo's VERSION file; the build number is the commit count on HEAD (as build.ps1 and the Mac's stamp-version.sh)
$version = (Get-Content (Join-Path $repo 'VERSION') -Raw).Trim()
$build = 0
$shallow = & git -C $repo rev-parse --is-shallow-repository 2>$null
if ($LASTEXITCODE -eq 0 -and $shallow -eq 'false') {
    $count = & git -C $repo rev-list --count HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $count -match '^\d+$') { $build = [int]$count }
}
Write-Host "Super Explorer $version ($build)"

if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null

# Self-contained: the .NET runtime ships in the package, so a PC without .NET ("You must install or update .NET") runs it.
# Release: SETestSeams is false, so the E2E driver is not compiled in and every SE_* variable is ignored.
& $dotnet publish (Join-Path $windows 'SuperExplorer.App\SuperExplorer.App.csproj') -c Release -p:Platform=x64 `
    -p:SEBuildNumber=$build -p:SETestSeams=false -p:SelfContained=true -o $stage -v minimal
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed (exit code $LASTEXITCODE)." }
Get-ChildItem $stage -Recurse -Filter *.pdb | Remove-Item -Force
Copy-Item (Join-Path $repo 'LICENSE') (Join-Path $stage 'LICENSE.txt')

function Find-SignTool {
    $found = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($found) { return $found.Source }
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (Test-Path $kits) {
        Get-ChildItem $kits -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
}

$signing = $false
if ($SignPfx) {
    if (-not (Test-Path $SignPfx)) { throw "SIGN_PFX points to a file that does not exist: $SignPfx" }
    $signtool = Find-SignTool
    if (-not $signtool) { throw 'A certificate was given but signtool.exe was not found (Windows SDK).' }
    $signing = $true
}
function Invoke-Sign([string]$Path) {
    if (-not $signing) { return }
    & $signtool sign /fd SHA256 /f $SignPfx /p $SignPassword /tr $TimestampUrl /td SHA256 $Path
    if ($LASTEXITCODE -ne 0) { throw "signtool failed for $Path" }
}
if ($signing) {
    Get-ChildItem $stage -Recurse -Include SuperExplorer.exe, SuperExplorer.dll | ForEach-Object { Invoke-Sign $_.FullName }
} else {
    Write-Warning 'No certificate (SIGN_PFX): the files are UNSIGNED. Windows SmartScreen will warn on a download.'
}

# the portable zip (the same files the installer would put down)
$zip = Join-Path $out "SuperExplorer-$version-portable.zip"
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal
Write-Host "Portable package: $zip"

# the installer, when Inno Setup is there
if (-not $Iscc) {
    $candidates = @(
        (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source,
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
    ) | Where-Object { $_ -and (Test-Path $_) }
    $Iscc = $candidates | Select-Object -First 1
}
if (-not $Iscc) {
    Write-Warning ('Inno Setup 6 (ISCC.exe) was not found, so NO setup.exe was built. The staged app and the portable zip are in ' + $out +
        '. Install Inno Setup 6 (per user is fine: https://jrsoftware.org/isdl.php, check the download against the SHA-256 on that page) and run this script again.')
    return
}
& $Iscc "/DAppVersion=$version" "/DAppBuild=$build" "/DSourceDir=$stage" "/DOutputDir=$out" (Join-Path $here 'SuperExplorer.iss')
if ($LASTEXITCODE -ne 0) { throw "ISCC failed (exit code $LASTEXITCODE)." }
$setup = Join-Path $out "SuperExplorer-$version-setup.exe"
Invoke-Sign $setup
Write-Host "Installer: $setup"
