#Requires -Version 7.0
<#
.SYNOPSIS
    Rebase the current dirty branch onto its remote tracking branch with automatic stash/restore.

.PARAMETER Remote
    Remote name. Defaults to remote from conventions.

.PARAMETER KeepStashOnSuccess
    Keep the stash entry after a successful restore.

.PARAMETER IncludeIgnored
    Include ignored files when stashing.

.PARAMETER SkipStash
    Do not stash; use only for an already-clean working tree.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Remote,
    [switch]$KeepStashOnSuccess,
    [switch]$IncludeIgnored,
    [switch]$SkipStash,
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$remoteName = if ($PSBoundParameters.ContainsKey('Remote')) { $Remote } else { [string]$conv.remote }

$branch = (Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('branch', '--show-current') -AllowFailure).Text
if ([string]::IsNullOrWhiteSpace($branch)) { throw 'Not on a named branch; cannot infer an upstream.' }

$upstream = (Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('rev-parse', '--abbrev-ref', "$branch@{upstream}") -AllowFailure).Text
if ([string]::IsNullOrWhiteSpace($upstream)) {
    if ([string]::IsNullOrWhiteSpace($remoteName)) {
        throw "Branch '$branch' has no upstream and conventions configure no remote."
    }
    $upstream = "$remoteName/$($conv.integrationBranch)"
}
elseif (-not [string]::IsNullOrWhiteSpace($remoteName)) {
    $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('fetch', $remoteName) -AllowFailure
}

$status = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('status', '--porcelain')
$stashed = $false
if (-not $SkipStash -and -not [string]::IsNullOrWhiteSpace($status.Text)) {
    $stashArgs = @('stash', 'push', '--include-untracked', '-m', "dirty-rebase-$(Get-Date -Format 'yyyyMMdd-HHmmss')")
    if ($IncludeIgnored) { $stashArgs += '--all' }
    if ($PSCmdlet.ShouldProcess($repo, 'Stash local changes')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments $stashArgs
        $stashed = $true
    }
}

$restoreError = $null
try {
    if ($PSCmdlet.ShouldProcess($repo, "Rebase '$branch' onto '$upstream'")) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('rebase', $upstream)
    }
}
finally {
    if ($stashed) {
        if ($PSCmdlet.ShouldProcess($repo, 'Restore stashed changes')) {
            $restoreAction = if ($KeepStashOnSuccess) { 'apply' } else { 'pop' }
            $popResult = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('stash', $restoreAction) -AllowFailure
            if ($popResult.ExitCode -ne 0) {
                $restoreError = "Stash restore conflicted; the stash entry was kept. Resolve conflicts and run 'git stash pop'.`n$($popResult.Text)"
            }
        }
    }
}
if ($restoreError) { throw $restoreError }

[pscustomobject]@{
    Branch = $branch
    Upstream = $upstream
    Stashed = $stashed
    Remote = $remoteName
}
