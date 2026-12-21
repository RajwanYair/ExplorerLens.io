<##
.SYNOPSIS
    Resolve third-party GitHub Action tags to immutable commit SHAs.

.PARAMETER WorkflowDir
    Directory containing GitHub Actions workflow files.

.PARAMETER Token
    GitHub token used to resolve action refs through the GitHub API.

.PARAMETER Apply
    Rewrite unpinned action refs. Without this switch, report the changes only.
.PARAMETER IncludeFirstParty
    Also resolve first-party actions under the actions/ and github/ owners.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $WorkflowDir,
    [string] $Token = $env:GITHUB_TOKEN,
    [switch] $Apply,
    [switch] $IncludeFirstParty
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $WorkflowDir -PathType Container)) {
    throw "Workflow directory not found: $WorkflowDir"
}
if ([string]::IsNullOrWhiteSpace($Token)) {
    throw "A GitHub token is required to resolve action refs"
}

$headers = @{
    Accept                 = "application/vnd.github+json"
    Authorization          = "Bearer $Token"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent"           = "ExplorerLens-action-pinner"
}
$shaCache = @{}
$pattern = '(?m)^(\s*(?:-\s*)?uses:\s*)(?!\./)([^/\s]+/[^@\s]+)@([^\s#]+)([^\r\n]*)$'
$firstPartyOwners = @('actions', 'github')
$changed = 0
$missingComments = 0

foreach ($file in Get-ChildItem -LiteralPath $WorkflowDir -File -Recurse |
    Where-Object { $_.Extension -in '.yml', '.yaml' }) {
    $original = [System.IO.File]::ReadAllText($file.FullName)
    $rewritten = [regex]::Replace($original, $pattern, {
        param($match)

        $ownerRepo = $match.Groups[2].Value
        $ref = $match.Groups[3].Value
        $owner = $ownerRepo.Split('/')[0]
        if (-not $IncludeFirstParty -and $firstPartyOwners -contains $owner) {
            return $match.Value
        }
        if ($ref -match '^[0-9a-fA-F]{40}$') {
            if ($match.Groups[4].Value -notmatch '#\s*v\d') {
                $missingComments++
                Write-Warning "$($file.Name): third-party SHA has no human-readable version comment: $ownerRepo@$ref"
            }
            return $match.Value
        }

        if (-not $shaCache.ContainsKey("$ownerRepo@$ref")) {
            $encodedRef = [Uri]::EscapeDataString($ref)
            $uri = "https://api.github.com/repos/$ownerRepo/commits/$encodedRef"
            $commit = Invoke-RestMethod -Uri $uri -Method Get -Headers $headers
            $sha = [string]$commit.sha
            if ($sha -notmatch '^[0-9a-fA-F]{40}$') {
                throw "GitHub returned an invalid commit SHA for $ownerRepo@$ref"
            }
            $shaCache["$ownerRepo@$ref"] = $sha.ToLowerInvariant()
        }

        $sha = $shaCache["$ownerRepo@$ref"]
        $changed++
        Write-Host "$($file.Name): $ownerRepo@$ref -> $sha" -ForegroundColor Cyan
        if ($Apply) {
            $suffix = $match.Groups[4].Value
            if ($suffix -notmatch '#\s*v\d') {
                if ([string]::IsNullOrWhiteSpace($suffix)) {
                    $suffix = " # $ref"
                } else {
                    $suffix = "$($suffix.TrimEnd()) # $ref"
                }
            }
            return "$($match.Groups[1].Value)$ownerRepo@$sha$suffix"
        }
        return $match.Value
    })

    if ($Apply -and $rewritten -ne $original) {
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($file.FullName, $rewritten, $encoding)
    }
}

if ($changed -eq 0) {
    Write-Host "All third-party GitHub Action references are already SHA-pinned." -ForegroundColor Green
} elseif ($Apply) {
    Write-Host "Applied $changed immutable third-party action reference(s)." -ForegroundColor Green
} else {
    Write-Host "$changed unpinned third-party action reference(s) found. Re-run with -Apply to rewrite them." -ForegroundColor Yellow
}

if ($missingComments -gt 0) {
    Write-Warning "$missingComments third-party SHA reference(s) still need a human-readable # vX.Y.Z comment."
}
