#Requires -Version 7.0
<#
.SYNOPSIS
    Preview or delete stale local branches that are no longer attached to a worktree.

.PARAMETER IntoBranch
    Integration branch used for merged/patch-equivalence checks. Defaults to integrationBranch.

.PARAMETER Apply
    Delete candidates. Without it the script is preview-only.

.PARAMETER SkipFetchPrune
    Skip fetching and pruning remote refs first.

.PARAMETER ExcludePattern
    Protected branch patterns. Defaults to cleanup.protectedBranches from conventions.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$IntoBranch,
    [switch]$Apply,
    [switch]$SkipFetchPrune,
    [string[]]$ExcludePattern,
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$target = if ([string]::IsNullOrWhiteSpace($IntoBranch)) { [string]$conv.integrationBranch } else { $IntoBranch }
$patterns = if ($null -ne $ExcludePattern -and $ExcludePattern.Count -gt 0) { $ExcludePattern } else { @($conv.cleanup.protectedBranches | ForEach-Object { [string]$_ }) }
$remoteName = [string]$conv.remote

if (-not $SkipFetchPrune -and -not [string]::IsNullOrWhiteSpace($remoteName)) {
    if ($PSCmdlet.ShouldProcess($remoteName, 'Fetch and prune remote-tracking refs')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('fetch', '--prune', $remoteName)
    }
}

$records = Get-WorktreeRecords -RepoRoot $repo
$attached = @($records | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Branch) } | ForEach-Object { $_.Branch })
$branches = @((Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('for-each-ref', '--format=%(refname:short)', 'refs/heads')).Lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

$candidates = @()
foreach ($branch in $branches) {
    if ($attached -contains $branch) { continue }
    $protected = $false
    foreach ($pattern in $patterns) {
        if ($branch -like $pattern) { $protected = $true; break }
    }
    if ($protected) { continue }

    $merged = (Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('merge-base', '--is-ancestor', $branch, $target) -AllowFailure).ExitCode -eq 0
    $patchEquivalent = $false
    if (-not $merged -and $conv.cleanup.deletePatchEquivalent) {
        $cherry = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('cherry', $target, $branch) -AllowFailure
        if ($cherry.ExitCode -eq 0) {
            $notEquivalent = @($cherry.Lines | Where-Object { $_ -match '^\+' })
            $patchEquivalent = $notEquivalent.Count -eq 0
        }
    }
    if ($merged -or $patchEquivalent) {
        $candidates += [pscustomobject]@{ Branch = $branch; Merged = $merged; PatchEquivalent = $patchEquivalent }
    }
}

foreach ($candidate in $candidates) {
    if (-not $Apply) {
        Write-Output ("STALE|{0}|merged={1}|patch-equivalent={2}" -f $candidate.Branch, $candidate.Merged, $candidate.PatchEquivalent)
        continue
    }
    $deleteArgs = if ($candidate.Merged) { @('branch', '-d', $candidate.Branch) } else { @('branch', '-D', $candidate.Branch) }
    if ($PSCmdlet.ShouldProcess($candidate.Branch, 'Delete stale branch')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments $deleteArgs
        Write-Output ("DELETED|{0}" -f $candidate.Branch)
    }
}
if ($candidates.Count -eq 0) { Write-Output 'No stale branches found.' }
