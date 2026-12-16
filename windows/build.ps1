<#
.SYNOPSIS
  Build, test and run Super Explorer for Windows (the Mac repo's `make build / test / run / e2e`).

.EXAMPLE
  .\build.ps1 build            # debug build of the whole solution
  .\build.ps1 test             # unit tests (Core, Shell) - no app is started
  .\build.ps1 run              # build, then start the app
  .\build.ps1 e2e              # build, then the tests that drive the built app
  .\build.ps1 build -Configuration Release
  .\build.ps1 clean
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('build', 'test', 'run', 'e2e', 'clean')]
    [string]$Target = 'build',
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug',
    # Passed on to `dotnet test` as --filter (one test: -Filter "FullyQualifiedName~W02").
    [string]$Filter = ''
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$solution = Join-Path $root 'SuperExplorer.sln'

# dotnet: from PATH, else the default install folder (a fresh SDK install is not on PATH of shells that were already open).
$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue).Source
if (-not $dotnet) { $dotnet = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe' }
if (-not (Test-Path $dotnet)) { throw "The .NET SDK was not found. Install .NET SDK 9 (see windows\README.md)." }

# The build number is the commit count on HEAD, as on the Mac (scripts/stamp-version.sh). No git / a shallow clone = 0.
$buildNumber = 0
try {
    $shallow = (& git -C $root rev-parse --is-shallow-repository 2>$null)
    if ($LASTEXITCODE -eq 0 -and $shallow -eq 'false') {
        $count = (& git -C $root rev-list --count HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and $count -match '^\d+$') { $buildNumber = [int]$count }
    }
} catch { $buildNumber = 0 }
$global:LASTEXITCODE = 0

$common = @('-c', $Configuration, '-nologo', "-p:SEBuildNumber=$buildNumber")

function Invoke-Dotnet {
    param([string[]]$Arguments)
    & $dotnet @Arguments
    if ($LASTEXITCODE -ne 0) { throw "dotnet $($Arguments[0]) failed (exit code $LASTEXITCODE)." }
}

function Invoke-Build { Invoke-Dotnet (@('build', $solution, '-v', 'minimal') + $common) }

function Invoke-Tests {
    param([string[]]$Projects)
    foreach ($project in $Projects) {
        $arguments = @('test', (Join-Path $root "$project\$project.csproj"), '--no-build') + $common
        if ($Filter) { $arguments += @('--filter', $Filter) }
        Invoke-Dotnet $arguments
    }
}

function Get-AppPath {
    $exe = Join-Path $root "SuperExplorer.App\bin\x64\$Configuration\net9.0-windows10.0.19041.0\win-x64\SuperExplorer.exe"
    if (-not (Test-Path $exe)) { throw "The app was not built: $exe" }
    $exe
}

switch ($Target) {
    'build' { Invoke-Build }
    'test' {
        Invoke-Build
        Invoke-Tests (Get-ChildItem $root -Directory -Filter '*.Tests' | Where-Object Name -ne 'SuperExplorer.E2E.Tests' | ForEach-Object Name)
    }
    'run' {
        Invoke-Build
        $app = Start-Process -FilePath (Get-AppPath) -PassThru
        Write-Host "Super Explorer is running (process id $($app.Id))."
    }
    'e2e' {
        # a release build has no test seams; the one the tests drive gets them
        $common += '-p:SETestSeams=true'
        Invoke-Build
        $env:SE_APP_PATH = Get-AppPath
        Invoke-Tests @('SuperExplorer.E2E.Tests')
    }
    'clean' {
        Get-ChildItem $root -Directory | ForEach-Object {
            foreach ($name in 'bin', 'obj') {
                $path = Join-Path $_.FullName $name
                if (Test-Path $path) { Remove-Item $path -Recurse -Force }
            }
        }
    }
}
