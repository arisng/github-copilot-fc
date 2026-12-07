<#
.SYNOPSIS
    Assert that HEAD and its upstream share a merge base.
.DESCRIPTION
    A history rewrite (`git commit-tree` / `git update-ref`) severs HEAD from
    its upstream when the rebuilt chain forgets to parent its first commit onto
    the original base. The result is two unrelated histories: every
    merge-base-based check degrades, and the version-bump gate fails with an
    unreadable reason (retro 2026-12-06, where a repair pass cost a full 278 s
    gate run to discover it).

    Passing states, all normal:
      - no upstream configured       (nothing to anchor against)
      - no commits yet
      - the upstream ref is not fetched locally
      - HEAD descends from the upstream
      - HEAD and the upstream share some ancestor (the ordinary unpushed-ahead
        state, where the upstream is legitimately NOT an ancestor of HEAD)

    The only failure is a MISSING merge base: proof that the histories are
    unrelated, which a rewrite caused.
.PARAMETER RepoRoot
    Repository to inspect. Defaults to the current directory.
.PARAMETER Upstream
    Upstream ref to anchor against. Defaults to the current branch's
    configured upstream (`@{u}`).
.EXAMPLE
    pwsh -NoProfile -File scripts/workspace/check-history-integrity.ps1
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path,
    [string]$Upstream
)

$ErrorActionPreference = 'Stop'

function Get-Git {
    param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
    $out = @(& git -C $RepoRoot @Arguments 2>$null | ForEach-Object { "$_" })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $out }
}

if (-not $Upstream) {
    $r = Get-Git rev-parse --abbrev-ref --symbolic-full-name '@{u}'
    if ($r.Code -ne 0 -or -not $r.Lines) {
        Write-Output '[PASS] history: no upstream configured - nothing to anchor against'
        exit 0
    }
    $Upstream = $r.Lines[0]
}

$head = Get-Git rev-parse --verify --quiet 'HEAD'
if ($head.Code -ne 0 -or -not $head.Lines) {
    Write-Output '[PASS] history: no commits yet'
    exit 0
}

$up = Get-Git rev-parse --verify --quiet "$Upstream^{commit}"
if ($up.Code -ne 0 -or -not $up.Lines) {
    Write-Output "[PASS] history: $Upstream has no local ref (not fetched)"
    exit 0
}
$upSha = $up.Lines[0]

$isAnc = Get-Git merge-base --is-ancestor $upSha 'HEAD'
if ($isAnc.Code -eq 0) {
    Write-Output "[PASS] history: HEAD descends from $Upstream"
    exit 0
}

# Legitimate while ahead: an ancestor exists but the upstream tip does not
# precede HEAD. Only the absence of any ancestor proves severance.
$mb = Get-Git merge-base $upSha 'HEAD'
if ($mb.Code -eq 0 -and $mb.Lines) {
    $short = $mb.Lines[0].Substring(0, 7)
    Write-Output "[PASS] history: HEAD and $Upstream share ancestor $short"
    exit 0
}

$upShort = $upSha.Substring(0, 7)
Write-Output "[FAIL] history: HEAD shares no ancestor with $Upstream - the rewritten chain's first commit no longer parents onto the original base. Redo the rewrite anchoring it with: git commit-tree <tree> -p $upShort"
exit 1
