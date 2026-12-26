#Requires -Version 7.0
<#
.SYNOPSIS
    Scoped status, file listing, reading, and pattern search inside one worktree.

.PARAMETER Action
    Status, Files, Read, or Search.

.PARAMETER Worktree
    Worktree path. When omitted and exactly one linked worktree exists, it is selected.

.PARAMETER Path
    Repo-relative file or directory inside the worktree.

.PARAMETER Filter
    File wildcard for Files or Search.

.PARAMETER Recurse
    Recurse directories for Files.

.PARAMETER Pattern
    Regex for Search.

.PARAMETER SimpleMatch
    Treat Pattern as a literal string.

.PARAMETER Context
    Context lines around Search matches.

.PARAMETER First
    Maximum number of Search matches.

.PARAMETER Tail
    Last N lines for Read.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Status', 'Files', 'Read', 'Search')]
    [string]$Action,

    [string]$Worktree,

    [string]$Path,

    [string]$Filter,

    [switch]$Recurse,

    [string]$Pattern,

    [switch]$SimpleMatch,

    [int]$Context,

    [int]$First,

    [int]$Tail,

    [string]$RepoRoot,

    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$repo = $loaded.RepoRoot

if ([string]::IsNullOrWhiteSpace($Worktree)) {
    $linked = @(Get-WorktreeRecords -RepoRoot $repo | Where-Object { -not $_.IsMain })
    if ($linked.Count -ne 1) {
        throw 'Pass -Worktree when zero or multiple linked worktrees are registered.'
    }
    $Worktree = $linked[0].Path
}
$resolvedWorktree = (Resolve-Path -LiteralPath $Worktree -ErrorAction Stop).Path
$target = if ([string]::IsNullOrWhiteSpace($Path)) { $resolvedWorktree } else {
    [IO.Path]::GetFullPath((Join-Path $resolvedWorktree $Path))
}
if (-not (Test-WorktreePathInsideRepo -Path $target -RepoRoot $resolvedWorktree)) {
    throw "Path '$Path' escapes the worktree root '$resolvedWorktree'."
}

switch ($Action) {
    'Status' {
        $branch = (Invoke-WorktreeGit -WorkingDirectory $resolvedWorktree -Arguments @('branch', '--show-current') -AllowFailure).Text
        $status = Invoke-WorktreeGit -WorkingDirectory $resolvedWorktree -Arguments @('status', '--short', '--branch')
        Write-Output "Worktree: $resolvedWorktree"
        Write-Output "Branch: $branch"
        $status.Lines | ForEach-Object { Write-Output $_ }
    }
    'Files' {
        if (-not (Test-Path -LiteralPath $target)) { throw "Path not found: $target" }
        $item = Get-Item -LiteralPath $target
        if ($item.PSIsContainer) {
            $params = @{ Path = $target; File = $true }
            if ($Filter) { $params['Filter'] = $Filter }
            if ($Recurse) { $params['Recurse'] = $true }
            Get-ChildItem @params | ForEach-Object { $_.FullName }
        }
        else {
            Write-Output $item.FullName
        }
    }
    'Read' {
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { throw "File not found: $target" }
        if ($Tail -gt 0) { Get-Content -LiteralPath $target -Tail $Tail } else { Get-Content -LiteralPath $target }
    }
    'Search' {
        if ([string]::IsNullOrWhiteSpace($Pattern)) { throw '-Pattern is required for -Action Search.' }
        if (-not (Test-Path -LiteralPath $target)) { throw "Path not found: $target" }
        if (Get-Command rg -ErrorAction SilentlyContinue) {
            $arguments = @('--line-number', '--no-heading')
            if ($SimpleMatch) { $arguments += @('-F') } else { $arguments += @('--color', 'never') }
            if ($Context -gt 0) { $arguments += @('-C', "$Context") }
            if ($First -gt 0) { $arguments += @('-m', "$First") }
            if ($Filter) { $arguments += @('-g', $Filter) }
            $arguments += @($Pattern, $target)
            & rg @arguments 2>&1 | ForEach-Object { "$_" }
            if ($LASTEXITCODE -gt 1) { throw "rg search failed (exit $LASTEXITCODE)." }
        }
        else {
            $params = @{ Path = $target; Pattern = $Pattern; SimpleMatch = [bool]$SimpleMatch }
            if ($Filter) { $params['Include'] = $Filter }
            if ($Recurse -or (Get-Item -LiteralPath $target).PSIsContainer) { $params['Recurse'] = $true }
            $matches = @(Select-String @params)
            if ($First -gt 0) { $matches = @($matches | Select-Object -First $First) }
            $matches | ForEach-Object { "$($_.Path):$($_.LineNumber):$($_.Line)" }
        }
    }
}
