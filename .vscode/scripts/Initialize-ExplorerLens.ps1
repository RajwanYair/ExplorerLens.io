#Requires -Version 7.0
# .vscode/scripts/Initialize-ExplorerLens.ps1
# ExplorerLens.io workspace init — fast, self-contained, idempotent.
#
# Parameters:
#   -WorkspaceRoot <path>    Project root (auto-detected from script location if omitted)
#   -LoadMsvcEnv             Also import vcvars64 into this session (Developer PowerShell)
#   -SkipWorkspaceBootstrap  Set env vars only; skip helper functions (automation profile)
#
# Performance budget: <200 ms for the default (no -LoadMsvcEnv) path.
# vcvars64 adds ~1-2 s and is intentionally deferred behind -LoadMsvcEnv.

param(
    [string]$WorkspaceRoot,
    [switch]$LoadMsvcEnv,
    [switch]$SkipWorkspaceBootstrap
)

# ── Idempotency guard ──────────────────────────────────────────────────────
# Already bootstrapped? Only allow -LoadMsvcEnv to pass through so you can
# load MSVC env into a pre-bootstrapped session without re-defining functions.
if ($env:EXPLORERLENS_ENV_LOADED -eq '1' -and -not $LoadMsvcEnv) { return }

# ── Resolve workspace root ─────────────────────────────────────────────────
# This script lives at <root>\.vscode\scripts\ — walk up two levels.
$global:ELRoot = if ($WorkspaceRoot -and (Test-Path $WorkspaceRoot -PathType Container)) {
    $WorkspaceRoot
} else {
    Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
}

Set-Location -LiteralPath $global:ELRoot

# Keep shared build tools machine-scoped even when the host account has user tools installed.
$machinePathEntries = @(
    [Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';' |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.TrimEnd('\') }
)
$userToolPaths = @(
    "$env:USERPROFILE\scoop\shims",
    "$env:USERPROFILE\.dotnet\tools"
)
$env:PATH = @(
    $machinePathEntries
    ($env:PATH -split ';' | Where-Object {
        $entry = $_.TrimEnd('\')
        -not [string]::IsNullOrWhiteSpace($entry) -and $userToolPaths -notcontains $entry
    })
) | Select-Object -Unique | Join-String -Separator ';'

# ── Corporate proxy (one-time, non-blocking) ──────────────────────────────
if (-not $env:HTTPS_PROXY) {
    try {
        $sysProxy = [System.Net.WebRequest]::GetSystemWebProxy()
        $testUri  = [Uri]'https://api.github.com'
        if (-not $sysProxy.IsBypassed($testUri)) {
            $proxyUri = $sysProxy.GetProxy($testUri).ToString()
            # Avoid setting when the proxy returns the original URI (no proxy configured)
            if ($proxyUri -notmatch '^https://api\.github\.com') {
                $env:HTTP_PROXY  = $proxyUri
                $env:HTTPS_PROXY = $proxyUri
            }
        }
    } catch { <# Non-fatal — silently skip on restricted environments #> }
}

# ── vcpkg root (machine-wide only) ─────────────────────────────────────────
$machineVcpkgRoot = [Environment]::GetEnvironmentVariable('VCPKG_ROOT', 'Machine')
$env:VCPKG_ROOT = $null
foreach ($p in @(
    $machineVcpkgRoot,
    'C:\ProgramData\vcpkg',
    'C:\Program Files\vcpkg',
    'C:\vcpkg'
) | Where-Object { $_ }) {
    if (Test-Path -LiteralPath (Join-Path $p 'vcpkg.exe') -PathType Leaf) {
        $env:VCPKG_ROOT = $p
        break
    }
}
if (-not $env:VCPKG_ROOT) {
    Write-Warning '[EL] Machine-wide vcpkg not found. Configure VCPKG_ROOT at machine scope before using vcpkg presets.'
}

# ── MSVC environment (opt-in: -LoadMsvcEnv) ───────────────────────────────
# Sourcing vcvars64 takes ~1-2 s — never done automatically on terminal open.
if ($LoadMsvcEnv -and $env:MSVC_ENV_LOADED -ne '1') {
    # Locate vswhere — the authoritative VS discovery tool
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere)) {
        $vswhere = "${env:ProgramFiles}\Microsoft Visual Studio\Installer\vswhere.exe"
    }

    if (Test-Path -LiteralPath $vswhere) {
        # -products * matches BuildTools and Community/Professional/Enterprise
        $vsPath = & $vswhere -latest -products '*' -version '[18.0,19.0)' `
            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        $vcvars = "$vsPath\VC\Auxiliary\Build\vcvars64.bat"
        $toolset = Get-ChildItem -LiteralPath (Join-Path $vsPath 'VC\Tools\MSVC') -Directory -ErrorAction SilentlyContinue |
            Where-Object Name -Match '^14\.5\d\.' |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'atlmfc\include\atlbase.h') -PathType Leaf } |
            Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1

        if ($toolset -and (Test-Path -LiteralPath $vcvars)) {
            # Import all env vars set by vcvars64.bat into this PowerShell process
            $envDump = cmd /c "`"$vcvars`" -vcvars_ver=$($toolset.Name) >nul 2>&1 && set" 2>$null
            foreach ($line in $envDump) {
                if ($line -match '^([^=]+)=(.*)$') {
                    [System.Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
                }
            }
            $env:MSVC_ENV_LOADED = '1'
            Write-Host "[EL] MSVC $($toolset.Name) with ATL loaded from: $vsPath" -ForegroundColor DarkGray
        } else {
            Write-Warning "[EL] ATL-capable MSVC v145 or vcvars64.bat not found — expected at: $vcvars"
        }
    } else {
        Write-Warning "[EL] vswhere.exe not found — install Visual Studio Build Tools"
    }
}

if ($SkipWorkspaceBootstrap) { return }

# ── Helper functions ───────────────────────────────────────────────────────
# All functions reference $global:ELRoot so they work correctly after the
# init script exits and its local scope is gone.

function global:Invoke-ELBuild {
    & "$global:ELRoot\build-scripts\Build-MSVC.ps1" @args
}
function global:Invoke-ELCleanBuild {
    & "$global:ELRoot\build-scripts\Build-MSVC.ps1" -Clean @args
}
function global:Invoke-ELTest {
    & "$global:ELRoot\build-scripts\Build-MSVC.ps1" -Clean -Test @args
}
function global:Invoke-ELPackage {
    & "$global:ELRoot\build-scripts\Build-All-And-Package.ps1" @args
}
function global:Invoke-ELStatus {
    & "$global:ELRoot\build-scripts\Check-Build-Status.ps1"
}
function global:Invoke-ELBumpVersion {
    & "$global:ELRoot\build-scripts\Bump-Version.ps1" @args
}

# Short prefix aliases — use el- to avoid collisions with system commands
Set-Alias -Name el-build   -Value Invoke-ELBuild        -Scope Global -Force
Set-Alias -Name el-clean   -Value Invoke-ELCleanBuild   -Scope Global -Force
Set-Alias -Name el-test    -Value Invoke-ELTest          -Scope Global -Force
Set-Alias -Name el-pkg     -Value Invoke-ELPackage       -Scope Global -Force
Set-Alias -Name el-status  -Value Invoke-ELStatus        -Scope Global -Force
Set-Alias -Name el-bump    -Value Invoke-ELBumpVersion   -Scope Global -Force

# ── cmake --preset tab completion ──────────────────────────────────────────
Register-ArgumentCompleter -CommandName cmake -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    $presets = @('default-release', 'default-debug', 'vcpkg-release', 'vcpkg-debug', 'vs2026')
    if ($commandAst.ToString() -match '--preset') {
        $presets | Where-Object { $_ -like "$wordToComplete*" } |
            ForEach-Object {
                [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
            }
    }
}

# ── Mark as loaded ─────────────────────────────────────────────────────────
$env:EXPLORERLENS_ENV_LOADED = '1'

$projectVersion = (Get-Content -LiteralPath (Join-Path $global:ELRoot 'VERSION') -Raw).Trim()
Write-Host "[EL] ExplorerLens $projectVersion  el-build · el-clean · el-test · el-pkg · el-status · el-bump" -ForegroundColor DarkCyan
