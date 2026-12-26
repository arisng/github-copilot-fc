#Requires -Version 7.0
<#
.SYNOPSIS
    Integrate a worktree branch into the target branch, then clean up.

.DESCRIPTION
    Fetches, updates the target branch, merges the worktree branch using the
    configured merge mode, aborts a failed merge when configured, removes the
    worktree, and deletes the local branch. Conventions come from the effective
    repo manifest merged over skill defaults.

.PARAMETER WorktreePath
    Registered worktree to integrate. Mutually exclusive with -Branch.

.PARAMETER Branch
    Branch attached to a registered worktree.

.PARAMETER IntoBranch
    Target branch. Defaults to integrationBranch from conventions.

.PARAMETER Remote
    Remote for fetch. Defaults to remote from conventions. Empty skips fetch.

.PARAMETER SkipCleanCheck
    Skip the clean working-tree checks.

.PARAMETER SkipFetch
    Skip fetching before updating the target branch.

.PARAMETER Push
    Push the target branch after merging.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorktreePath,

    [string]$Branch,

    [string]$IntoBranch,

    [string]$Remote,

    [switch]$SkipCleanCheck,

    [switch]$SkipFetch,

    [switch]$Push,

    [string]$RepoRoot,

    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$target = if ([string]::IsNullOrWhiteSpace($IntoBranch)) { [string]$conv.integrationBranch } else { $IntoBranch }
$remoteName = if ($PSBoundParameters.ContainsKey('Remote')) { $Remote } else { [string]$conv.remote }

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
    if ($null -eq $selected) { throw "No linked worktree found for branch '$Branch'." }
}
else {
    $fullTarget = [IO.Path]::GetFullPath($WorktreePath)
    $selected = $records | Where-Object { -not $_.IsMain -and [IO.Path]::GetFullPath($_.Path) -eq $fullTarget } | Select-Object -First 1
    if ($null -eq $selected) { throw "No registered linked worktree found at '$WorktreePath'." }
}
if (-not (Test-Path -LiteralPath $selected.Path)) { throw "Worktree directory does not exist: $($selected.Path)" }
$resolvedBranch = [string]$selected.Branch
if ([string]::IsNullOrWhiteSpace($resolvedBranch)) { throw "Worktree '$($selected.Path)' is detached and has no branch to integrate." }

if ($conv.integration.requireClean -and -not $SkipCleanCheck) {
    $primaryStatus = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('status', '--porcelain')
    if (-not [string]::IsNullOrWhiteSpace($primaryStatus.Text)) {
        throw "Primary repo has local changes. Commit, stash, or clean them before integrating.`n$($primaryStatus.Lines -join [Environment]::NewLine)"
    }
    $worktreeStatus = Invoke-WorktreeGit -WorkingDirectory $selected.Path -Arguments @('status', '--porcelain')
    if (-not [string]::IsNullOrWhiteSpace($worktreeStatus.Text)) {
        throw "Worktree '$($selected.Path)' is dirty. Commit or stash changes first, or use -SkipCleanCheck."
    }
}

$currentBranch = (Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('branch', '--show-current') -AllowFailure).Text
if ($currentBranch -eq $resolvedBranch) {
    throw "Cannot integrate: the repository is currently on branch '$resolvedBranch'. Switch to '$target' first."
}

if (-not $SkipFetch -and $conv.integration.fetchBeforeMerge -and -not [string]::IsNullOrWhiteSpace($remoteName)) {
    if ($PSCmdlet.ShouldProcess($remoteName, 'Fetch latest refs')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('fetch', $remoteName)
    }
}

if ($PSCmdlet.ShouldProcess($target, 'Update target branch')) {
    $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('checkout', $target)
    if (-not $SkipFetch -and $conv.integration.fastForwardTarget -and -not [string]::IsNullOrWhiteSpace($remoteName)) {
        $tracking = "$remoteName/$target"
        if (Test-WorktreeGitRef -RepoRoot $repo -RefName "refs/remotes/$remoteName/$target") {
            $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('merge', '--ff-only', $tracking)
        }
    }
}

$mergeMode = [string]$conv.integration.mergeMode
$mergeArguments = switch ($mergeMode) {
    'Merge' { @('merge', '--no-edit', $resolvedBranch) }
    'NoFastForward' { @('merge', '--no-ff', '--no-edit', $resolvedBranch) }
    'FastForwardOnly' { @('merge', '--ff-only', $resolvedBranch) }
    default { throw "Unsupported integration.mergeMode '$mergeMode'." }
}
if ($PSCmdlet.ShouldProcess($target, "Merge '$resolvedBranch' using $mergeMode")) {
    $mergeResult = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments $mergeArguments -AllowFailure
    if ($mergeResult.ExitCode -ne 0) {
        if ($conv.integration.abortFailedMerge) {
            $gitDir = (Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('rev-parse', '--absolute-git-dir') -AllowFailure).Text
            if (-not [string]::IsNullOrWhiteSpace($gitDir) -and (Test-Path -LiteralPath (Join-Path $gitDir 'MERGE_HEAD'))) {
                $abortResult = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('merge', '--abort') -AllowFailure
                if ($abortResult.ExitCode -eq 0) {
                    throw "Merge failed and was aborted; '$target' is unchanged. Resolve the cause, then retry.`n$($mergeResult.Text)"
                }
            }
        }
        throw "Merge failed. Resolve conflicts, then retry.`n$($mergeResult.Text)"
    }
}

if ($conv.integration.removeWorktree) {
    if ($PSCmdlet.ShouldProcess($selected.Path, 'Remove linked worktree')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('worktree', 'remove', $selected.Path)
        if ($conv.integration.pruneAfterRemove) {
            $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('worktree', 'prune')
        }
    }
}

if ($conv.integration.deleteBranch) {
    if ($PSCmdlet.ShouldProcess($resolvedBranch, 'Delete local branch')) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('branch', '-d', $resolvedBranch)
    }
}

if ($Push -and -not [string]::IsNullOrWhiteSpace($remoteName)) {
    if ($PSCmdlet.ShouldProcess($remoteName, "Push '$target'")) {
        $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('push', $remoteName, $target)
    }
}

[pscustomobject]@{
    Branch = $resolvedBranch
    WorktreePath = $selected.Path
    TargetBranch = $target
    MergeMode = $mergeMode
    Removed = [bool]$conv.integration.removeWorktree
    DeletedBranch = [bool]$conv.integration.deleteBranch
    Pushed = [bool]$Push
}
