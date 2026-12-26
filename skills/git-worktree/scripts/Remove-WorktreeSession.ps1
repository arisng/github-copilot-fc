#Requires -Version 7.0
<#
.SYNOPSIS
    Remove a linked worktree and optionally delete its local branch.

.PARAMETER WorktreePath
    Registered worktree path. Mutually exclusive with -Branch.

.PARAMETER Branch
    Branch attached to a registered worktree.

.PARAMETER BaseBranch
    Branch used to check whether -DeleteBranch is safe. Defaults to integrationBranch.

.PARAMETER DeleteBranch
    Delete the local branch after removing the worktree.

.PARAMETER Force
    Pass --force to worktree removal and -D to branch deletion.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorktreePath,

    [string]$Branch,

    [switch]$DeleteBranch,

    [switch]$Force,

    [string]$BaseBranch,

    [string]$RepoRoot,

    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$base = if ([string]::IsNullOrWhiteSpace($BaseBranch)) { [string]$conv.integrationBranch } else { $BaseBranch }

if ([string]::IsNullOrWhiteSpace($WorktreePath) -and [string]::IsNullOrWhiteSpace($Branch)) {
    throw 'Pass -WorktreePath or -Branch.'
}
if (-not [string]::IsNullOrWhiteSpace($WorktreePath) -and -not [string]::IsNullOrWhiteSpace($Branch)) {
    throw 'Pass either -WorktreePath or -Branch, not both.'
}

$records = Get-WorktreeRecords -RepoRoot $repo
$selected = $null
if (-not [string]::IsNullOrWhiteSpace($Branch)) {
    $selected = $records | Where-Object { $_.Branch -eq $Branch -and -not $_.IsMain } | Select-Object -First 1
}
else {
    $fullTarget = [IO.Path]::GetFullPath($WorktreePath)
    $selected = $records | Where-Object { -not $_.IsMain -and [IO.Path]::GetFullPath($_.Path) -eq $fullTarget } | Select-Object -First 1
}
if ($null -eq $selected) {
    $identifier = if ($Branch) { "branch '$Branch'" } else { "path '$WorktreePath'" }
    throw "No linked worktree found for $identifier."
}

$resolvedBranch = [string]$selected.Branch
if ($DeleteBranch -and -not $Force -and -not [string]::IsNullOrWhiteSpace($resolvedBranch)) {
    $ancestor = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('merge-base', '--is-ancestor', $resolvedBranch, $base) -AllowFailure
    if ($ancestor.ExitCode -ne 0) {
        throw "Branch '$resolvedBranch' is not merged into '$base'. Re-run with -Force only if you intend to discard it."
    }
}

$removeArguments = if ($Force) { @('worktree', 'remove', '--force', $selected.Path) } else { @('worktree', 'remove', $selected.Path) }
if ($PSCmdlet.ShouldProcess($selected.Path, 'Remove linked worktree')) {
    $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments $removeArguments
    if ($conv.integration.pruneAfterRemove) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('worktree', 'prune')
    }
}
if ($DeleteBranch -and -not [string]::IsNullOrWhiteSpace($resolvedBranch)) {
    $deleteArguments = if ($Force) { @('branch', '-D', $resolvedBranch) } else { @('branch', '-d', $resolvedBranch) }
    if ($PSCmdlet.ShouldProcess($resolvedBranch, 'Delete local branch')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments $deleteArguments
    }
}

[pscustomobject]@{
    Branch = $resolvedBranch
    WorktreePath = $selected.Path
    DeletedBranch = [bool]$DeleteBranch
    Forced = [bool]$Force
}
