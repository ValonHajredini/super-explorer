<#
.SYNOPSIS
  Copies the winget manifest set to installer\out\winget and fills in the version, the installer's SHA-256 and its public URL.
  Does NOT submit or upload anything: submitting to microsoft/winget-pkgs is the owner's separate, confirmed step.
#>
param(
    [Parameter(Mandatory)][string]$InstallerPath,
    [Parameter(Mandatory)][string]$InstallerUrl
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$version = (Get-Content (Join-Path $repo 'VERSION') -Raw).Trim()
$hash = (Get-FileHash $InstallerPath -Algorithm SHA256).Hash.ToUpperInvariant()
$target = Join-Path $PSScriptRoot 'out\winget'
New-Item -ItemType Directory -Force -Path $target | Out-Null
foreach ($file in Get-ChildItem (Join-Path $PSScriptRoot 'winget') -Filter *.yaml) {
    $text = Get-Content $file.FullName -Raw
    $text = $text -replace '(?m)^PackageVersion: .*$', "PackageVersion: $version"
    $text = $text -replace '(?m)^(\s*InstallerUrl: ).*$', "`${1}$InstallerUrl"
    $text = $text -replace '(?m)^(\s*InstallerSha256: ).*$', "`${1}$hash"
    Set-Content -Path (Join-Path $target $file.Name) -Value $text -NoNewline
}
Write-Host "Manifests for $version written to $target. Validate with: winget validate $target (nothing was submitted)."
