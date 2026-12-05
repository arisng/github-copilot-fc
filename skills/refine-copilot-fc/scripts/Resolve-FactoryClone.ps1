<#
.SYNOPSIS
    Resolve the github-copilot-fc authoring clone, or report that none is usable.

.DESCRIPTION
    Step 0 of the refine-copilot-fc skill: the answer decides author mode (patch
    the factory) versus consumer mode (file an upstream issue). A folder is only
    a factory clone when its `origin` remote names the factory repo - a folder
    that happens to contain `.git` is not evidence, and guessing wrong sends a
    patch to an unrelated checkout.

    Resolution order: -FactoryPath, then $env:COPILOT_FC_FACTORY, then the
    conventional locations, then a sibling scan (the folder named
    github-copilot-fc next to the current directory and next to its parent -
    the usual "one folder per repo" workspace layout), then (only when -Root is
    passed) that directory's immediate children. First usable candidate wins.

    Output rows on stdout (always exit 0 - "none" is a valid answer, not a
    failure):
        FACTORY|<path>|<branch>|<remote>   a usable clone
        FACTORY|none|<reason>              no usable clone
        MODE|author|consumer               the routing decision

.PARAMETER FactoryPath
    Explicit candidate. Tried first; a wrong remote is reported, never silently
    skipped, so a typo is visible.

.PARAMETER Root
    Directory whose immediate children are probed as candidate clones (scan mode).

.PARAMETER NoSiblingScan
    Skip the default sibling scan (the workspace-folder heuristic).

.PARAMETER ExpectedRemote
    owner/name the clone's origin must resolve to. Default arisng/github-copilot-fc.

.EXAMPLE
    pwsh ~/.agents/skills/refine-copilot-fc/scripts/Resolve-FactoryClone.ps1
.EXAMPLE
    pwsh scripts/Resolve-FactoryClone.ps1 -Root C:\Workplace\Agents
#>
[CmdletBinding()]
param(
    [string]$FactoryPath,
    [string]$Root,
    [switch]$NoSiblingScan,
    [string]$ExpectedRemote = 'arisng/github-copilot-fc'
)

$ErrorActionPreference = 'Stop'

function ConvertTo-RepoSlug {
    # Normalize every remote spelling to owner/name: https, ssh, scp-style, .git.
    param([string]$RemoteUrl)
    if ([string]::IsNullOrWhiteSpace($RemoteUrl)) { return $null }
    $value = $RemoteUrl.Trim()
    if ($value -match '^[A-Za-z]+://[^/]+/(.+)$') { $value = $Matches[1] }
    elseif ($value -match '^[^@]+@[^:]+:(.+)$') { $value = $Matches[1] }
    $value = $value -replace '\.git$', ''
    $value = $value.TrimEnd('/')
    if ($value -match '^([^/]+/[^/]+)$') { return $Matches[1] }
    return $null
}

function Get-CandidateRows {
    param([string]$Candidate, [string]$Remote)
    # Reports why a candidate is unusable instead of dropping it: an explicit
    # -FactoryPath with the wrong remote is the mistake this filter exists for.
    if ([string]::IsNullOrWhiteSpace($Candidate)) { return $null }
    $expanded = $Candidate
    if ($expanded.StartsWith('~')) {
        $expanded = Join-Path $HOME $expanded.Substring(1).TrimStart('\', '/')
    }
    if (-not (Test-Path -LiteralPath $expanded)) {
        return [pscustomobject]@{ Path = $expanded; Branch = $null; Remote = $Remote; Reason = 'path not found' }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $expanded '.git'))) {
        return [pscustomobject]@{ Path = $expanded; Branch = $null; Remote = $Remote; Reason = 'not a git checkout' }
    }
    $branch = $null
    $origin = $null
    try {
        $branch = (& git -C $expanded rev-parse --abbrev-ref HEAD 2>$null)
        $origin = (& git -C $expanded remote get-url origin 2>$null)
    }
    catch {
        return [pscustomobject]@{ Path = $expanded; Branch = $null; Remote = $Remote; Reason = 'git query failed' }
    }
    if ([string]::IsNullOrWhiteSpace($origin)) {
        return [pscustomobject]@{ Path = $expanded; Branch = "$branch"; Remote = $null; Reason = 'no origin remote' }
    }
    $slug = ConvertTo-RepoSlug -RemoteUrl "$origin"
    if ($null -eq $slug) {
        return [pscustomobject]@{ Path = $expanded; Branch = "$branch"; Remote = "$origin"; Reason = 'origin is not a GitHub repo URL' }
    }
    if (-not [string]::Equals($slug, $Remote, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Path = $expanded; Branch = "$branch"; Remote = $slug; Reason = "origin is '$slug', expected '$Remote'" }
    }
    return [pscustomobject]@{ Path = $expanded; Branch = "$branch".Trim(); Remote = $slug; Reason = $null }
}

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Output 'FACTORY|none|git is not on PATH'
    Write-Output 'MODE|consumer'
    exit 0
}

$candidates = [System.Collections.Generic.List[string]]::new()
if (-not [string]::IsNullOrWhiteSpace($FactoryPath)) { $candidates.Add($FactoryPath) }
if (-not [string]::IsNullOrWhiteSpace($env:COPILOT_FC_FACTORY)) { $candidates.Add($env:COPILOT_FC_FACTORY) }
$candidates.Add((Join-Path $HOME 'Workplace' 'Agents' 'github-copilot-fc'))
$candidates.Add((Join-Path $HOME 'source' 'repos' 'github-copilot-fc'))
$candidates.Add((Join-Path $HOME 'repos' 'github-copilot-fc'))
$candidates.Add((Join-Path $HOME 'github-copilot-fc'))
if (-not $NoSiblingScan) {
    # The usual layout is one folder per repo under one workspace folder, and a
    # skill runs from a consumer repo inside that same workspace. Probing only
    # the sibling is cheap and finds the clone without enumerating the tree.
    foreach ($start in @((Get-Location).Path, (Split-Path -Parent (Get-Location).Path))) {
        if ([string]::IsNullOrWhiteSpace($start)) { continue }
        $candidates.Add((Join-Path $start 'github-copilot-fc'))
    }
}
if (-not [string]::IsNullOrWhiteSpace($Root)) {
    if (Test-Path -LiteralPath $Root) {
        foreach ($child in @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue)) {
            $candidates.Add($child.FullName)
        }
    }
}

$rejections = [System.Collections.Generic.List[string]]::new()
$seen = @{}
foreach ($candidate in $candidates) {
    $key = "$candidate".Trim().ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $row = Get-CandidateRows -Candidate $candidate -Remote $ExpectedRemote
    if ($null -eq $row) { continue }
    if ($null -eq $row.Reason) {
        Write-Output "FACTORY|$($row.Path)|$($row.Branch)|$($row.Remote)"
        Write-Output 'MODE|author'
        exit 0
    }
    $rejections.Add("$($row.Path): $($row.Reason)")
}

$reason = if ($rejections.Count -eq 0) { 'no candidate path probed' } else { ($rejections -join '; ') }
Write-Output "FACTORY|none|$reason"
Write-Output 'MODE|consumer'
exit 0
