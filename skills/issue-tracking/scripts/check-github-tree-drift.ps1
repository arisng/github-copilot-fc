<#
.SYNOPSIS
    Online drift check for a github + treeSource: github snapshot.

.DESCRIPTION
    `issue-tree.ps1 -Check` and `render-issue-tree.ps1 -Check` are offline
    self-consistency checks: they prove tree.html matches tree.md, but cannot
    see that an issue was closed on GitHub (by `gh issue close` or a PR's
    "Closes #N"). This script compares the committed snapshot rows against
    GitHub's live issue states so a remote close cannot leave the committed
    tree and rendered view stale.

    Skips cleanly (exit 0) for repos without a github tree source; fails closed
    (exit 2) on an unreadable manifest, tree, fixture, or gh auth/network error
    - never reports "in sync" when the live state could not be read.

    Exit codes: 0 in sync or skipped, 1 drift, 2 unreadable input.

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/check-github-tree-drift.ps1
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/check-github-tree-drift.ps1 -FromJson fixture.json
#>
[CmdletBinding()]
param(
    [string]$FromJson,
    [string]$TreeFile,
    [string]$Repo
)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-template-lib.ps1')

$manifestRel = '.issues/issue-tracker.json'
$manifestPath = Join-Path -Path (Get-Location).Path -ChildPath $manifestRel
if (-not (Test-Path -LiteralPath $manifestPath)) {
    "drift-check: ERROR manifest missing at $manifestRel"
    exit 2
}
try {
    $m = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
}
catch {
    "drift-check: ERROR $manifestRel is not valid JSON: $($_.Exception.Message)"
    exit 2
}
if ($m.tracker -ne 'github' -or $m.treeSource -ne 'github') {
    "drift-check: SKIP (tracker=$($m.tracker), treeSource=$($m.treeSource); github tree source required)"
    exit 0
}

$treeRel = if (-not [string]::IsNullOrWhiteSpace($TreeFile)) { $TreeFile } elseif ($m.treeFile) { $m.treeFile } else { '.issues/tree.md' }
$repoName = if (-not [string]::IsNullOrWhiteSpace($Repo)) { $Repo } elseif ($m.repo) { $m.repo } else { '' }
if ([string]::IsNullOrWhiteSpace($repoName)) {
    "drift-check: ERROR manifest has no 'repo' key"
    exit 2
}
$treePath = Join-Path -Path (Get-Location).Path -ChildPath $treeRel
if (-not (Test-Path -LiteralPath $treePath)) {
    "drift-check: ERROR tree snapshot missing at $treeRel"
    exit 2
}

$themeRe = '^## THEME\|([^|]*)\|([^|]*)\|([^|]*)\|(.*)$'
$issueRe = '^- (\d{4})\|[^|]*\|[^|]*\|[^|]*\|([^|]*)\|(.*)$'
$rows = @()
foreach ($line in (Get-Content -LiteralPath $treePath -Encoding UTF8)) {
    if ($line -match $themeRe) {
        $tid = $Matches[1]; $tstatus = $Matches[3].Trim(); $ttitle = $Matches[4].Trim()
        # Synthetic sections (e.g. the unthemed bucket, id 'no-theme') are not
        # GitHub issues - there is no live state to compare them against.
        if ($tid -match '^\d{4}$') {
            $rows += [pscustomobject]@{ Id = [int]$tid; Status = $tstatus; Title = $ttitle }
        }
        continue
    }
    $im = $line -match $issueRe
    if ($im) {
        $rows += [pscustomobject]@{ Id = [int]$Matches[1]; Status = $Matches[2].Trim(); Title = $Matches[3].Trim() }
    }
}
if ($rows.Count -eq 0) {
    "drift-check: ERROR no theme or issue rows in $treeRel"
    exit 2
}

function Normalize-Title([string]$Value) {
    return ([string]$Value -replace '[\x00-\x1f\x7f]+', ' ' -replace '\s+', ' ').Trim()
}

function Get-LiveIssues([string]$RepoName, [string]$Fixture) {
    $items = @()
    if (-not [string]::IsNullOrWhiteSpace($Fixture)) {
        if (-not (Test-Path -LiteralPath $Fixture)) { throw "fixture missing: $Fixture" }
        $raw = Get-Content -LiteralPath $Fixture -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw -is [array]) { $items = @($raw) }
        elseif ($null -ne $raw.issues) { $items = @($raw.issues) }
        else { throw 'fixture has no issues[] array' }
    }
    else {
        for ($page = 1; $page -le 20; $page++) {
            $stdout = & gh api "repos/$RepoName/issues?state=all&per_page=100&page=$page" 2>$null
            if ($LASTEXITCODE -ne 0) { throw "gh api failed (exit $LASTEXITCODE) - check gh auth and network" }
            $arr = @(($stdout | Out-String) | ConvertFrom-Json)
            $items += $arr
            if ($arr.Count -lt 100) { break }
        }
    }
    $map = @{}
    foreach ($item in $items) {
        if ($null -ne $item.pull_request) { continue } # /issues also returns PRs
        $n = 0
        if (-not [int]::TryParse([string]$item.number, [ref]$n)) { continue }
        $map[$n] = [pscustomobject]@{
            State       = ([string]$item.state).ToLowerInvariant()
            StateReason = ([string]$item.state_reason).ToLowerInvariant()
            Title       = ([string]$item.title).Trim()
        }
    }
    return $map
}

try { $live = Get-LiveIssues -RepoName $repoName -Fixture $FromJson }
catch { "drift-check: ERROR $($_.Exception.Message)"; exit 2 }

$problems = @()
$seen = @{}
foreach ($r in $rows) {
    if ($seen.ContainsKey($r.Id)) { $problems += "#$($r.Id): duplicate row in the tree snapshot"; continue }
    $seen[$r.Id] = $true
    if (-not $live.ContainsKey($r.Id)) { $problems += "#$($r.Id): in the tree but not in GitHub issues"; continue }
    $actual = $live[$r.Id]
    $expected = if ($issueSettledStatus -contains $r.Status.ToLowerInvariant()) { 'closed' } else { 'open' }
    if ($actual.State -ne $expected) {
        $reason = if ($actual.StateReason) { " ($($actual.StateReason))" } else { '' }
        $problems += "#$($r.Id): tree=$($r.Status) ($expected) vs GitHub=$($actual.State)$reason"
    }
    if ((Normalize-Title $r.Title) -ne (Normalize-Title $actual.Title)) {
        $problems += "#$($r.Id): title differs - tree `"$(Normalize-Title $r.Title)`" vs GitHub `"$(Normalize-Title $actual.Title)`""
    }
}

"# Issue-tree live drift ($repoName)"
"snapshot: $treeRel ($($rows.Count) rows), GitHub: $($live.Count) issue(s)"
foreach ($p in $problems) { "DRIFT  $p" }
$outside = @($live.Keys | Where-Object { -not $seen.ContainsKey($_) })
if ($outside.Count -gt 0) {
    "note: $($outside.Count) live issue(s) outside the tree snapshot (membership/lookback)"
}
if ($problems.Count -gt 0) {
    'RESULT: stale - run sync-github-tree.ps1, render-issue-tree.ps1, then commit both artifacts'
    exit 1
}
'RESULT: in sync'
exit 0
