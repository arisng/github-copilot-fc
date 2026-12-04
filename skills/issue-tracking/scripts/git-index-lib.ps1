# Git index helpers shared by issue-tree.ps1 and render-issue-tree.ps1 - the -Fix
# pre-commit auto-refresh mode (retro 2026-12-01): each script regenerates its own
# artifact and stages it, so every consumer repo's hook runs the same policy
# instead of hand-rolling "regenerate, then git add" twice and getting it wrong.
# ASCII source, PS 5.1 compatible (same contract as the scripts that dot-source this).

function Test-GitIndexContext {
    # True only when git exists and the current directory IS the repo toplevel -
    # the same condition the render-membership filter trusts: from a subdir the
    # relative artifact path would stage a different path than the index the
    # -Check gates read.
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $false }
    $topRaw = @(git rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -ne 0 -or $topRaw.Count -eq 0) { return $false }
    $normTop = (([string]$topRaw[0]) -replace '/', '\').TrimEnd('\')
    $normCwd = ((Get-Location).Path -replace '/', '\').TrimEnd('\')
    return [string]::Equals($normCwd, $normTop, [StringComparison]::OrdinalIgnoreCase)
}

function Stage-Artifact {
    # Stage one regenerated artifact for the -Fix mode. Returns the suffix the
    # caller folds into its OK line: " - staged <rel>" or the skip notice when
    # this directory is not a git checkout. A staging FAILURE inside a checkout
    # prints one finding line and exits 1 - silently shipping the previous
    # artifact in the commit is exactly the stale-tree bug -Fix exists to kill.
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Label = 'issue-tree'
    )
    $rel = ($Path -replace '\\', '/')
    if (-not (Test-GitIndexContext)) {
        return " - no git checkout at this directory (wrote $rel without staging)"
    }
    git add -- $rel 2>$null
    if ($LASTEXITCODE -ne 0) {
        "$($Label): could not stage $rel - the commit would ship a stale artifact (run: git add -- $rel)"
        exit 1
    }
    return " - staged $rel"
}
