<#
.SYNOPSIS
    Deterministically wires the issue-tree drift guard into a consumer repo's
    pre-push hook (the shared bootstrap contract for github tree snapshots).

.DESCRIPTION
    Offline `issue-tree.ps1 -Check` and `render-issue-tree.ps1 -Check` cannot
    observe remote issue closes. This script installs a managed, idempotent
    block into the repo's active pre-push hook so a committed tree.md cannot
    drift from GitHub's live issue states without failing the push. It is
    called by `issue-tracker-init.ps1 -Apply` on first use and can be re-run on
    existing repos; `-Check` verifies the wiring offline (suitable for a lint
    task). Existing hook content outside the managed block is preserved.

    Exit codes: 0 wired/ok/skipped, 1 wiring missing or invalid, 2 unreadable input.

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-drift-guard.ps1 -Apply
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-drift-guard.ps1 -Check
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Check,
    [string]$HookPath
)

$ErrorActionPreference = 'Stop'
if ($Apply -and $Check) { 'wire-drift-guard: pass either -Apply or -Check'; exit 2 }
if (-not $Apply -and -not $Check) { 'wire-drift-guard: pass -Apply or -Check'; exit 2 }

$manifestRel = '.issues/issue-tracker.json'
$manifestPath = Join-Path -Path (Get-Location).Path -ChildPath $manifestRel
if (-not (Test-Path -LiteralPath $manifestPath)) {
    "wire-drift-guard: ERROR manifest missing at $manifestRel - run issue-tracker-init.ps1 -Apply first"
    exit 2
}
try { $m = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { "wire-drift-guard: ERROR $manifestRel is not valid JSON"; exit 2 }
if ($m.tracker -ne 'github' -or $m.treeSource -ne 'github') {
    "wire-drift-guard: SKIP (tracker=$($m.tracker), treeSource=$($m.treeSource); github tree source required)"
    exit 0
}

$block = @'
# >>> issue-tracking drift guard (managed) >>>
# Wired by wire-drift-guard.ps1; verifies the committed issue tree against GitHub.
if ! pwsh -NoProfile -File "$HOME/.agents/skills/issue-tracking/scripts/check-github-tree-drift.ps1" </dev/null; then
  echo "pre-push: issue tree is stale relative to GitHub - run sync-github-tree.ps1, render-issue-tree.ps1 and commit both artifacts" >&2
  exit 1
fi
# <<< issue-tracking drift guard (managed) <<<
'@.TrimEnd() -replace "`r`n", "`n"

$blockRe = '(?ms)^# >>> issue-tracking drift guard \(managed\) >>>\r?\n.*?^# <<< issue-tracking drift guard \(managed\) <<<\r?\n?'

$root = (Get-Location).Path
$resolved = ''
if (-not [string]::IsNullOrWhiteSpace($HookPath)) {
    $resolved = if ([IO.Path]::IsPathRooted($HookPath)) { $HookPath } else { Join-Path $root $HookPath }
}
else {
    # A manifest written into a plain directory (hermetic fixtures, non-git
    # installs) has no hook to wire; a real checkout always has .git and any
    # failure there is a hard error.
    if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) {
        'wire-drift-guard: SKIP (not a git checkout - run -Apply inside the repo to wire the pre-push guard)'
        exit 0
    }
    # Select-Object -First stops the native pipeline early, so $LASTEXITCODE is
    # unreliable here; the resolved path is the evidence that git succeeded.
    $gitHookRel = (& git rev-parse --git-path hooks/pre-push 2>$null | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($gitHookRel)) {
        'wire-drift-guard: ERROR not a git checkout (git rev-parse --git-path failed)'
        exit 2
    }
    $resolved = if ([IO.Path]::IsPathRooted($gitHookRel)) { $gitHookRel } else { Join-Path $root $gitHookRel }
    $hooksDir = (& git config --get core.hooksPath 2>$null | Select-Object -First 1)
    if (-not [string]::IsNullOrWhiteSpace($hooksDir)) {
        $resolved = Join-Path $root (($hooksDir.Trim() -replace '[/\\]+$', '') + '/pre-push')
    }
}
$relPath = if ($resolved.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
    $resolved.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/'
}
else { $resolved }

$existing = ''
if (Test-Path -LiteralPath $resolved) {
    $existing = (Get-Content -LiteralPath $resolved -Raw -Encoding UTF8) -replace "`r`n", "`n"
}
$withoutBlock = ($existing -replace $blockRe, '').TrimEnd("`n")

if ($Check) {
    if ($existing -notmatch $blockRe) {
        "wire-drift-guard: MISSING $relPath (run wire-drift-guard.ps1 -Apply)"
        exit 1
    }
    "wire-drift-guard: OK $relPath"
    exit 0
}

$content = if ([string]::IsNullOrWhiteSpace($withoutBlock)) { "#!/bin/sh`n" + $block + "`n" }
           else { $withoutBlock + "`n`n" + $block + "`n" }
$parent = Split-Path -Parent $resolved
if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
[System.IO.File]::WriteAllText($resolved, $content, [System.Text.UTF8Encoding]::new($false))
if ($env:OS -ne 'Windows_NT') { & chmod +x $resolved 2>$null }
"wire-drift-guard: INSTALLED $relPath"
exit 0
