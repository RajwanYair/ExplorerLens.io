<#
.SYNOPSIS
    Dev container post-create validation script for ExplorerLens.

.DESCRIPTION
    Runs after the dev container is created to:
    1. Validate all required build tools are available
    2. Configure git hooks
    3. Run a cmake configure-only dry-run to verify the toolchain
    4. Print actionable fix instructions for any missing components

    ROADMAP reference: §13.1 dev container clone-to-build test

.NOTES
    Called by devcontainer.json postCreateCommand.
    Must be PowerShell-compatible (pwsh 7+).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Banner {
    param([string]$Text)
    $line = "=" * 60
    Write-Host "" -ForegroundColor White
    Write-Host $line -ForegroundColor DarkCyan
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host $line -ForegroundColor DarkCyan
    Write-Host "" -ForegroundColor White
}

function Write-Step {
    param([string]$Number, [string]$Text)
    Write-Host "[$Number] $Text" -ForegroundColor Yellow
}

function Write-OK {
    param([string]$Text)
    Write-Host "  OK  $Text" -ForegroundColor Green
}

function Write-Fail {
    param([string]$Text, [string]$Fix = "")
    Write-Host "  FAIL  $Text" -ForegroundColor Red
    if ($Fix) {
        Write-Host "       Fix: $Fix" -ForegroundColor DarkYellow
    }
}

Write-Banner "ExplorerLens Dev Container — Post-Create Validation"
Write-Host "  Version: $(Get-Content VERSION -ErrorAction SilentlyContinue)" -ForegroundColor White
Write-Host "  Date:    $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss UTC' -AsUTC)" -ForegroundColor White
Write-Host ""

$allOk = $true

# ─────────────────────────────────────────────────────────────────
# Step 1 — Validate required build tools
# ─────────────────────────────────────────────────────────────────
Write-Step "1/4" "Validating required build tools"

$requiredTools = @(
    @{ Name = "cmake";   Fix = "Install machine-wide with Scoop: scoop install cmake --global (winget fallback: Kitware.CMake)" },
    @{ Name = "ninja";   Fix = "Install machine-wide with Scoop: scoop install ninja --global (winget fallback: Ninja-build.Ninja)" },
    @{ Name = "ctest";   Fix = "Comes with cmake — re-install cmake if missing" },
    @{ Name = "pwsh";    Fix = "Install machine-wide with Scoop: scoop install pwsh --global" }
)

$optionalTools = @(
    @{ Name = "cl";      Fix = "Install VS 2026 BuildTools machine-wide with Microsoft.VisualStudio.Workload.VCTools and Microsoft.VisualStudio.Component.VC.Tools.x86.x64" },
    @{ Name = "link";    Fix = "Part of the machine-wide MSVC v145 toolset" },
    @{ Name = "nasm";    Fix = "Install machine-wide with Scoop: scoop install nasm --global (needed for libAV1/libjpeg-turbo)" },
    @{ Name = "7z";      Fix = "Install machine-wide with Scoop: scoop install 7zip --global (needed for extracting external libraries)" },
    @{ Name = "git";     Fix = "Install machine-wide with Scoop: scoop install git --global" }
)

foreach ($tool in $requiredTools) {
    if (Get-Command $tool.Name -ErrorAction SilentlyContinue) {
        $ver = & $tool.Name --version 2>$null | Select-Object -First 1
        Write-OK "$($tool.Name)  $ver"
    } else {
        Write-Fail "$($tool.Name) — NOT FOUND" $tool.Fix
        $allOk = $false
    }
}

Write-Host ""
Write-Host "  Optional tools:" -ForegroundColor DarkGray
foreach ($tool in $optionalTools) {
    if (Get-Command $tool.Name -ErrorAction SilentlyContinue) {
        Write-OK "$($tool.Name)  (available)"
    } else {
        Write-Host "  WARN  $($tool.Name) — not found (not required for configure-only run)" -ForegroundColor DarkYellow
        Write-Host "        Fix: $($tool.Fix)" -ForegroundColor DarkGray
    }
}

# ─────────────────────────────────────────────────────────────────
# Step 2 — Configure git hooks
# ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Step "2/4" "Configuring git hooks"

if (Test-Path ".githooks") {
    git config core.hooksPath .githooks 2>&1 | Out-Null
    Write-OK "git hooks configured from .githooks/"
} else {
    Write-Host "  INFO  .githooks/ not present — skipping" -ForegroundColor DarkGray
}

# ─────────────────────────────────────────────────────────────────
# Step 3 — CMake configure-only dry-run (no build)
# ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Step "3/4" "CMake configure-only validation"

if (-not (Get-Command cmake -ErrorAction SilentlyContinue)) {
    Write-Host "  SKIP  cmake not available — skipping configure test" -ForegroundColor DarkYellow
} else {
    try {
        # Use the default-release preset if available; fall back to manual configure
        $presets = cmake --list-presets 2>$null
        $hasPreset = $presets -match "default-release"

        if ($hasPreset) {
            Write-Host "  Using cmake preset: default-release" -ForegroundColor DarkGray
            $result = cmake --preset default-release --log-level=WARNING 2>&1
        } else {
            Write-Host "  Using fallback cmake configure" -ForegroundColor DarkGray
            New-Item -ItemType Directory -Path "build" -Force | Out-Null
            $result = cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release 2>&1
        }

        if ($LASTEXITCODE -eq 0) {
            Write-OK "cmake configure succeeded"
        } else {
            Write-Fail "cmake configure failed (exit code $LASTEXITCODE)" `
                "Check that VS 2026 BuildTools with MSVC v145 are installed machine-wide"
            $allOk = $false
            Write-Host ""
            Write-Host "  cmake output (last 20 lines):" -ForegroundColor DarkGray
            $result | Select-Object -Last 20 | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
        }
    } catch {
        Write-Fail "cmake configure threw an exception: $_" ""
        $allOk = $false
    }
}

# ─────────────────────────────────────────────────────────────────
# Step 4 — Print quick-start instructions
# ─────────────────────────────────────────────────────────────────
Write-Host ""
Write-Step "4/4" "Quick-start build instructions"
Write-Host ""
Write-Host "  Full build + tests:" -ForegroundColor White
Write-Host "    .\build-scripts\Build-MSVC.ps1 -Clean -Test" -ForegroundColor Cyan
Write-Host ""
Write-Host "  CMake only:" -ForegroundColor White
Write-Host "    .\build-scripts\Build-MSVC.ps1 -Configure" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Run tests:" -ForegroundColor White
Write-Host "    ctest --preset default-release-test" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Shell extension (MSBuild):" -ForegroundColor White
Write-Host "    .\build-scripts\Build-LENSShell-MSBuild.ps1" -ForegroundColor Cyan
Write-Host ""

# ─────────────────────────────────────────────────────────────────
# Final result
# ─────────────────────────────────────────────────────────────────
Write-Host ""
if ($allOk) {
    Write-Host "  Dev container validation PASSED — ready to build." -ForegroundColor Green
    exit 0
} else {
    Write-Host "  Dev container validation FAILED — see FAIL items above." -ForegroundColor Red
    Write-Host "  Install missing tools and re-run:  .devcontainer\post-create-validate.ps1" -ForegroundColor DarkYellow
    exit 1
}
