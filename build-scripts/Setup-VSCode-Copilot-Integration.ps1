#Requires -Version 7.0

<##
.SYNOPSIS
    Repairs and verifies the ExplorerLens VS Code, Copilot Chat, MCP, and build-tool integration.
.DESCRIPTION
    Relaunches elevated when necessary, provisions exact machine-wide MCP packages,
    checks the workspace MCP manifest, performs stdio MCP initialize handshakes,
    verifies GitHub CLI authentication without displaying tokens, and repairs the
    machine-wide CMake/Ninja toolchain through Scoop first, with winget as a fallback.
.PARAMETER ValidateOnly
    Do not install packages or tools. Report missing or outdated components.
.PARAMETER SkipPackages
    Skip machine-wide MCP package installation.
.PARAMETER SkipToolchain
    Skip Node, CMake, Ninja, and MSVC prerequisite remediation.
.PARAMETER SkipGitHubAuth
    Do not inspect or prompt for GitHub CLI authentication.
#>

[CmdletBinding()]
param(
    [switch]$ValidateOnly,
    [switch]$SkipPackages,
    [switch]$SkipToolchain,
    [switch]$SkipGitHubAuth
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:FailureCount = 0
$script:WarningCount = 0
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:GlobalNpmRoot = Join-Path $env:ProgramData 'npm'
$script:NpmCache = Join-Path $env:ProgramData 'npm-cache'
$script:McpDataRoot = Join-Path $env:ProgramData 'ExplorerLens\MCP'
$script:MachineScoopRoot = Join-Path $env:ProgramData 'scoop'
$script:MachineScoopShims = Join-Path $script:MachineScoopRoot 'shims'
$script:UserScoopRoot = Join-Path $env:USERPROFILE 'scoop'
$script:UserScoopShims = Join-Path $script:UserScoopRoot 'shims'
$script:RequiredNodeVersion = [version]'24.0.0'
$script:RequiredCMakeVersion = [version]'4.2.0'
$script:PreferredCMakeVersion = [version]'4.4.3'
$script:RequiredNinjaVersion = [version]'1.13.2'
$script:McpProtocolVersion = '2025-11-25'
$script:SupportedMcpProtocolVersions = @('2025-11-25', '2025-06-18', '2024-11-05')

$script:RequiredMcpPackages = @(
    [pscustomobject]@{ Package = '@modelcontextprotocol/server-filesystem'; Version = '2026.8.31'; Shim = 'mcp-server-filesystem.cmd' },
    [pscustomobject]@{ Package = '@modelcontextprotocol/server-memory'; Version = '2026.8.31'; Shim = 'mcp-server-memory.cmd' },
    [pscustomobject]@{ Package = '@modelcontextprotocol/server-sequential-thinking'; Version = '2026.8.31'; Shim = 'mcp-server-sequential-thinking.cmd' },
    [pscustomobject]@{ Package = '@playwright/mcp'; Version = '0.0.81'; Shim = 'playwright-mcp.cmd' },
    [pscustomobject]@{ Package = '@upstash/context7-mcp'; Version = '4.1.1'; Shim = 'context7-mcp.cmd' }
)

function Write-Section {
    param([Parameter(Mandatory)][string]$Title)

    Write-Host ''
    Write-Host ('=' * 76) -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host ('=' * 76) -ForegroundColor Cyan
}

function Write-Ok {
    param([Parameter(Mandatory)][string]$Message)

    Write-Host "[OK]   $Message" -ForegroundColor Green
}

function Write-Info {
    param([Parameter(Mandatory)][string]$Message)

    Write-Host "[INFO] $Message" -ForegroundColor Gray
}

function Write-Warn {
    param([Parameter(Mandatory)][string]$Message)

    $script:WarningCount++
    Write-Host "[WARN] $Message" -ForegroundColor Yellow
}

function Write-Fail {
    param([Parameter(Mandatory)][string]$Message)

    $script:FailureCount++
    Write-Host "[FAIL] $Message" -ForegroundColor Red
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-Elevated {
    if ($ValidateOnly -or (Test-IsAdministrator)) {
        return
    }

    $hostPath = (Get-Process -Id $PID).Path
    if ([string]::IsNullOrWhiteSpace($hostPath)) {
        $hostPath = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    }

    $arguments = @('-NoProfile', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($ValidateOnly) { $arguments += '-ValidateOnly' }
    if ($SkipPackages) { $arguments += '-SkipPackages' }
    if ($SkipToolchain) { $arguments += '-SkipToolchain' }
    if ($SkipGitHubAuth) { $arguments += '-SkipGitHubAuth' }

    Write-Host 'Administrator privileges are required. Relaunching with UAC...' -ForegroundColor Yellow
    $elevatedProcess = Start-Process -FilePath $hostPath -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    exit $elevatedProcess.ExitCode
}

function Resolve-MachineExecutable {
    param(
        [Parameter(Mandatory)][string]$Name,
        [string[]]$Candidates = @(),
        [version]$MinimumVersion
    )

    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $baseName = [IO.Path]::GetFileNameWithoutExtension($Name)
    $pathCandidates = @(
        (Join-Path $script:MachineScoopShims $Name),
        (Join-Path $script:MachineScoopRoot "apps\$baseName\current\$Name"),
        (Join-Path $script:UserScoopShims $Name),
        (Join-Path $script:UserScoopRoot "apps\$baseName\current\$Name"),
        $Candidates
    )
    if (-not [string]::IsNullOrWhiteSpace($machinePath)) {
        foreach ($directory in ($machinePath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            $pathCandidates += Join-Path $directory $Name
        }
    }

    foreach ($candidate in ($pathCandidates | Select-Object -Unique)) {
        $resolvedItem = Get-Item -LiteralPath $candidate -ErrorAction SilentlyContinue
        if ($resolvedItem -and -not $resolvedItem.PSIsContainer) {
            $resolvedPath = $resolvedItem.FullName
            if ($MinimumVersion) {
                $version = Get-ToolVersion -Executable $resolvedPath
                if (-not $version -or $version -lt $MinimumVersion) {
                    continue
                }
            }
            return $resolvedPath
        }
    }

    return $null
}

function Resolve-Command {
    param([Parameter(Mandatory)][string[]]$Names)

    foreach ($name in $Names) {
        $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($command) {
            return $command.Source
        }
    }

    return $null
}

function Resolve-AtlToolset {
    param([Parameter(Mandatory)][string]$InstallationPath)

    $vcToolsRoot = Join-Path $InstallationPath 'VC\Tools\MSVC'
    return Get-ChildItem -LiteralPath $vcToolsRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^14\.5\d\.' } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'atlmfc\include\atlbase.h') -PathType Leaf } |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -First 1
}

function Resolve-MachineScoop {
    $candidates = @(
        (Join-Path $script:MachineScoopShims 'scoop.cmd'),
        (Join-Path $script:MachineScoopShims 'scoop.ps1'),
        (Join-Path $script:MachineScoopShims 'scoop.exe'),
        (Join-Path $script:MachineScoopRoot 'apps\scoop\current\bin\scoop.ps1'),
        (Join-Path $script:UserScoopShims 'scoop.cmd'),
        (Join-Path $script:UserScoopShims 'scoop.ps1'),
        (Join-Path $script:UserScoopShims 'scoop.exe'),
        (Join-Path $script:UserScoopRoot 'apps\scoop\current\bin\scoop.ps1')
    )

    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (-not [string]::IsNullOrWhiteSpace($machinePath)) {
        foreach ($directory in ($machinePath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            foreach ($name in @('scoop.cmd', 'scoop.ps1', 'scoop.exe')) {
                $candidates += Join-Path $directory $name
            }
        }
    }

    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        $resolvedItem = Get-Item -LiteralPath $candidate -ErrorAction SilentlyContinue
        if ($resolvedItem -and -not $resolvedItem.PSIsContainer) {
            return $resolvedItem.FullName
        }
    }

    return $null
}

function Get-ToolVersion {
    param([Parameter(Mandatory)][string]$Executable)

    try {
        $output = @(& $Executable '--version' 2>$null)
        if ($LASTEXITCODE -ne 0) {
            return $null
        }
        $versionLine = $output | Select-Object -First 1
        if ($versionLine -match '(\d+\.\d+(?:\.\d+)?)') {
            return [version]$Matches[1]
        }
    } catch {
        return $null
    }

    return $null
}

function Add-MachinePathEntry {
    param([Parameter(Mandatory)][string]$PathEntry)

    if (-not (Test-Path -LiteralPath $PathEntry -PathType Container)) {
        return
    }

    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $entries = @($machinePath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($entries -notcontains $PathEntry) {
        [Environment]::SetEnvironmentVariable('Path', (($entries + $PathEntry) -join ';'), 'Machine')
    }

    $processEntries = @($env:Path -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($processEntries -notcontains $PathEntry) {
        $env:Path = (($PathEntry + $processEntries) -join ';')
    }
}

function Initialize-Directory {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        if ($ValidateOnly) {
            Write-Fail "Required directory is missing: $Path"
            return $false
        }
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }

    $probePath = Join-Path $Path ".explorerlens-write-test-$PID"
    try {
        if ($ValidateOnly) {
            Write-Ok "Directory exists: $Path"
            return $true
        }
        Set-Content -LiteralPath $probePath -Value 'ExplorerLens' -Encoding ascii -NoNewline
        Remove-Item -LiteralPath $probePath -Force
        Write-Ok "Writable directory: $Path"
        return $true
    } catch {
        Write-Fail "Directory is not writable: $Path"
        Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue
        return $false
    }
}

function Invoke-NativeChecked {
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Version,
        [Parameter(Mandatory)][string]$DisplayName
    )

    $winget = Resolve-Command @('winget.exe', 'winget')
    if (-not $winget) {
        Write-Warn "winget is unavailable for $DisplayName."
        return $false
    }
    if ($ValidateOnly) {
        Write-Warn "$DisplayName is missing or outdated and ValidateOnly prevents installation."
        return $false
    }

    $arguments = @('install', '--id', $Id, '--exact', '--scope', 'machine', '--accept-source-agreements', '--accept-package-agreements')
    if (-not [string]::IsNullOrWhiteSpace($Version)) {
        $arguments += @('--version', $Version)
    }

    try {
        Write-Info "Installing $DisplayName through winget."
        Invoke-NativeChecked -Executable $winget -Arguments $arguments
        Write-Ok "$DisplayName installation completed."
        return $true
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Warn ('winget could not install {0} - {1}' -f $DisplayName, $errorMessage)
        return $false
    }
}

function Install-ScoopPackage {
    param(
        [Parameter(Mandatory)][string]$PackageName,
        [Parameter(Mandatory)][string]$DisplayName
    )

    if ($ValidateOnly) {
        Write-Warn "$DisplayName is missing or outdated and ValidateOnly prevents Scoop installation."
        return $false
    }

    $scoop = Resolve-MachineScoop
    if (-not $scoop) {
        Write-Warn "Machine-scope Scoop was not found for $DisplayName."
        return $false
    }

    try {
        if (-not (Test-Path -LiteralPath $script:MachineScoopRoot -PathType Container)) {
            New-Item -ItemType Directory -Path $script:MachineScoopRoot -Force | Out-Null
        }
        $env:SCOOP_GLOBAL = $script:MachineScoopRoot
        [Environment]::SetEnvironmentVariable('SCOOP_GLOBAL', $script:MachineScoopRoot, 'Machine')
        Add-MachinePathEntry -PathEntry $script:MachineScoopShims
        Write-Info "Refreshing machine-scope Scoop buckets before installing $DisplayName."
        & $scoop update 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Scoop bucket refresh failed for $DisplayName; attempting the package install anyway."
        }
        Write-Info "Installing $DisplayName through machine-scope Scoop."
        Invoke-NativeChecked -Executable $scoop -Arguments @('install', $PackageName, '--global')
        Write-Ok "$DisplayName installation completed through machine-scope Scoop."
        return $true
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Warn ('Scoop could not install {0} - {1}' -f $DisplayName, $errorMessage)
        return $false
    }
}

function Install-MachinePackage {
    param(
        [Parameter(Mandatory)][string]$WingetId,
        [Parameter(Mandatory)][string]$ScoopPackage,
        [string]$Version,
        [Parameter(Mandatory)][string]$DisplayName
    )

    if (Install-ScoopPackage -PackageName $ScoopPackage -DisplayName $DisplayName) {
        return $true
    }
    if (Install-WingetPackage -Id $WingetId -Version $Version -DisplayName $DisplayName) {
        return $true
    }

    Write-Fail "No machine-scope package provider could install $DisplayName."
    return $false
}

function Get-NpmExecutable {
    return Resolve-MachineExecutable -Name 'npm.cmd' -Candidates @(
        'C:\Program Files\nodejs\npm.cmd',
        'C:\Program Files (x86)\nodejs\npm.cmd',
        (Join-Path $script:MachineScoopShims 'npm.cmd')
    )
}

function Initialize-NodeAndNpm {
    $nodePath = Resolve-MachineExecutable -Name 'node.exe' -Candidates @(
        'C:\Program Files\nodejs\node.exe',
        'C:\Program Files (x86)\nodejs\node.exe',
        (Join-Path $script:MachineScoopShims 'node.exe')
    )
    $npmPath = Get-NpmExecutable

    $nodeVersion = if ($nodePath) { Get-ToolVersion -Executable $nodePath } else { $null }
    if (-not $nodePath -or -not $npmPath -or -not $nodeVersion -or $nodeVersion -lt $script:RequiredNodeVersion) {
        if (-not (Install-MachinePackage -WingetId 'OpenJS.NodeJS.LTS' -ScoopPackage 'nodejs-lts' -DisplayName 'Node.js LTS')) {
            return $null
        }
        $nodePath = Resolve-MachineExecutable -Name 'node.exe' -Candidates @(
            'C:\Program Files\nodejs\node.exe',
            (Join-Path $script:MachineScoopShims 'node.exe')
        )
        $npmPath = Get-NpmExecutable
        $nodeVersion = if ($nodePath) { Get-ToolVersion -Executable $nodePath } else { $null }
    }

    if (-not $nodePath -or -not $npmPath -or -not $nodeVersion) {
        Write-Fail 'Machine-wide Node.js/npm could not be resolved.'
        return $null
    }
    if ($nodeVersion -lt $script:RequiredNodeVersion) {
        Write-Fail "Node.js $nodeVersion is below the required $($script:RequiredNodeVersion)."
        return $null
    }

    if (-not $ValidateOnly) {
        Add-MachinePathEntry -PathEntry (Split-Path -Parent $nodePath)
        Add-MachinePathEntry -PathEntry $script:GlobalNpmRoot
    }
    Write-Ok "Machine Node.js $nodeVersion and npm resolved."
    return $npmPath
}

function Get-NpmPackageManifest {
    param([Parameter(Mandatory)][string]$PackageName)

    $manifestPath = Join-Path $script:GlobalNpmRoot ("node_modules\{0}\package.json" -f $PackageName)
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        return $null
    }

    try {
        return Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    } catch {
        Write-Warn "Cannot parse installed manifest: $manifestPath"
        return $null
    }
}

function Install-McpPackages {
    param([Parameter(Mandatory)][string]$NpmExecutable)

    try {
        Invoke-NativeChecked -Executable $NpmExecutable -Arguments @('config', 'set', 'prefix', $script:GlobalNpmRoot, '--global')
        Invoke-NativeChecked -Executable $NpmExecutable -Arguments @('config', 'set', 'cache', $script:NpmCache, '--global')
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Fail ('Unable to configure machine-wide npm - {0}' -f $errorMessage)
        return
    }

    foreach ($package in $script:RequiredMcpPackages) {
        $manifest = Get-NpmPackageManifest -PackageName $package.Package
        $shimPath = Join-Path $script:GlobalNpmRoot $package.Shim
        $isCurrent = $manifest -and $manifest.version -eq $package.Version -and (Test-Path -LiteralPath $shimPath -PathType Leaf)
        if ($isCurrent) {
            Write-Ok "$($package.Package)@$($package.Version) and $($package.Shim) are ready."
            continue
        }

        if ($ValidateOnly) {
            Write-Fail "$($package.Package)@$($package.Version) or $($package.Shim) is missing/outdated."
            continue
        }

        try {
            Write-Info "Installing $($package.Package)@$($package.Version)."
            Invoke-NativeChecked -Executable $NpmExecutable -Arguments @(
                'install', '--global', '--prefix', $script:GlobalNpmRoot, '--cache', $script:NpmCache,
                '--no-audit', '--no-fund', "$($package.Package)@$($package.Version)"
            )
            $manifest = Get-NpmPackageManifest -PackageName $package.Package
            if (-not $manifest -or $manifest.version -ne $package.Version -or -not (Test-Path -LiteralPath $shimPath -PathType Leaf)) {
                Write-Fail "Installed package validation failed for $($package.Package)."
            } else {
                Write-Ok "$($package.Package)@$($package.Version) installed."
            }
        } catch {
            $errorMessage = $_.Exception.Message
            Write-Fail ('Unable to install {0} - {1}' -f $package.Package, $errorMessage)
        }
    }
}

function Test-McpHandshake {
    param(
        [Parameter(Mandatory)][string]$ServerName,
        [Parameter(Mandatory)][string]$ShimPath,
        [string[]]$Arguments = @(),
        [hashtable]$Environment = @{}
    )

    if (-not (Test-Path -LiteralPath $ShimPath -PathType Leaf)) {
        Write-Fail "$ServerName shim is missing: $ShimPath"
        return
    }

    $processStartInfo = [Diagnostics.ProcessStartInfo]::new()
    $processStartInfo.FileName = $env:ComSpec
    $processStartInfo.UseShellExecute = $false
    $processStartInfo.CreateNoWindow = $true
    $processStartInfo.RedirectStandardInput = $true
    $processStartInfo.RedirectStandardOutput = $true
    $processStartInfo.RedirectStandardError = $true
    $processStartInfo.ArgumentList.Add('/d')
    $processStartInfo.ArgumentList.Add('/c')
    $processStartInfo.ArgumentList.Add($ShimPath)
    foreach ($argument in $Arguments) {
        $processStartInfo.ArgumentList.Add($argument)
    }
    foreach ($entry in $Environment.GetEnumerator()) {
        $processStartInfo.Environment[[string]$entry.Key] = Expand-McpValue -Value ([string]$entry.Value)
    }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $processStartInfo
    $initializeRequest = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"' + $script:McpProtocolVersion + '","capabilities":{},"clientInfo":{"name":"ExplorerLensSetup","version":"1.0.0"}}}'
    $initializedNotification = '{"jsonrpc":"2.0","method":"notifications/initialized"}'

    try {
        if (-not $process.Start()) {
            throw 'Process did not start.'
        }
        $errorTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine($initializeRequest)
        $process.StandardInput.Flush()
        $outputTask = $process.StandardOutput.ReadLineAsync()
        if (-not $outputTask.Wait(10000)) {
            throw 'Timed out waiting for initialize response.'
        }
        $responseLine = $outputTask.Result
        if ([string]::IsNullOrWhiteSpace($responseLine)) {
            $process.WaitForExit()
            $errorText = $errorTask.Result.Trim()
            $detail = if ([string]::IsNullOrWhiteSpace($errorText)) { 'no stderr output' } else { $errorText }
            throw "Server exited with code $($process.ExitCode) before initialize response: $detail"
        }
        $response = $responseLine | ConvertFrom-Json
        if (-not $response.result -or -not $response.result.protocolVersion -or $null -eq $response.result.capabilities -or -not $response.result.serverInfo) {
            throw 'Server returned an incomplete MCP initialize result.'
        }
        if ($script:SupportedMcpProtocolVersions -notcontains [string]$response.result.protocolVersion) {
            throw "Server negotiated unsupported MCP protocol version: $($response.result.protocolVersion)"
        }
        $process.StandardInput.WriteLine($initializedNotification)
        $process.StandardInput.Flush()
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(2000)) {
            $process.Kill($true)
        }
        Write-Ok "$ServerName MCP initialize handshake succeeded."
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Fail ('{0} MCP initialize handshake failed - {1}' -f $ServerName, $errorMessage)
    } finally {
        if ($process -and -not $process.HasExited) {
            $process.Kill($true)
        }
        if ($null -ne $process) {
            $process.Dispose()
        }
    }
}

function Expand-McpValue {
    param([Parameter(Mandatory)][string]$Value)

    $expandedValue = $Value.Replace('${workspaceFolder}', $script:RepoRoot)
    return [regex]::Replace($expandedValue, '\$\{env:([^}]+)\}', {
            param($match)

            $environmentValue = [Environment]::GetEnvironmentVariable($match.Groups[1].Value)
            if ($null -eq $environmentValue) {
                return $match.Value
            }
            return $environmentValue
        }, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Test-McpConfiguration {
    $configPath = Join-Path $script:RepoRoot '.vscode\mcp.json'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        Write-Fail "MCP manifest is missing: $configPath"
        return
    }

    try {
        $configuration = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    } catch {
        $errorMessage = $_.Exception.Message
        Write-Fail ('MCP manifest is not valid JSON - {0}' -f $errorMessage)
        return
    }

    $expectedNames = @('github', 'filesystem', 'project-docs', 'memory', 'sequential-thinking', 'playwright', 'context7')
    $actualNames = @($configuration.servers.PSObject.Properties.Name)
    foreach ($serverName in $expectedNames) {
        if ($actualNames -notcontains $serverName) {
            Write-Fail "MCP server is missing from manifest: $serverName"
        }
    }
    foreach ($serverName in $actualNames) {
        if ($expectedNames -notcontains $serverName) {
            Write-Warn "Unexpected MCP server is present: $serverName"
        }
    }

    if ($configuration.servers.github.type -ne 'http' -or $configuration.servers.github.url -ne 'https://api.githubcopilot.com/mcp') {
        Write-Fail 'GitHub MCP must use the official HTTPS endpoint without a trailing slash.'
    } else {
        Write-Ok 'GitHub MCP endpoint is configured for the official HTTPS transport.'
    }

    $localServers = @($expectedNames | Where-Object { $_ -ne 'github' })
    foreach ($serverName in $localServers) {
        $server = $configuration.servers.$serverName
        if ($server.type -ne 'stdio') {
            Write-Fail "$serverName must declare type stdio."
            continue
        }
        $resolvedCommand = Expand-McpValue -Value ([string]$server.command)
        if ($resolvedCommand -match '(?i)(?:^|[\\/\s])npx(?:\.cmd)?(?:$|[\\/\s])|@latest|^https?://') {
            Write-Fail "$serverName uses an unsafe or non-pinned command reference."
        }
        if (-not (Test-Path -LiteralPath $resolvedCommand -PathType Leaf)) {
            Write-Fail "$serverName command is missing: $resolvedCommand"
        } else {
            Write-Ok "$serverName command exists: $resolvedCommand"
        }
    }

    $memoryPath = Expand-McpValue -Value ([string]$configuration.servers.memory.env.MEMORY_FILE_PATH)
    if (-not $memoryPath.StartsWith($script:McpDataRoot, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Fail "Memory MCP path is outside the approved machine data directory: $memoryPath"
    } else {
        Write-Ok "Memory MCP data path is scoped to $script:McpDataRoot."
    }

    $handshakeDefinitions = @(
        [pscustomobject]@{ Name = 'filesystem'; Shim = 'mcp-server-filesystem.cmd'; Arguments = @($script:RepoRoot) },
        [pscustomobject]@{ Name = 'project-docs'; Shim = 'mcp-server-filesystem.cmd'; Arguments = @((Join-Path $script:RepoRoot '.github'), (Join-Path $script:RepoRoot 'docs')) },
        [pscustomobject]@{ Name = 'memory'; Shim = 'mcp-server-memory.cmd'; Arguments = @() },
        [pscustomobject]@{ Name = 'sequential-thinking'; Shim = 'mcp-server-sequential-thinking.cmd'; Arguments = @() },
        [pscustomobject]@{ Name = 'playwright'; Shim = 'playwright-mcp.cmd'; Arguments = @('--headless', '--isolated') },
        [pscustomobject]@{ Name = 'context7'; Shim = 'context7-mcp.cmd'; Arguments = @() }
    )
    foreach ($definition in $handshakeDefinitions) {
        $server = $configuration.servers.$($definition.Name)
        $environment = @{}
        foreach ($property in $server.env.PSObject.Properties) {
            $environment[[string]$property.Name] = [string]$property.Value
        }
        Test-McpHandshake -ServerName $definition.Name -ShimPath (Join-Path $script:GlobalNpmRoot $definition.Shim) -Arguments $definition.Arguments -Environment $environment
    }
}

function Initialize-BuildToolchain {
    Add-MachinePathEntry -PathEntry $script:MachineScoopShims

    $nodePath = Resolve-MachineExecutable -Name 'node.exe' -Candidates @(
        'C:\Program Files\nodejs\node.exe',
        (Join-Path $script:MachineScoopShims 'node.exe')
    )
    if ($nodePath) {
        $nodeVersion = Get-ToolVersion -Executable $nodePath
        if ($nodeVersion -and $nodeVersion -ge $script:RequiredNodeVersion) {
            Write-Ok "Node.js $nodeVersion meets the machine requirement."
        } else {
            Install-MachinePackage -WingetId 'OpenJS.NodeJS.LTS' -ScoopPackage 'nodejs-lts' -DisplayName 'Node.js LTS' | Out-Null
        }
    } else {
        Install-MachinePackage -WingetId 'OpenJS.NodeJS.LTS' -ScoopPackage 'nodejs-lts' -DisplayName 'Node.js LTS' | Out-Null
    }

    $cmakePath = Resolve-MachineExecutable -Name 'cmake.exe' -MinimumVersion $script:RequiredCMakeVersion -Candidates @(
        'C:\Program Files\CMake\bin\cmake.exe',
        (Join-Path $script:MachineScoopShims 'cmake.exe')
    )
    $cmakeVersion = if ($cmakePath) { Get-ToolVersion -Executable $cmakePath } else { $null }
    if (-not $cmakeVersion -or $cmakeVersion -lt $script:RequiredCMakeVersion) {
        Install-MachinePackage -WingetId 'Kitware.CMake' -ScoopPackage 'cmake' -Version $script:PreferredCMakeVersion.ToString() -DisplayName "CMake $($script:PreferredCMakeVersion)" | Out-Null
    } else {
        Write-Ok "CMake $cmakeVersion meets the $($script:RequiredCMakeVersion)+ requirement."
    }

    $ninjaPath = Resolve-MachineExecutable -Name 'ninja.exe' -MinimumVersion $script:RequiredNinjaVersion -Candidates @(
        'C:\Program Files\Ninja\ninja.exe',
        (Join-Path $script:MachineScoopShims 'ninja.exe')
    )
    $ninjaVersion = if ($ninjaPath) { Get-ToolVersion -Executable $ninjaPath } else { $null }
    if (-not $ninjaVersion -or $ninjaVersion -lt $script:RequiredNinjaVersion) {
        Install-MachinePackage -WingetId 'Ninja-build.ninja' -ScoopPackage 'ninja' -Version $script:RequiredNinjaVersion.ToString() -DisplayName "Ninja $($script:RequiredNinjaVersion)" | Out-Null
    } else {
        Write-Ok "Ninja $ninjaVersion meets the $($script:RequiredNinjaVersion) requirement."
    }

    Add-MachinePathEntry -PathEntry 'C:\Program Files\CMake\bin'
    Add-MachinePathEntry -PathEntry 'C:\Program Files\Ninja'

    $vswherePath = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswherePath -PathType Leaf)) {
        Write-Fail "Visual Studio locator is missing: $vswherePath"
        return
    }
    $installationPath = (& $vswherePath -latest -products '*' -version '[18.0,19.0)' `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($installationPath)) {
        Write-Fail 'Visual Studio C++ Build Tools with ATL were not detected.'
        return
    }
    $toolset = Resolve-AtlToolset -InstallationPath $installationPath
    $vcvarsPath = Join-Path $installationPath 'VC\Auxiliary\Build\vcvars64.bat'
    if (-not $toolset -or -not (Test-Path -LiteralPath $vcvarsPath -PathType Leaf) -or -not (Test-Path -LiteralPath (Join-Path $toolset.FullName 'atlmfc\include\atlbase.h') -PathType Leaf)) {
        Write-Fail 'MSVC v145 with ATL and vcvars64.bat were not detected.'
    } else {
        Write-Ok "MSVC v145 toolset and ATL detected: $($toolset.Name)"
    }
}

function Test-GitHubAuthentication {
    if ($SkipGitHubAuth) {
        Write-Info 'GitHub CLI authentication check skipped by parameter.'
        return
    }

    $ghPath = Resolve-Command @('gh.exe', 'gh')
    if (-not $ghPath) {
        Write-Warn 'GitHub CLI is not installed or not on PATH; VS Code GitHub authentication remains manual.'
        return
    }

    $null = @(& $ghPath auth status 2>&1)
    $statusCode = $LASTEXITCODE
    if ($statusCode -eq 0) {
        Write-Ok 'GitHub CLI is authenticated. Token contents were not displayed.'
        return
    }

    if ($ValidateOnly) {
        Write-Fail 'GitHub CLI is not authenticated and ValidateOnly prevents browser login.'
        return
    }

    $answer = Read-Host 'GitHub CLI is not authenticated. Start browser login now? (y/N)'
    if ($answer -notmatch '^(?i)y(?:es)?$') {
        Write-Fail 'GitHub CLI authentication was skipped.'
        return
    }

    try {
        & $ghPath auth login --hostname github.com --git-protocol https --web
        if ($LASTEXITCODE -ne 0) {
            throw "gh auth login failed with exit code $LASTEXITCODE"
        }
        Write-Ok 'GitHub CLI browser authentication completed.'
    } catch {
        Write-Fail $_.Exception.Message
    }
}

function Show-ManualSteps {
    Write-Section 'Manual VS Code and Copilot steps'
    Write-Host '1. In VS Code, open Accounts and sign in to GitHub with the Copilot-enabled account.'
    Write-Host '2. Trust this workspace and reload the window so .vscode/mcp.json is re-read.'
    Write-Host '3. In Copilot Chat, open the tools/MCP picker and confirm github, filesystem, project-docs, memory, sequential-thinking, playwright, and context7 are listed.'
    Write-Host '4. If an MCP input prompt appears, provide only the intended Context7 API key; never place it in tracked files.'
    Write-Host '5. Confirm GitHub Actions and Pull Requests extensions are signed in, then inspect Output > MCP for server startup diagnostics.'
    Write-Host '6. Restart VS Code after this elevated script changes machine PATH or package shims.'
}

Restart-Elevated

Write-Section 'ExplorerLens VS Code/Copilot integration setup'
Write-Info "Repository: $script:RepoRoot"
Write-Info "Mode: $(if ($ValidateOnly) { 'validation only' } else { 'repair and validation' })"

Write-Section 'Machine directories'
Initialize-Directory -Path $script:GlobalNpmRoot | Out-Null
Initialize-Directory -Path $script:NpmCache | Out-Null
Initialize-Directory -Path $script:McpDataRoot | Out-Null

if (-not $SkipToolchain) {
    Write-Section 'Build and runtime toolchain'
    if (-not $ValidateOnly) {
        Initialize-BuildToolchain
    } else {
        $vswherePath = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        $installationPath = if (Test-Path -LiteralPath $vswherePath -PathType Leaf) {
            & $vswherePath -latest -products '*' -version '[18.0,19.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1
        }
        $atlToolset = if ($installationPath) { Resolve-AtlToolset -InstallationPath $installationPath } else { $null }
        $vcvarsPath = if ($installationPath) { Join-Path $installationPath 'VC\Auxiliary\Build\vcvars64.bat' } else { $null }
        if ($atlToolset -and $vcvarsPath -and (Test-Path -LiteralPath $vcvarsPath -PathType Leaf)) {
            Write-Ok "MSVC v145 toolset with ATL detected: $($atlToolset.Name)"
        } else {
            Write-Fail 'MSVC v145 with ATL and vcvars64.bat were not detected.'
        }
        $existingNode = Resolve-MachineExecutable -Name 'node.exe' -Candidates @('C:\Program Files\nodejs\node.exe', (Join-Path $script:MachineScoopShims 'node.exe'))
        $existingCmake = Resolve-MachineExecutable -Name 'cmake.exe' -MinimumVersion $script:RequiredCMakeVersion -Candidates @('C:\Program Files\CMake\bin\cmake.exe', (Join-Path $script:MachineScoopShims 'cmake.exe'))
        $existingNinja = Resolve-MachineExecutable -Name 'ninja.exe' -MinimumVersion $script:RequiredNinjaVersion -Candidates @('C:\Program Files\Ninja\ninja.exe', (Join-Path $script:MachineScoopShims 'ninja.exe'))
        foreach ($tool in @(
            [pscustomobject]@{ Name = 'Node.js'; Path = $existingNode; Minimum = $script:RequiredNodeVersion },
            [pscustomobject]@{ Name = 'CMake'; Path = $existingCmake; Minimum = $script:RequiredCMakeVersion },
            [pscustomobject]@{ Name = 'Ninja'; Path = $existingNinja; Minimum = $script:RequiredNinjaVersion }
        )) {
            $version = if ($tool.Path) { Get-ToolVersion -Executable $tool.Path } else { $null }
            if ($version -and $version -ge $tool.Minimum) {
                Write-Ok "$($tool.Name) $version meets the machine requirement."
            } else {
                Write-Fail "$($tool.Name) is missing or below $($tool.Minimum)."
            }
        }
    }
} else {
    Write-Info 'Build and runtime toolchain remediation skipped by parameter.'
}

if (-not $SkipPackages) {
    Write-Section 'Machine-wide MCP packages'
    $npmExecutable = Initialize-NodeAndNpm
    if ($npmExecutable) {
        if ($ValidateOnly) {
            foreach ($package in $script:RequiredMcpPackages) {
                $manifest = Get-NpmPackageManifest -PackageName $package.Package
                $shimPath = Join-Path $script:GlobalNpmRoot $package.Shim
                if ($manifest -and $manifest.version -eq $package.Version -and (Test-Path -LiteralPath $shimPath -PathType Leaf)) {
                    Write-Ok "$($package.Package)@$($package.Version) is installed."
                } else {
                    Write-Fail "$($package.Package)@$($package.Version) is missing or outdated."
                }
            }
        } else {
            Install-McpPackages -NpmExecutable $npmExecutable
        }
    }
} else {
    Write-Info 'MCP package installation skipped by parameter.'
}

Write-Section 'MCP manifest and runtime probes'
Test-McpConfiguration

Write-Section 'GitHub authentication'
Test-GitHubAuthentication

Show-ManualSteps

Write-Section 'Result'
if ($script:FailureCount -eq 0) {
    Write-Host "Integration setup and verification completed with $($script:WarningCount) warning(s)." -ForegroundColor Green
    exit 0
}

Write-Host "Integration verification completed with $($script:FailureCount) failure(s) and $($script:WarningCount) warning(s)." -ForegroundColor Red
exit 1
