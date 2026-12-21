# ExplorerLens Dev Container — Setup Script
# Installs required tools in a Windows devcontainer environment.
# Called by devcontainer.json onCreateCommand.

$ErrorActionPreference = 'Stop'

Write-Host '=== ExplorerLens Dev Container Setup ===' -ForegroundColor Cyan

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Administrator)) {
    throw 'Dev container setup must run as ContainerAdministrator so tools are installed machine-wide.'
}

function Resolve-MachineScoop {
    $root = Join-Path $env:ProgramData 'scoop'
    $candidates = @(
        (Join-Path $root 'shims\scoop.cmd'),
        (Join-Path $root 'shims\scoop.ps1'),
        (Join-Path $root 'shims\scoop.exe'),
        (Join-Path $root 'apps\scoop\current\bin\scoop.ps1')
    )

    foreach ($candidate in $candidates) {
        $item = Get-Item -LiteralPath $candidate -ErrorAction SilentlyContinue
        if ($item -and -not $item.PSIsContainer) {
            return $item.FullName
        }
    }

    return $null
}

function Test-ToolReady {
    param(
        [Parameter(Mandatory = $true)][string]$CommandName,
        [version]$MinimumVersion
    )

    $command = Get-Command $CommandName -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $command) {
        return $false
    }
    if (-not $MinimumVersion) {
        return $true
    }

    try {
        $versionLine = @(& $command.Source --version 2>$null) | Select-Object -First 1
        if ($LASTEXITCODE -ne 0 -or $versionLine -notmatch '(\d+\.\d+(?:\.\d+)?)') {
            return $false
        }
        return ([version]$Matches[1] -ge $MinimumVersion)
    } catch {
        return $false
    }
}

function Install-ScoopMachinePackage {
    param(
        [Parameter(Mandatory = $true)][string]$PackageName,
        [Parameter(Mandatory = $true)][string]$CommandName,
        [version]$MinimumVersion
    )

    $scoop = Resolve-MachineScoop
    if (-not $scoop) {
        return $false
    }

    try {
        $root = Join-Path $env:ProgramData 'scoop'
        $shims = Join-Path $root 'shims'
        if (-not (Test-Path -LiteralPath $root -PathType Container)) {
            New-Item -ItemType Directory -Path $root -Force | Out-Null
        }
        $env:SCOOP_GLOBAL = $root
        [Environment]::SetEnvironmentVariable('SCOOP_GLOBAL', $root, 'Machine')
        $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $machinePathEntries = @($machinePath -split ';' | Where-Object { $_ -and $_ -ne $shims })
        [Environment]::SetEnvironmentVariable('Path', (@($shims) + $machinePathEntries) -join ';', 'Machine')
        $processPathEntries = @($env:Path -split ';' | Where-Object { $_ -and $_ -ne $shims })
        $env:Path = ((@($shims) + $processPathEntries) -join ';')
        Write-Host "  Installing $PackageName through machine-scope Scoop..." -ForegroundColor Cyan
        & $scoop install $PackageName --global 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Scoop failed to install $PackageName (exit code $LASTEXITCODE)."
            return $false
        }
        if (-not (Test-ToolReady -CommandName $CommandName -MinimumVersion $MinimumVersion)) {
            Write-Warning "$CommandName was not found at the requested version after Scoop installed $PackageName."
            return $false
        }
        Write-Host "  $CommandName installed machine-wide through Scoop." -ForegroundColor Green
        return $true
    } catch {
        Write-Warning "Scoop failed to install ${PackageName}: $($_.Exception.Message)"
        return $false
    }
}

function Install-WingetMachinePackage {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$CommandName
    )

    Write-Host "  Installing $Id machine-wide..." -ForegroundColor Cyan
    & winget install --id $Id --exact --scope machine --silent --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE -ne 0) {
        throw "winget failed to install $Id (exit code $LASTEXITCODE)"
    } else {
        Write-Host "  $CommandName installed machine-wide." -ForegroundColor Green
    }
}

function Install-MachinePackage {
    param(
        [Parameter(Mandatory = $true)][string]$WingetId,
        [Parameter(Mandatory = $true)][string]$ScoopPackage,
        [Parameter(Mandatory = $true)][string]$CommandName,
        [version]$MinimumVersion
    )

    if (Test-ToolReady -CommandName $CommandName -MinimumVersion $MinimumVersion) {
        Write-Host "  $CommandName already meets the required version." -ForegroundColor Gray
        return
    }

    if (Install-ScoopMachinePackage -PackageName $ScoopPackage -CommandName $CommandName -MinimumVersion $MinimumVersion) {
        return
    }
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Install-WingetMachinePackage -Id $WingetId -CommandName $CommandName
        if (-not (Test-ToolReady -CommandName $CommandName -MinimumVersion $MinimumVersion)) {
            throw "$CommandName was not found at the requested version after winget installed $WingetId."
        }
        return
    }

    throw "Neither machine-scope Scoop nor winget is available for $CommandName."
}

# ── 1. Install build tools machine-wide ──────────────────────────────────────
Write-Host '[1/3] Installing build tools machine-wide...' -ForegroundColor Yellow
$tools = @(
    @{ Id = 'Kitware.CMake'; Scoop = 'cmake'; Command = 'cmake'; MinimumVersion = [version]'4.2.0' },
    @{ Id = 'Ninja-build.Ninja'; Scoop = 'ninja'; Command = 'ninja'; MinimumVersion = [version]'1.13.2' },
    @{ Id = 'NASM.NASM'; Scoop = 'nasm'; Command = 'nasm' },
    @{ Id = 'Git.Git'; Scoop = 'git'; Command = 'git' },
    @{ Id = '7zip.7zip'; Scoop = '7zip'; Command = '7z' },
    @{ Id = 'Microsoft.NuGet'; Scoop = 'nuget'; Command = 'nuget' },
    @{ Id = 'MesonBuild.Meson'; Scoop = 'meson'; Command = 'meson' }
)
foreach ($tool in $tools) {
    Install-MachinePackage -WingetId $tool.Id -ScoopPackage $tool.Scoop -CommandName $tool.Command -MinimumVersion $tool.MinimumVersion
}

# ── 2. Install Visual Studio BuildTools (MSVC v145) ──────────────────────────
Write-Host '[2/3] Installing VS 2026 BuildTools...' -ForegroundColor Yellow
$vsInstaller = 'https://aka.ms/vs/18/release/vs_buildtools.exe'
$vsArgs = @(
    '--quiet', '--wait', '--norestart',
    '--add', 'Microsoft.VisualStudio.Workload.VCTools',
    '--add', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
    '--add', 'Microsoft.VisualStudio.Component.VC.ATL',
    '--add', 'Microsoft.VisualStudio.Component.Windows11SDK.26100',
    '--add', 'Microsoft.VisualStudio.Component.VC.CMake.Project'
)
$tempInstaller = Join-Path $env:TEMP 'explorerlens-vs_buildtools.exe'
Invoke-WebRequest -Uri $vsInstaller -OutFile $tempInstaller
Start-Process -FilePath $tempInstaller -ArgumentList $vsArgs -Wait
Remove-Item $tempInstaller -Force -ErrorAction SilentlyContinue

# ── 3. Verify setup ───────────────────────────────────────────────────────────
Write-Host '[3/3] Verifying tools...' -ForegroundColor Yellow
$checks = @{
    'cmake'  = { cmake --version 2>&1 | Select-String 'cmake version' }
    'ninja'  = { ninja --version 2>&1 }
    'nasm'   = { nasm --version 2>&1 | Select-String 'version' }
    'git'    = { git --version 2>&1 }
    '7z'     = { 7z --version 2>&1 | Select-String '7-Zip' }
}
$allOk = $true
foreach ($name in $checks.Keys) {
    $result = & $checks[$name]
    if ($result) {
        Write-Host "  ✓ $name : $result" -ForegroundColor Green
    } else {
        Write-Host "  ✗ $name : NOT FOUND" -ForegroundColor Red
        $allOk = $false
    }
}

if ($allOk) {
    Write-Host ''
    Write-Host '=== Dev container setup complete ===' -ForegroundColor Green
    Write-Host 'Build with: .\build-scripts\Build-MSVC.ps1' -ForegroundColor Cyan
} else {
    Write-Host ''
    Write-Warning 'Some tools failed to install. Check output above.'
    exit 1
}
