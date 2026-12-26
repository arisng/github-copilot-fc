#Requires -Version 7.0
<#
.SYNOPSIS
    Enumerate worktrees with branch, status, and issue references.

.PARAMETER BaseRef
    Ref used for comparison. Defaults to '<remote>/<integrationBranch>' when a
    remote is configured, otherwise integrationBranch.

.PARAMETER OutputFormat
    json, table, or porcelain.

.PARAMETER IncludeChangedPaths
    Include changed and status paths in JSON or porcelain output.
#>
[CmdletBinding()]
param(
    [string]$BaseRef,

    [ValidateSet('json', 'table', 'porcelain')]
    [string]$OutputFormat = 'json',

    [switch]$IncludeChangedPaths,

    [switch]$Compress,

    [string]$RepoRoot,

    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$remote = [string]$conv.remote
$comparisonBase = if (-not [string]::IsNullOrWhiteSpace($BaseRef)) {
    $BaseRef
} elseif (-not [string]::IsNullOrWhiteSpace($remote)) {
    "$remote/$($conv.integrationBranch)"
} else {
    [string]$conv.integrationBranch
}
if ($Compress -and $OutputFormat -ne 'json') { throw '-Compress is only supported with -OutputFormat json.' }

function Get-IssueNumbers {
    param([string]$Messages)
    $pattern = [regex]'(?mi)^\s*(?:Refs|Fix(?:es)?|Close(?:s|d)?|Resolve(?:s|d)?)\s*:\s*#(?<number>\d+)\b'
    $set = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($match in $pattern.Matches($Messages)) { $null = $set.Add([int]$match.Groups['number'].Value) }
    return @($set | Sort-Object)
}

$records = Get-WorktreeRecords -RepoRoot $repo
$output = [ordered]@{
    GeneratedAt = [DateTimeOffset]::UtcNow.ToString('o')
    RepositoryRoot = $repo
    ComparisonBaseRef = $comparisonBase
    WorktreeCount = $records.Count
    Worktrees = @()
}

foreach ($record in $records) {
    $statusResult = Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('status', '--porcelain=v1', '--untracked-files=all') -AllowFailure
    $statusLines = @($statusResult.Lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $baseCheck = Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('rev-parse', '--verify', $comparisonBase) -AllowFailure
    $reachable = $baseCheck.ExitCode -eq 0
    $ahead = 0
    $changed = @()
    $messages = ''
    if ($reachable) {
        $mergeBase = (Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('merge-base', 'HEAD', $comparisonBase)).Text
        $ahead = [int](Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('rev-list', '--count', "$mergeBase..HEAD")).Text
        $changed = @((Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('diff', '--name-only', "$mergeBase..HEAD")).Lines | Where-Object { $_ })
        $messages = (Invoke-WorktreeGit -WorkingDirectory $record.Path -Arguments @('log', '--format=%B', "$mergeBase..HEAD")).Text
    }
    $item = [ordered]@{
        Path = $record.Path
        IsMainWorktree = [bool]$record.IsMain
        Branch = $record.Branch
        Head = $record.Head
        IsDetached = [bool]$record.IsDetached
        IsLocked = [bool]$record.IsLocked
        WorkingTree = [pscustomobject]@{
            HasUncommittedChanges = $statusLines.Count -gt 0
            EntryCount = $statusLines.Count
        }
        Comparison = [pscustomobject]@{
            BaseRef = $comparisonBase
            BaseRefReachable = $reachable
            CommitCountAhead = $ahead
            ChangedPathCount = $changed.Count
        }
        GitHubIssues = @(Get-IssueNumbers -Messages $messages | ForEach-Object { [pscustomobject]@{ Number = $_ } })
    }
    if ($IncludeChangedPaths) {
        $item.Comparison | Add-Member -NotePropertyName ChangedPaths -NotePropertyValue $changed
        $item.WorkingTree | Add-Member -NotePropertyName StatusLines -NotePropertyValue $statusLines
    }
    $output.Worktrees += [pscustomobject]$item
}

switch ($OutputFormat) {
    'json' { $output | ConvertTo-Json -Depth 16 -Compress:$Compress }
    'table' {
        $rows = $output.Worktrees | ForEach-Object {
            [pscustomobject][ordered]@{
                Worktree = if ($_.IsMainWorktree) { '(main)' } else { Split-Path $_.Path -Leaf }
                Branch = if ([string]::IsNullOrWhiteSpace($_.Branch)) { '(detached)' } else { $_.Branch }
                Status = if ($_.WorkingTree.HasUncommittedChanges) { 'dirty' } else { 'clean' }
                Ahead = if ($_.Comparison.BaseRefReachable) { $_.Comparison.CommitCountAhead } else { '?' }
                Issues = if (@($_.GitHubIssues).Count -eq 0) { '-' } else { @($_.GitHubIssues | ForEach-Object { "#$($_.Number)" }) -join ', ' }
            }
        }
        $rows | Format-Table -AutoSize | Out-String -Width 4096
    }
    'porcelain' {
        foreach ($worktree in $output.Worktrees) {
            "worktree $($worktree.Path)"
            "HEAD $($worktree.Head)"
            if ([string]::IsNullOrWhiteSpace($worktree.Branch)) { 'detached' } else { "branch refs/heads/$($worktree.Branch)" }
            "is-main $($worktree.IsMainWorktree.ToString().ToLowerInvariant())"
            "status $(if ($worktree.WorkingTree.HasUncommittedChanges) { 'dirty' } else { 'clean' })"
            "base-ref $($worktree.Comparison.BaseRef)"
            "base-ref-reachable $($worktree.Comparison.BaseRefReachable.ToString().ToLowerInvariant())"
            "ahead $($worktree.Comparison.CommitCountAhead)"
            foreach ($issue in $worktree.GitHubIssues) { "issue #$($issue.Number)" }
            if ($IncludeChangedPaths) {
                foreach ($changedPath in $worktree.Comparison.ChangedPaths) { "changed-path $changedPath" }
                foreach ($statusLine in $worktree.WorkingTree.StatusLines) { "status-line $statusLine" }
            }
            ''
        }
    }
}
