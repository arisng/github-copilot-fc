<#
.SYNOPSIS
    Checks or applies every github guard wire script in this skill.
.DESCRIPTION
    Single upgrade entry point for consumer repos: runs the -Check or -Apply
    mode of each github preToolUse guard's wire script
    (wire-filing-guard.ps1, wire-pr-body-guard.ps1, wire-body-format-guard.ps1)
    and reports one verdict across them. Each child's output passes through
    unchanged, so MISSING / STALE / INSTALLED lines still name the guard.

    Run -Check on every issue-tracking run (SKILL.md, github tracker); when a
    skill upgrade adds or changes a guard the command reports MISSING or STALE
    and -Apply refreshes every wired copy and its hooks.json registration in
    one pass. Add a new guard's wire script to $guards here so existing repos
    pick it up through this single check.

    Scope follows each wire script: tracker github only (non-github trackers
    SKIP cleanly and exit 0). Exit codes: 0 all guards ok/wired/skipped,
    1 at least one guard missing, stale, or failed to wire, 2 unreadable input
    or mode misuse.
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-guards.ps1 -Check
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-guards.ps1 -Apply
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Check,
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'
if ($Apply -and $Check) { 'wire-guards: pass either -Apply or -Check'; exit 2 }
if (-not $Apply -and -not $Check) { 'wire-guards: pass -Apply or -Check'; exit 2 }

$root = if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    (Get-Location).Path
}
elseif ([System.IO.Path]::IsPathRooted($RepoRoot)) { $RepoRoot }
else { Join-Path (Get-Location).Path $RepoRoot }

$guards = @(
    'wire-filing-guard.ps1',
    'wire-pr-body-guard.ps1',
    'wire-body-format-guard.ps1'
)

$mode = if ($Apply) { '-Apply' } else { '-Check' }
$highest = 0
$failed = [System.Collections.Generic.List[string]]::new()
foreach ($guard in $guards) {
    $guardScript = Join-Path -Path $PSScriptRoot -ChildPath $guard
    if (-not (Test-Path -LiteralPath $guardScript)) {
        "wire-guards: ERROR bundled $guard missing beside this script"
        exit 2
    }
    & pwsh -NoProfile -File $guardScript $mode -RepoRoot $root
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        $failed.Add($guard)
        if ($code -gt $highest) { $highest = $code }
    }
}

if ($failed.Count -gt 0) {
    "wire-guards: FAILED $($failed.Count) of $($guards.Count) guard(s): $($failed -join ', ')"
    exit $highest
}
"wire-guards: OK all $($guards.Count) github guard(s)"
exit 0
