<#
.SYNOPSIS
  Local CI for a home repo: the only build gate, no cloud CI.
.DESCRIPTION
  -Staged validates exactly the report and glossary content staged for commit
  and refuses when a staged file is stale against the working tree, so the
  validated bytes are the committed bytes. Default mode validates every
  tracked report for a full local run. Validation is Test-DailyReport.ps1
  from the daily-report skill - repo-level at .github/skills/daily-report -
  and, when the session-coverage receipt (sessions/<yymmdd>/coverage.json)
  exists on this checkout, with that receipt too: a receipt that is present
  must be complete, with no missed in-scope session and a transcript per
  in-scope session. The receipt is git-ignored, so a fresh clone validates
  report and glossary only and stays green. A glossary change revalidates
  every report beside it, because report-to-canonical consistency binds them.
  A commit that touches neither reports nor glossary passes without a
  validator run.

  Every run also checks the AGENTS.md "Other Repos" pointers: each bullet
  must carry a local path and a well-formed "Clone from" URL - either half
  missing or a malformed URL fails the build, while a path absent on this
  machine only warns (paths are machine-specific; clone if missing).
.EXAMPLE
  pwsh -NoProfile -File scripts/local-ci.ps1
.EXAMPLE
  pwsh -NoProfile -File scripts/local-ci.ps1 -Staged
#>
param([switch]$Staged)

$ErrorActionPreference = 'Stop'

# Resolve the checkout from this script's own location, not the caller's
# working directory: invoking the gate from another repo must never validate
# the wrong tree.
$repoRoot = Split-Path -Parent $PSScriptRoot
$top = & git -C $repoRoot rev-parse --show-toplevel 2>$null
if (-not $top) { Write-Error "local-ci: '$repoRoot' is not inside a git repository."; exit 1 }
$repoRoot = "$top".Trim()

$reportRe = '^reports/daily/[^/]+/\d{6}\.md$'
$glossRe = '^reports/daily/[^/]+/glossary\.md$'

# --- AGENTS.md pointer check (runs on every invocation) -------------------
# Each bullet under "## Other Repos" must carry an absolute local path and a
# well-formed clone URL; a path absent on this machine only warns, because
# committed paths reflect one machine and the fallback is "clone if missing".
# Wrapped bullets are joined before parsing.
$agentsRel = 'AGENTS.md'
$agentsPath = Join-Path $repoRoot $agentsRel
$pointerProblems = @()
$pointerWarnings = @()
$bullets = [System.Collections.Generic.List[string]]::new()
if (Test-Path $agentsPath) {
    if ($Staged -and
        @(& git -C $repoRoot diff --cached --name-only -- $agentsRel).Count -gt 0 -and
        @(& git -C $repoRoot diff --name-only -- $agentsRel).Count -gt 0) {
        Write-Output "local-ci: FAIL $agentsRel - staged copy is stale against the working tree; stage it again."
        exit 1
    }

    $inSection = $false
    $bullet = ''
    foreach ($line in @(Get-Content $agentsPath)) {
        if ($line -match '^##\s') {
            if ($inSection -and $bullet) { $bullets.Add($bullet); $bullet = '' }
            $inSection = $line -match '^##\s+Other Repos\s*$'
            continue
        }
        if (-not $inSection) { continue }
        if ($line -match '^\s*-\s+') {
            if ($bullet) { $bullets.Add($bullet) }
            $bullet = $line
        }
        elseif ($bullet -and $line -match '^\s+\S') { $bullet += ' ' + $line.Trim() }
        elseif ($bullet) { $bullets.Add($bullet); $bullet = '' }
    }
    if ($inSection -and $bullet) { $bullets.Add($bullet) }

    if ($bullets.Count -eq 0) {
        $pointerProblems += 'no pointer bullets found under "## Other Repos"'
    }
    foreach ($b in $bullets) {
        # Windows drive paths and POSIX absolute paths; a pointer path never
        # contains whitespace (the initializer rejects those at seed time). The
        # lookbehind excludes ':' and '/' so a clone URL's "//host/path" is
        # never mistaken for a local path.
        $paths = @([regex]::Matches($b, '(?<![:/A-Za-z0-9_])((?:[A-Za-z]:[\\/]|/)[^\s]+)') |
            ForEach-Object { $_.Groups[1].Value.TrimEnd('.', ',', ';', ')') })
        $urls = @([regex]::Matches($b, 'Clone from\s+(\S+)') |
            ForEach-Object { $_.Groups[1].Value.TrimEnd('.', ',', ';', ')') })
        if ($paths.Count -eq 0) {
            $pointerProblems += "pointer bullet has no local path: $($b.Substring(0, [Math]::Min(80, $b.Length)))"
        }
        if ($urls.Count -eq 0) {
            $pointerProblems += "pointer bullet has no 'Clone from' URL: $($b.Substring(0, [Math]::Min(80, $b.Length)))"
        }
        foreach ($u in $urls) {
            if ($u -notmatch '^(https?://|git@|ssh://|git://)') {
                $pointerProblems += "malformed clone URL: $u"
            }
        }
        foreach ($p in $paths) {
            if (-not (Test-Path $p)) { $pointerWarnings += "path missing on this machine (clone if missing): $p" }
        }
    }
}
foreach ($w in $pointerWarnings) { Write-Output "local-ci: WARN $w" }
if ($pointerProblems.Count -gt 0) {
    foreach ($p in $pointerProblems) { Write-Output "local-ci: FAIL $agentsRel - $p" }
    exit 1
}
if (Test-Path $agentsPath) {
    Write-Output "local-ci: PASS $agentsRel pointers ($($bullets.Count) checked)"
}
# --- end AGENTS.md pointer check ------------------------------------------

# --- seeded-file drift (WARN only) ----------------------------------------
# A home repo owns its copy of every seeded file after the first run, so drift
# is not a build failure here. But it must be VISIBLE: a fix that lands only in
# this checkout silently never reaches the asset, and every machine bootstrapped
# afterwards keeps the old behavior. Compare against the installed bootstrap
# skill when this machine has one; the factory's Test-HomeRepoBootstrap.ps1
# -SeedSource turns the same comparison into a hard failure at authoring time.
$seedRoot = if ($env:USERPROFILE) { Join-Path $env:USERPROFILE '.agents\skills\home-repo-bootstrap\assets' } else { '' }
if (-not $seedRoot -or -not (Test-Path $seedRoot)) { $seedRoot = Join-Path $HOME '.agents/skills/home-repo-bootstrap/assets' }
if (Test-Path $seedRoot) {
    $pairs = @(
        @{ local = 'scripts/local-ci.ps1'; asset = 'local-ci.ps1' }
        @{ local = '.githooks/pre-commit'; asset = 'pre-commit.template' }
        @{ local = '.gitignore'; asset = 'gitignore.template' }
        @{ local = 'schemas/skill.schema.json'; asset = 'skill.schema.json' }
        @{ local = 'scripts/validate_skill_frontmatter.py'; asset = 'validate_skill_frontmatter.py' }
        @{ local = 'scripts/check_skill_version_bump.py'; asset = 'check_skill_version_bump.py' }
    )
    $drifted = @()
    foreach ($pair in $pairs) {
        $l = Join-Path $repoRoot ($pair.local -replace '/', [IO.Path]::DirectorySeparatorChar)
        $a = Join-Path $seedRoot $pair.asset
        if (-not (Test-Path $l) -or -not (Test-Path $a)) { continue }
        $lt = ([IO.File]::ReadAllText($l) -replace "`r`n", "`n").TrimEnd()
        $at = ([IO.File]::ReadAllText($a) -replace "`r`n", "`n").TrimEnd()
        if ($lt -ne $at) { $drifted += $pair.local }
    }
    if ($drifted.Count -gt 0) {
        Write-Output "local-ci: WARN seeded file(s) differ from the installed bootstrap asset: $($drifted -join ', '). Port the fix to skills/home-repo-bootstrap/assets/ so every bootstrapped machine gets it."
    }
}
# --- end seeded-file drift ------------------------------------------------

if ($Staged) {
    $changed = @(& git -C $repoRoot diff --cached --name-only)
}
else {
    $changed = @(& git -C $repoRoot ls-files 'reports/daily')
}
$reports = @($changed | Where-Object { $_ -match $reportRe })
$glossFiles = @($changed | Where-Object { $_ -match $glossRe })

# Staged bytes must equal working-tree bytes: the validator reads the working
# tree, so a stale stage would commit content nobody validated.
if ($Staged) {
    foreach ($f in @($reports) + $glossFiles) {
        if (@(& git -C $repoRoot diff --name-only -- $f)) {
            Write-Output "local-ci: FAIL $f - staged copy is stale against the working tree; stage it again."
            exit 1
        }
    }
}

$targets = @{}
foreach ($r in $reports) { $targets[$r] = $true }
foreach ($g in $glossFiles) {
    $user = ($g -split '/')[2]
    $dir = Join-Path $repoRoot "reports/daily/$user"
    Get-ChildItem $dir -Filter '*.md' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d{6}\.md$' } |
        ForEach-Object { $targets[('reports/daily/{0}/{1}' -f $user, $_.Name)] = $true }
}

if ($targets.Count -eq 0) {
    Write-Output 'local-ci: PASS (no report or glossary changes)'
    exit 0
}

# Resolve the validator only when there is something to validate. The skill is
# repo-level (`.github/skills/daily-report`) and committed here, so a clone is
# self-contained; DAILY_REPORT_SKILL_DIR stays as the override for testing an
# edited copy elsewhere.
$skillHome = if ($env:DAILY_REPORT_SKILL_DIR) {
    $env:DAILY_REPORT_SKILL_DIR
}
else {
    Join-Path (Join-Path $repoRoot '.github\skills') 'daily-report'
}
$tester = Join-Path $skillHome 'scripts\Test-DailyReport.ps1'
if (-not (Test-Path $tester)) {
    Write-Error "local-ci: $($targets.Count) report target(s) but the daily-report skill is missing at '$skillHome'. The repo-level skill lives at .github/skills/daily-report; restore it from git or set DAILY_REPORT_SKILL_DIR."
    exit 1
}

$failed = 0
foreach ($rel in ($targets.Keys | Sort-Object)) {
    $m = [regex]::Match($rel, '^reports/daily/([^/]+)/(\d{6})\.md$')
    $user = $m.Groups[1].Value
    $code = $m.Groups[2].Value
    $date = "20$($code.Substring(0, 2))-$($code.Substring(2, 2))-$($code.Substring(4, 2))"
    $file = Join-Path $repoRoot ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    $cov = Join-Path (Split-Path $file -Parent) "sessions\$code\coverage.json"
    # The receipt is git-ignored, so a repository gate must pass without it: it
    # is a local audit artifact that only exists on the machine that generated
    # the day. When it is present it is authoritative and enforced.
    $covArgs = if (Test-Path -LiteralPath $cov) { @{ CoverageJson = $cov } } else { @{} }
    $out = & $tester -ReportPath $file -RepoRoot $repoRoot -GitUser $user -Date $date @covArgs 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) {
        Write-Output "local-ci: PASS $rel"
    }
    else {
        $failed++
        Write-Output "local-ci: FAIL $rel"
        Write-Output $out
    }
}
if ($failed -gt 0) {
    Write-Output "local-ci: $($failed) report(s) failed validation."
    exit 1
}
Write-Output "local-ci: PASS $($targets.Count) report(s)."
exit 0
