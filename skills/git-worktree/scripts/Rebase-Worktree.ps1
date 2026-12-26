#Requires -Version 7.0
<#
.SYNOPSIS
    Rebase a worktree branch onto the latest integration branch with automatic stash/restore.

.PARAMETER WorktreePath
    Worktree to rebase. Defaults to the current directory's git root.

.PARAMETER IntegrationBranch
    Branch name without remote prefix. Defaults to integrationBranch.

.PARAMETER Remote
    Remote name. Defaults to remote.

.PARAMETER KeepStashOnSuccess
    Keep the stash entry after a successful restore.

.PARAMETER IncludeIgnored
    Include ignored files when stashing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorktreePath,
    [string]$IntegrationBranch,
    [string]$Remote,
    [switch]$KeepStashOnSuccess,
    [switch]$IncludeIgnored,
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$remoteName = if ($PSBoundParameters.ContainsKey('Remote')) { $Remote } else { [string]$conv.remote }
$targetBranch = if ([string]::IsNullOrWhiteSpace($IntegrationBranch)) { [string]$conv.integrationBranch } else { $IntegrationBranch }

$target = if ([string]::IsNullOrWhiteSpace($WorktreePath)) { $repo } else { (Resolve-Path -LiteralPath $WorktreePath -ErrorAction Stop).Path }
$records = Get-WorktreeRecords -RepoRoot $repo
$fullTarget = [IO.Path]::GetFullPath($target)
$record = $records | Where-Object { [IO.Path]::GetFullPath($_.Path) -eq $fullTarget } | Select-Object -First 1
if ($null -eq $record) { throw "'$target' is not a registered git worktree." }
if ($record.IsDetached -or [string]::IsNullOrWhiteSpace($record.Branch)) { throw "Worktree '$target' is detached; check out a branch before rebasing." }

$status = Invoke-WorktreeGit -WorkingDirectory $target -Arguments @('status', '--porcelain')
$stashed = $false
if (-not [string]::IsNullOrWhiteSpace($status.Text)) {
    $stashArgs = @('stash', 'push', '--include-untracked', '-m', "worktree-rebase-$(Get-Date -Format 'yyyyMMdd-HHmmss')")
    if ($IncludeIgnored) { $stashArgs += '--all' }
    if ($PSCmdlet.ShouldProcess($target, 'Stash local changes')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $target -Arguments $stashArgs
        $stashed = $true
    }
}

$restoreError = $null
try {
    if ($PSCmdlet.ShouldProcess($target, 'Fetch and rebase onto integration branch')) {
        if (-not [string]::IsNullOrWhiteSpace($remoteName)) {
            $null = Invoke-WorktreeGit -WorkingDirectory $target -Arguments @('fetch', $remoteName)
            $rebaseTarget = "$remoteName/$targetBranch"
            if (-not (Test-WorktreeGitRef -RepoRoot $repo -RefName "refs/remotes/$remoteName/$targetBranch")) {
                throw "Remote tracking ref '$rebaseTarget' does not exist after fetch."
            }
        }
        else {
            $rebaseTarget = $targetBranch
            if (-not (Test-WorktreeGitRef -RepoRoot $repo -RefName "refs/heads/$targetBranch")) {
                throw "Local branch '$targetBranch' does not exist."
            }
        }
        $null = Invoke-WorktreeGit -WorkingDirectory $target -Arguments @('rebase', $rebaseTarget)
    }
}
finally {
    if ($stashed) {
        if ($PSCmdlet.ShouldProcess($target, 'Restore stashed changes')) {
            $restoreAction = if ($KeepStashOnSuccess) { 'apply' } else { 'pop' }
            $popResult = Invoke-WorktreeGit -WorkingDirectory $target -Arguments @('stash', $restoreAction) -AllowFailure
            if ($popResult.ExitCode -ne 0) {
                $restoreError = "Stash restore conflicted; the stash entry was kept. Resolve conflicts in '$target' and run 'git stash pop' after cleanup.`n$($popResult.Text)"
            }
        }
    }
}
if ($restoreError) { throw $restoreError }

[pscustomobject]@{
    WorktreePath = $target
    Branch = $record.Branch
    IntegrationBranch = $targetBranch
    Stashed = $stashed
    Remote = $remoteName
}
