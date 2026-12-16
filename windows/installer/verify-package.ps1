<#
.SYNOPSIS
  Checks what build-installer.ps1 made (installer\out): the version equals VERSION, the contents are there, the release has no
  test seams, and the signature state is REPORTED (unsigned is a warning in the output, never hidden). Reads files only: it does
  not install, run or register anything. Exit code 0 = every check passed; unsigned does not fail it unless -RequireSigned.
#>
param(
    [string]$Out = (Join-Path $PSScriptRoot 'out'),
    [switch]$RequireSigned
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$failures = New-Object System.Collections.Generic.List[string]
function Check([string]$What, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host "  ok    $What" } else { Write-Host "  FAIL  $What $Detail"; $failures.Add($What) | Out-Null }
}

$version = (Get-Content (Join-Path $repo 'VERSION') -Raw).Trim()
$stage = Join-Path $Out 'stage'
Write-Host "Verifying $Out against VERSION $version"
Check 'the stage folder exists' (Test-Path $stage) $stage
if (-not (Test-Path $stage)) { exit 1 }

# contents
foreach ($name in 'SuperExplorer.exe', 'SuperExplorer.dll', 'SuperExplorer.Core.dll', 'SuperExplorer.Shell.dll', 'LICENSE.txt', 'Assets\SuperExplorer.ico') {
    Check "contains $name" (Test-Path (Join-Path $stage $name))
}
Check 'Windows App SDK runtime is shipped (self-contained)' ((Get-ChildItem $stage -Filter 'Microsoft.WindowsAppRuntime*.dll' -ErrorAction SilentlyContinue).Count -gt 0)
Check 'no test tooling is shipped' ((Get-ChildItem $stage -Recurse -Include 'SuperExplorer.E2E*', 'xunit*' -ErrorAction SilentlyContinue).Count -eq 0)

# version: the file version and the informational version of the app, and the exe's own resource
$exe = Join-Path $stage 'SuperExplorer.exe'
$dll = Join-Path $stage 'SuperExplorer.dll'
if (Test-Path $dll) {
    $info = (Get-Item $dll).VersionInfo
    Check "assembly product version starts with $version" ($info.ProductVersion -like "$version*") "(is $($info.ProductVersion))"
    Check "assembly file version starts with $version." ($info.FileVersion -like "$version.*") "(is $($info.FileVersion))"
}
if (Test-Path $exe) {
    $info = (Get-Item $exe).VersionInfo
    Check "SuperExplorer.exe file version starts with $version." ($info.FileVersion -like "$version.*") "(is $($info.FileVersion))"
}

# release: no test seams (the E2E driver is not compiled in; the assembly says it was built without)
if (Test-Path $dll) {
    $bytes = [System.IO.File]::ReadAllBytes($dll)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    Check 'no test driver inside the app (no E2EDriver type)' (-not $text.Contains('E2EDriver'))
    # the build stamps [AssemblyMetadata("SETestSeams", "false")]; its blob holds both strings, length-prefixed (read as bytes: the
    # assembly's own references are not next to this script, so it cannot be loaded for reflection)
    $latin = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes)
    $seams = if ($latin.Contains([string][char]11 + 'SETestSeams' + [string][char]5 + 'false')) { 'false' }
             elseif ($latin.Contains([string][char]11 + 'SETestSeams' + [string][char]4 + 'true')) { 'true' } else { '' }
    Check 'the assembly says SETestSeams=false' ($seams -eq 'false') "(says '$seams')"
}

# the portable zip
$zip = Join-Path $Out "SuperExplorer-$version-portable.zip"
Check "the portable zip for $version exists" (Test-Path $zip)
if (Test-Path $zip) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $names = $archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') }
        Check 'the zip holds SuperExplorer.exe and LICENSE.txt' (($names -contains 'SuperExplorer.exe') -and ($names -contains 'LICENSE.txt'))
    } finally { $archive.Dispose() }
}

# the installer (only when Inno Setup was there to build it)
$setup = Join-Path $Out "SuperExplorer-$version-setup.exe"
if (Test-Path $setup) {
    $info = (Get-Item $setup).VersionInfo
    Check "setup.exe version starts with $version." ($info.FileVersion -like "$version.*" -or $info.ProductVersion -like "$version*") "(is $($info.FileVersion))"
} else {
    Write-Host '  note  no setup.exe: Inno Setup was not available when the package was built (see build-installer.ps1)'
}

# the installer script says what the uninstaller must do
$script = Get-Content (Join-Path $PSScriptRoot 'SuperExplorer.iss') -Raw
Check 'the uninstaller runs --remove-folder-handler' ($script -match '--remove-folder-handler')
Check 'the right-click entry is removed on uninstall' ($script -match 'uninsdeletekey')
Check 'the installer is per user (no admin)' ($script -match 'PrivilegesRequired=lowest')

# signature: reported, never hidden
$signable = @($exe, $dll, $setup) | Where-Object { Test-Path $_ }
foreach ($file in $signable) {
    $signature = Get-AuthenticodeSignature $file
    $label = Split-Path $file -Leaf
    if ($signature.Status -eq 'Valid') {
        Write-Host "  signed   $label : $($signature.SignerCertificate.Subject)"
    } elseif ($signature.Status -eq 'NotSigned') {
        Write-Host "  UNSIGNED $label : not signed (SmartScreen will warn on a download)"
        if ($RequireSigned) { $failures.Add("$label is not signed") | Out-Null }
    } else {
        Write-Host "  SIGNATURE $label : $($signature.Status) $($signature.StatusMessage)"
        $failures.Add("$label signature $($signature.Status)") | Out-Null
    }
}

if ($failures.Count -gt 0) { Write-Host "`n$($failures.Count) check(s) failed."; exit 1 }
Write-Host "`nAll checks passed."
exit 0
