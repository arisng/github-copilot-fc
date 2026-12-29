<#
.SYNOPSIS
    Automated lint suite for the Copilot FC workspace (the gate for the local
    git hooks and for the ci workflow).
.DESCRIPTION
    Runs the repo's lint checks in one command. Three modes:

    -Quick : fast checks only - markdown lint (full scan vs debt baseline),
             the cross-file consistency/schema engine, the PowerShell lint,
             the issue-tree gates (structural + HTML drift), the skill
             version-bump gate, and the supply-chain reference scan.
             Wired to .githooks/pre-commit and `task lint`.

    -StagedOnly : scope the tree-scanning checks (markdown, consistency,
             supply-chain) to the staged files instead of the whole tree, so
             unrelated dirty work in a shared checkout cannot block a commit.
             The pre-commit hook passes it; an empty staged set falls back to
             the whole tree.

    -SkipAdvisoryWaza : full suite minus the advisory waza check (~21 s,
             never blocks). Wired to .githooks/pre-push so pushes stay fast;
             `task check` and CI keep it for full coverage.

    -UpdateMarkdownBaseline : rewrite scripts/workspace/markdown-debt-baseline.txt
             from the current scan. Run only to accept a reviewed change (or to
             shrink the ratchet after fixing debt); the diff shows every entry.

    (full) : everything -Quick runs, plus waza pin parity, the waza advisory
             report, offline eval preflight, and both skill test suites
             (pytest + Pester). Wired to `task check` and
             .github/workflows/ci.yml. Every result line carries the check's
             elapsed seconds.

    Checks (full suite):
    1. Markdown lint - full-repo markdownlint-cli2 scan compared against the
       frozen-debt baseline (scripts/workspace/markdown-debt-baseline.txt):
       debt files pass at their recorded per-file count, and any new file or
       count increase FAILs (so legacy debt never drags a touched file, and no
       file - changed, renamed, or new - can slip in unlinted). An npx that
       cannot bootstrap (offline first run) downgrades to a warning.
    2. Consistency - scripts/workspace/check-consistency.ps1: jsonschema
       validation of plugin/skill/marketplace/instruction frontmatter against
       schemas/ (validate-manifests.py), cross-file rules (skill dir<->name,
       body budgets, agent name uniqueness, EMBED marker resolution, no -beta
       identity in source), skills-catalog freshness, issues-index freshness,
       and marketplace parity via the shipped verifier once an index exists.
    3. PowerShell lint - scripts/workspace/check-powershell.ps1 over every
       shipped .ps1: parse failures, the param-clobber pattern (an argument
       overwritten before its first read), and cross-platform portability
       rules (command-position .exe invocations; $env:TEMP in *.Tests.ps1) -
       the Windows-only spellings that passed the local lane while failing
       ubuntu-latest (retro 2026-11-21).
    4. History integrity - asserts HEAD and its upstream share a merge base.
       A commit-tree rewrite that drops the base parent leaves two unrelated
       histories and silently degrades every merge-base check (retro
       2026-12-06: a repair pass cost a full 278 s gate run to discover that
       the rewritten chain had no common ancestor). Under 0.2 s.
    5. Author identity - refuses a local git identity on a reserved test
       domain (example.com/.test/.invalid, bare t@t). A fixture identity in the
       clone's own config stamps every commit with an author that does not
       exist (retro 2026-12-06: the clone carried alice <alice@example.com>
       and had already pushed commits before a rewrite fixed them). Under
       0.2 s; only the email domain is judged, never a person's name.
    6. Gate parity - scripts/workspace/check-gate-parity.py: every in-repo copy
       of a skill-lint gate script (scripts/, the skill source, the home-repo
       seed) must be byte-identical, because the installer copies the source
       verbatim and a hand-edit forks the shipped standard (retro 2026-12-07:
       scripts/ still carried a pre-fix validate_skill_frontmatter.py).
    7. Issue tree - issue-tree.ps1 -Check then render-issue-tree.ps1 -Check
       for this repo's configured tracker (retro 2026-12-09): the committed
       tree snapshot and tree.html are generated artifacts, and in github mode
       nothing gated them - a hand-edited snapshot or a template change without
       a re-render committed silently. Inert without an issue-tracker manifest;
       a plain issue-tree.ps1 run is never used (in github mode it no-ops).
    8. Skill version bump - scripts/check_skill_version_bump.py (installed by
       skills/skill-lint-setup, so the factory runs the standard it publishes)
       over HEAD vs merge-base(origin/main, HEAD): any change under
       skills/<name>/ must move that skill's metadata.version. The defect it
       closes (retro 2026-11-30): two consecutive skill commits rewrote a
       skill body and left 2.1.0 in place, because the rule shipped as
       installable product and was never wired into this repo's own gate.
        9. Supply chain - scripts/workspace/check-supply-chain.py: flags
       shell-install pipes, insecure plaintext links, un-SRI'd CDN script tags,
       and link domains outside scripts/workspace/known-domains.txt
       (warn-first; --strict is the future ratchet target, --update-allowlist
       regenerates the list). Runs in -Quick too: it costs well under a second
       and it is one of the gates that can fail on a doc, so leaving it to the
       full suite made the "iterate on -Quick" instruction false (retro
       2026-12-05: two full-suite runs to surface a domain warning).
    10. waza pin parity - a stamped local waza release must equal the exact
       pin in .github/workflows/ci.yml: preflight classification is
       version-sensitive (0.39.0 passed an eval 0.40.1 rejects), so drift
       between lanes silently changes the verdict. A 'dev' build (go
       install at the pin - what CI itself runs) passes.
    11. waza check (advisory) - skill-quality report (exit 2 = known pre-existing
       backlog; reported as WARN, never blocking: waza gate/run CI gating stays
       deferred per instructions/waza-eval.instructions.md). A missing or
       crashing waza CLI fails the check.
    12. Eval preflight - `waza preflight` over every evals/*/eval.yaml: offline
       schema/inventory validation against waza's embedded authoritative schema
       (no execution - waza gate/run stays deferred). Schema/configuration
       errors FAIL; resource.file fixture debt WARNs.
    13. Eval fixtures - every path a task declares under inputs.files exists
       under evals/<name>/fixtures/ and matches the skills/ source it mirrors.
       A missing fixture is what preflight WARNs about; drift is invisible to
       preflight, so a changed source silently left the eval testing stale
       copies (retro 2026-12-23). Refresh a fixture by copying the source.
    14. Skill tests - `python3 -m pytest skills -q -n auto`: the pytest suites under
       skills/*/tests (regression tests for skill scripts). Wired here so a red
       suite blocks the push instead of sitting unwired behind `task test`.
    15. Skill tests (Pester) - Invoke-Pester over skills/ and scripts/
       (*.Tests.ps1). A FAIL detail names the failing test paths, because a
       count alone hid that the failures were one suite (retro 2026-11-21).

    Exits non-zero when any check FAILs. Used by .githooks/pre-commit (-Quick),
    .githooks/pre-push (-SkipAdvisoryWaza), and task check / CI (full).
.EXAMPLE
    pwsh -NoProfile -File scripts/workspace/workspace-check.ps1 -Quick
#>
[CmdletBinding()]
param(
    # Fast subset for pre-commit: markdown lint + consistency engine only.
    [switch]$Quick,
    # Skip the advisory waza check only (~21 s, exit 2 is a tolerated WARN):
    # pre-push passes this so the push gate keeps enforcement minus the
    # slowest non-blocking check; task check / CI still run it.
    [switch]$SkipAdvisoryWaza,
    # Gate only what a commit or push carries: the markdown, consistency, and
    # supply-chain checks scan the staged set instead of the whole tree, so
    # unrelated dirty work in a shared checkout cannot block someone else's
    # commit (retro 2026-12-09: it did, and the bypass became --no-verify).
    # The cheap whole-repo checks (PowerShell lint, history, identity, parity,
    # issue tree, version bump) still run. Empty staged set = whole tree.
    [switch]$StagedOnly,
    # Rewrite the markdown debt baseline from the current scan output; run
    # only to accept a reviewed change (the diff then shows every entry).
    [switch]$UpdateMarkdownBaseline
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

# -StagedOnly scopes the tree-scanning checks to the staged set. An empty
# staged set (a bare run, or a push with nothing staged) falls back to the
# whole tree, so the flag never turns the gate into a no-op.
$stagedFiles = @()
if ($StagedOnly) {
    $stagedFiles = @(& git -C $repoRoot diff --cached --name-only --diff-filter=ACMR 2>$null | Where-Object { $_ })
    if ($stagedFiles.Count -eq 0) {
        Write-Host 'workspace-check: -StagedOnly with an empty staged set - scanning the whole tree' -ForegroundColor DarkGray
    }
}
$treeScan = -not ($StagedOnly -and $stagedFiles.Count -gt 0)
$failures = [System.Collections.Generic.List[string]]::new()

function Write-CheckResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('PASS', 'WARN', 'FAIL', 'SKIP')][string]$Status,
        [Parameter(Mandatory)][string]$Detail,
        # Elapsed seconds for this check; negative omits the timing suffix.
        [double]$Seconds = -1
    )
    $icon = @{ PASS = '[PASS]'; WARN = '[WARN]'; FAIL = '[FAIL]'; SKIP = '[SKIP]' }[$Status]
    $color = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red'; SKIP = 'Gray' }[$Status]
    $elapsed = if ($Seconds -ge 0) { ' ({0:N1}s)' -f $Seconds } else { '' }
    Write-Host "$icon $Name$elapsed - $Detail" -ForegroundColor $color
}

function Test-MarkdownLint {
    [CmdletBinding()]
    param()

    if (-not (Get-Command npx -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'npx not found on PATH (required for markdown lint)' }
    }
    # Pin the linter: a gate result must not depend on registry drift
    # (retro candidate 5; version drifted mid-session once already).
    $linter = 'markdownlint-cli2@0.24.2'
    $baselinePath = Join-Path $repoRoot 'scripts/workspace' 'markdown-debt-baseline.txt'

    # Scope: the whole tree, or (with -StagedOnly) only the staged markdown.
    # Wrapped in @() at the call site: a one-item collection collapses to a
    # scalar, and splatting a scalar passes one argument per character.
    $mdTargets = @(if ($treeScan) { '**/*.md' } else { $stagedFiles | Where-Object { $_ -match '\.md$' } })
    if (-not $treeScan -and $mdTargets.Count -eq 0) {
        return @{ Status = 'PASS'; Detail = 'no staged markdown files' }
    }

    # Probe first: markdownlint-cli2 bootstraps through npx on first use, so an
    # offline environment downgrades to a warning instead of blocking the hook.
    & npx --yes $linter --version *> $null
    if ($LASTEXITCODE -ne 0) {
        return @{ Status = 'WARN'; Detail = 'markdownlint-cli2 unavailable via npx (offline first run?) - markdown lint skipped this run' }
    }

    # Full-repo scan against the committed debt baseline (retro candidates 1+5):
    # every .md the config does not ignore is linted on every run, so rename
    # targets, brand-new files, and untouched files are all covered - the old
    # changed-file enumeration (git diff --diff-filter=ACM, which silently
    # drops R-status renames) is gone entirely. Legacy debt is frozen at a
    # per-file issue count: it never blocks (no touch-it-fix-it drag), while
    # any count increase or any file missing from the baseline FAILs.
    Push-Location $repoRoot
    try {
        $lintOutput = @(& npx --yes $linter @(@($mdTargets)) 2>&1)
        $code = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($code -notin 0, 1) {
        return @{ Status = 'FAIL'; Detail = "markdownlint-cli2 crashed (exit $code) - run manually: npx $linter '**/*.md'" }
    }

    # Aggregate `path:line[:col] error RULE/...` output lines to per-file counts.
    $violations = @{}
    $unparsed = 0
    foreach ($line in $lintOutput) {
        $text = "$line"
        if ($text -notmatch ' error ') { continue }
        if ($text -match '^(?<file>[^:]+\.md):\d+(?::\d+)? error ') {
            $file = $Matches.file -replace '\\', '/'
            $violations[$file] = [int]$violations[$file] + 1
        }
        else { $unparsed++ }
    }

    if ($UpdateMarkdownBaseline) {
        $newLines = @(
            '# Markdownlint debt baseline - one "<path>\t<issue-count>" per line: frozen'
            '# legacy debt that workspace-check allows at exactly this count. Any file'
            '# missing from this list must be violation-free; any count increase fails.'
            '# Regenerate only to accept a reviewed change (the diff shows every entry):'
            '#   pwsh -NoProfile -File scripts/workspace/workspace-check.ps1 -UpdateMarkdownBaseline'
        )
        foreach ($path in ($violations.Keys | Sort-Object)) {
            $newLines += "$path`t$($violations[$path])"
        }
        Set-Content -Path $baselinePath -Value $newLines -Encoding utf8NoBOM
        $total = [int]($violations.Values | Measure-Object -Sum).Sum
        return @{ Status = 'PASS'; Detail = "baseline rewritten: $total issue(s) across $($violations.Count) file(s)" }
    }

    if (-not (Test-Path -LiteralPath $baselinePath)) {
        return @{ Status = 'FAIL'; Detail = 'markdown debt baseline missing - run: pwsh -NoProfile -File scripts/workspace/workspace-check.ps1 -UpdateMarkdownBaseline' }
    }
    $baseline = @{}
    foreach ($line in @(Get-Content -LiteralPath $baselinePath)) {
        if ($line -match '^(#|$)') { continue }
        $parts = $line -split "`t"
        if ($parts.Count -eq 2 -and $parts[1] -match '^\d+$') { $baseline[$parts[0]] = [int]$parts[1] }
    }

    $offenders = [System.Collections.Generic.List[string]]::new()
    foreach ($path in $violations.Keys) {
        $count = $violations[$path]
        if (-not $baseline.ContainsKey($path)) {
            $offenders.Add("$path (+$count, new)")
        }
        elseif ($count -gt $baseline[$path]) {
            $offenders.Add("$path ($count > $($baseline[$path]))")
        }
    }
    if ($unparsed -gt 0) {
        $offenders.Add("$unparsed unattributed lint output line(s)")
    }

    $stale = 0
    foreach ($path in $baseline.Keys) {
        if (-not $violations.ContainsKey($path)) { $stale++ }
    }
    if (-not $treeScan) { $stale = 0 }  # a partial scan cannot judge baseline staleness

    $total = if ($violations.Count -gt 0) { [int]($violations.Values | Measure-Object -Sum).Sum } else { 0 }
    if ($offenders.Count -gt 0) {
        $shown = (@($offenders | Select-Object -First 3) -join '; ')
        return @{ Status = 'FAIL'; Detail = "new markdown debt: $shown - fix it (npx $linter <file>), or regenerate the baseline explicitly if the change is intentional" }
    }
    $shrinkHint = if ($stale -gt 0) { "; $stale stale baseline entrie(s) - regenerate to shrink" } else { '' }
    return @{ Status = 'PASS'; Detail = "baseline clean: $total frozen issue(s) across $($violations.Count) debt file(s), 0 new$shrinkHint" }
}

function Test-Consistency {
    [CmdletBinding()]
    param()

    $checker = Join-Path $repoRoot 'scripts/workspace/check-consistency.ps1'
    if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'pwsh not found on PATH (required to run the consistency checker)' }
    }
    $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) ("consistency-" + [guid]::NewGuid().ToString() + '.txt')
    # -StagedOnly: the checker lists the whole tree via Get-ChildItem, so it is
    # scoped by a sandbox holding the committed tree with the staged files
    # overlaid. Unchanged files keep their committed state, so unrelated dirty
    # work cannot fail this commit.
    $sandbox = $null
    $checkRoot = $repoRoot
    if (-not $treeScan) {
        $sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("staged-consistency-" + [guid]::NewGuid().ToString())
        $sandbox = (New-Item -ItemType Directory -Path $sandbox).FullName
        $zipFile = Join-Path $sandbox 'head.zip'
        # Zip, not tar: extraction then happens in PowerShell (Expand-Archive),
        # so it does not depend on the msys tar the git hook's sh exposes,
        # which misreads a Windows drive path (C:...) as a remote host.
        & git -C $repoRoot archive --format=zip -o $zipFile HEAD
        if ($LASTEXITCODE -ne 0) { throw 'git archive HEAD failed (cannot build the staged-check sandbox)' }
        Expand-Archive -LiteralPath $zipFile -DestinationPath $sandbox -Force
        Remove-Item -LiteralPath $zipFile -Force
        # Mirror the index: HEAD plus staged adds/edits, MINUS staged deletions
        # and renames' old paths. Without the removal pass a moved file exists
        # twice in the sandbox and directory-level checks see the stale parent.
        # Mirror the index: HEAD plus staged adds/edits, MINUS staged deletions
        # and the OLD side of renames. `--diff-filter=DR` reports a rename by its
        # new path only, so read porcelain status to get both sides.
        $stagedDeleted = @(
            & git -C $repoRoot status --porcelain 2>$null | ForEach-Object {
                $path = $_.Substring(3).Trim('"')
                if ($_ -match '^(D|R.{1,3} )') { ($path -split ' -> ')[0] }
            } | Where-Object { $_ }
        )
        foreach ($f in $stagedDeleted) {
            $stale = Join-Path $sandbox $f
            if (Test-Path -LiteralPath $stale) { Remove-Item -LiteralPath $stale -Force }
        }
        # Second pass: after every staged deletion is applied, drop directories
        # left empty (deepest first) so a fully moved folder does not linger.
        foreach ($top in ($stagedDeleted | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)) {
            $topDir = Join-Path $sandbox $top
            if (-not (Test-Path -LiteralPath $topDir)) { continue }
            Get-ChildItem -LiteralPath $topDir -Recurse -Directory -Force |
                Sort-Object { $_.FullName.Length } -Descending |
                Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force | Select-Object -First 1) } |
                Remove-Item -Force
        }
        foreach ($f in $stagedFiles) {
            $src = Join-Path $repoRoot $f
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { continue }
            $dst = Join-Path $sandbox $f
            New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
        $checkRoot = $sandbox
    }
    try {
        # Child process on purpose: the checker ends with `exit`, which would
        # otherwise take this gate down with it.
        & pwsh -NoProfile -File $checker -RepoRoot $checkRoot *> $tempOut
        $code = $LASTEXITCODE
        $lines = @(Get-Content -Path $tempOut -ErrorAction SilentlyContinue)
    }
    finally {
        Remove-Item -Path $tempOut -ErrorAction SilentlyContinue
        if ($sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
    }

    $summary = if ($lines.Count -gt 0) { $lines[$lines.Count - 1] } else { 'checker produced no output' }
    if ($code -eq 0) {
        $warns = @($lines | Where-Object { $_ -match '^\[WARN\]' })
        if ($warns.Count -gt 0) {
            return @{ Status = 'WARN'; Detail = "$($warns.Count) consistency warning(s), ratchet-pending: $($warns[0] -replace '^\[WARN\] ', '')" }
        }
        return @{ Status = 'PASS'; Detail = $summary }
    }
    if ($code -eq 2) {
        $failLines = @($lines | Where-Object { $_ -match '^\[FAIL\]' })
        $detail = 'consistency checker: required tooling missing'
        if ($failLines.Count -gt 0) { $detail = ($failLines -join ' | ') -replace '^\[FAIL\] ', '' }
        return @{ Status = 'FAIL'; Detail = $detail }
    }
    $failLines = @($lines | Where-Object { $_ -match '^\[FAIL\]' })
    $shown = (@($failLines | Select-Object -First 3) -join ' | ')
    return @{ Status = 'FAIL'; Detail = "consistency checker found $($failLines.Count) failure(s): $shown - run: pwsh -NoProfile -File scripts/workspace/check-consistency.ps1" }
}

function Invoke-WazaCheck {
    [CmdletBinding()]
    param()

    if (-not (Get-Command waza -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'waza CLI not found on PATH - install it (skill-eval tool, see instructions/waza-eval.instructions.md)' }
    }

    $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) ("waza-check-" + [guid]::NewGuid().ToString() + '.txt')
    Push-Location $repoRoot
    try {
        & waza check --no-update-check *> $tempOut
        $code = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    try {
        if ($code -eq 0) {
            return @{ Status = 'PASS'; Detail = 'waza check clean' }
        }
        if ($code -eq 2) {
            $findings = (Select-String -Path $tempOut -SimpleMatch -Pattern ([char]0x274C) | Measure-Object).Count
            return @{ Status = 'WARN'; Detail = "waza check reports the known pre-existing backlog ($findings findings, exit 2) - advisory only; run 'waza check' for details" }
        }
        return @{ Status = 'FAIL'; Detail = "waza check crashed (exit $code) - run 'waza check' to see why" }
    }
    finally {
        Remove-Item -Path $tempOut -ErrorAction SilentlyContinue
    }
}

function Test-WazaPin {
    [CmdletBinding()]
    param()

    # Version parity with the cloud lane (retro 2026-11-21): preflight
    # classification is version-sensitive - release 0.39.0 passed an eval
    # that 0.40.1 rejects - so a stamped local release must equal the exact
    # pin CI installs. A 'dev' build (go install @ the pin, which is what CI
    # itself runs) carries the pin's content without a stamped version and
    # passes; only a stamped mismatch means drift.
    if (-not (Get-Command waza -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'waza CLI not found on PATH - install the release pinned in .github/workflows/ci.yml (see instructions/waza-eval.instructions.md)' }
    }
    $ciText = Get-Content -Raw -LiteralPath (Join-Path $repoRoot '.github' 'workflows' 'ci.yml') -ErrorAction SilentlyContinue
    if ($ciText -notmatch 'microsoft/waza/cmd/waza@(v\d+\.\d+\.\d+)') {
        return @{ Status = 'FAIL'; Detail = 'waza pin not found in .github/workflows/ci.yml (expected: go install github.com/microsoft/waza/cmd/waza@vX.Y.Z)' }
    }
    $pin = $Matches[1]
    $versionText = ((& waza --version 2>&1) | Out-String).Trim()
    if ($versionText -notmatch '(\d+\.\d+\.\d+)') {
        return @{ Status = 'PASS'; Detail = "waza dev build - content from go install @ $pin (no stamped version)" }
    }
    $local = "v$($Matches[1])"
    if ($local -ne $pin) {
        return @{ Status = 'FAIL'; Detail = "waza version drift: local $local vs CI pin $pin - install the pinned release (microsoft/waza releases)" }
    }
    return @{ Status = 'PASS'; Detail = "waza $local matches the CI pin" }
}

function Test-D2Pin {
    [CmdletBinding()]
    param()

    # Docs version parity (retro 2026-11-27, the Test-WazaPin rule applied to a
    # second tool): skills/d2 documents d2's CLI surface as "verified against
    # the d2 v0.9.0 CLI" in four files, and every claim in it is version-
    # sensitive - `--pad` defaults to 100, the bundled engines are
    # dagre/elk/tala, and the grid/`tala` geometry the lint encodes all change
    # between releases. Nothing asserted the claim, so the docs could drift
    # silently the moment a contributor's d2 was a different build. A missing
    # d2 is a WARN (the skill degrades to linting pre-rendered SVGs), and an
    # unpinned claim in the docs is the thing that FAILs.
    $d2 = Get-Command d2 -ErrorAction SilentlyContinue
    if (-not $d2) {
        return @{ Status = 'WARN'; Detail = 'd2 CLI not found on PATH - skills/d2 version claims unverified (install from d2lang/d2 releases)' }
    }
    $skillMd = Join-Path $repoRoot 'skills' 'd2' 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillMd)) {
        return @{ Status = 'SKIP'; Detail = 'skills/d2 not present' }
    }
    $claimed = @()
    foreach ($doc in @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'skills' 'd2') -Recurse -Filter '*.md' -File)) {
        $text = [System.IO.File]::ReadAllText($doc.FullName)
        foreach ($m in [regex]::Matches($text, '[Vv]erified against (?:the )?d2 v?(\d+\.\d+\.\d+)|measured on d2 v?(\d+\.\d+\.\d+)')) {
            $claimed += ($m.Groups[1].Value + $m.Groups[2].Value)
        }
    }
    if ($claimed.Count -eq 0) {
        return @{ Status = 'FAIL'; Detail = 'skills/d2 docs make no "verified against d2 vX.Y.Z" claim - state the version the CLI surface was checked on' }
    }
    $distinct = @($claimed | Sort-Object -Unique)
    $installed = ((& d2 --version 2>&1) | Out-String).Trim()
    if ($installed -notmatch 'v?(\d+\.\d+\.\d+)') {
        return @{ Status = 'WARN'; Detail = "d2 version unreadable from '$installed' - claims unverified" }
    }
    $local = $Matches[1]
    if ($distinct.Count -gt 1) {
        return @{ Status = 'FAIL'; Detail = "skills/d2 docs disagree on the verified d2 version: $($distinct -join ', ')" }
    }
    if ($distinct[0] -ne $local) {
        return @{ Status = 'FAIL'; Detail = "skills/d2 docs are verified against d2 v$($distinct[0]) but d2 v$local is installed - re-verify the CLI surface (d2 --help, d2 layout) and update skills/d2, or install the documented release" }
    }
    return @{ Status = 'PASS'; Detail = "d2 v$local matches the version skills/d2 documents ($($claimed.Count) claim(s))" }
}

function Test-SupplyChain {
    [CmdletBinding()]
    param()

    $checker = Join-Path $repoRoot 'scripts/workspace/check-supply-chain.py'
    if (-not (Get-Command python3 -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'python3 not found on PATH (required for the supply-chain check)' }
    }
    $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) ("supply-chain-" + [guid]::NewGuid().ToString() + '.txt')
    $scanRoot = if ($treeScan) { $repoRoot } else { $null }
    # -StagedOnly: scan a sandbox copy of the staged files (same paths), so only
    # the content being committed is judged.
    $sandbox = $null
    if (-not $treeScan) {
        $sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("staged-supply-chain-" + [guid]::NewGuid().ToString())
        $sandbox = (New-Item -ItemType Directory -Path $sandbox).FullName
        foreach ($f in $stagedFiles) {
            $src = Join-Path $repoRoot $f
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { continue }
            $dst = Join-Path $sandbox $f
            New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
        $scanRoot = $sandbox
    }
    $checkerArgs = if ($scanRoot) { @('--root', $scanRoot) } else { @() }
    try {
        # Default mode exits 0 even with warnings (warn-first); nonzero means
        # the tool itself broke (git listing failure) or --strict leaked in.
        & python3 $checker @checkerArgs *> $tempOut
        $code = $LASTEXITCODE
        $lines = @(Get-Content -Path $tempOut -ErrorAction SilentlyContinue)
    }
    finally {
        Remove-Item -Path $tempOut -ErrorAction SilentlyContinue
        if ($sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
    }

    $summary = if ($lines.Count -gt 0) { $lines[$lines.Count - 1] } else { 'checker produced no output' }
    if ($code -ne 0) {
        return @{ Status = 'FAIL'; Detail = "supply-chain checker crashed (exit $code): $summary" }
    }
    $warns = @($lines | Where-Object { $_ -match '^\[WARN\]' })
    if ($warns.Count -gt 0) {
        return @{ Status = 'WARN'; Detail = "$($warns.Count) supply-chain warning(s), ratchet-pending: $($warns[0] -replace '^\[WARN\] ', '')" }
    }
    return @{ Status = 'PASS'; Detail = $summary }
}

function Test-EvalPreflight {
    [CmdletBinding()]
    param()

    # Classification per instructions/waza-eval.instructions.md triage order:
    #   schema/configuration errors -> FAIL (a corrupt eval.yaml must fail),
    #   resource.file / other [error] -> WARN (fixture/path debt: fixture-class
    #   triage before any content edit, never a gate blocker for unrelated work).
    if (-not (Get-Command waza -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'waza CLI not found on PATH - install it (see instructions/waza-eval.instructions.md)' }
    }
    $evalFiles = @(Get-ChildItem -Path (Join-Path $repoRoot 'evals') -Filter 'eval.yaml' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\\.archived\\' } |
        Sort-Object FullName)
    if ($evalFiles.Count -eq 0) {
        return @{ Status = 'SKIP'; Detail = 'no evals/*/eval.yaml found' }
    }

    $structural = [System.Collections.Generic.List[string]]::new()
    $debt = [System.Collections.Generic.List[string]]::new()
    foreach ($file in $evalFiles) {
        $short = $file.Directory.Name
        $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) ("preflight-" + [guid]::NewGuid().ToString() + '.txt')
        try {
            Push-Location $repoRoot
            try {
                & waza preflight $file.FullName *> $tempOut
                $code = $LASTEXITCODE
            }
            finally {
                Pop-Location
            }
            $lines = @(Get-Content -Path $tempOut -ErrorAction SilentlyContinue)
        }
        finally {
            Remove-Item -Path $tempOut -ErrorAction SilentlyContinue
        }
        if ($code -eq 0) { continue }
        $output = $lines -join "`n"
        if ($output -match 'invalid eval\.(schema|configuration)') {
            $structural.Add($short)
        }
        else {
            $debt.Add($short)
        }
    }
    if ($structural.Count -gt 0) {
        return @{ Status = 'FAIL'; Detail = "waza preflight schema/configuration failure in: $($structural -join ', ') - corrupt eval.yaml; run: waza preflight evals/<name>/eval.yaml" }
    }
    if ($debt.Count -gt 0) {
        return @{ Status = 'WARN'; Detail = "$($debt.Count) eval(s) with resource.file/fixture debt (ratchet-pending, fixture-class triage): $($debt -join ', ')" }
    }
    return @{ Status = 'PASS'; Detail = "$($evalFiles.Count) eval(s) pass offline waza preflight" }
}

function Test-EvalFixtures {
    [CmdletBinding()]
    param()

    # The fixture contract behind Test-EvalPreflight (retro 2026-12-23): each
    # task's inputs.files paths resolve against evals/<name>/fixtures, so a
    # missing declared file is a preflight error, and a fixture that drifts
    # from the skills/ source it mirrors makes the eval test stale copies
    # while preflight still passes. A path entry that carries inline
    # `content:` is written by waza at run time, not a fixture lookup, so it
    # is skipped; the drift half covers fixtures that mirror a path that
    # exists in the repo.
    $evalFiles = @(Get-ChildItem -Path (Join-Path $repoRoot 'evals') -Filter 'eval.yaml' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\\.archived\\' } |
        Sort-Object FullName)
    if ($evalFiles.Count -eq 0) {
        return @{ Status = 'SKIP'; Detail = 'no evals/*/eval.yaml found' }
    }

    $pathLine = '^\s*-\s+path:\s*["'']?([^"''\s#]+)'
    $declared = 0
    $missing = [System.Collections.Generic.List[string]]::new()
    $drift = [System.Collections.Generic.List[string]]::new()
    foreach ($evalFile in $evalFiles) {
        $evalDir = $evalFile.Directory
        $fixtureBase = Join-Path $evalDir 'fixtures'
        $taskFiles = @(Get-ChildItem -Path (Join-Path $evalDir 'tasks') -Filter '*.yaml' -File -ErrorAction SilentlyContinue)
        foreach ($task in $taskFiles) {
            $lines = @(Get-Content -Path $task.FullName)
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -notmatch $pathLine) { continue }
                $rel = $Matches[1]
                $indent = $lines[$i].Length - $lines[$i].TrimStart().Length
                # A deeper-indented `content:` under this entry means inline data.
                $inline = $false
                for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                    $next = $lines[$j]
                    if ($next.Trim() -eq '') { continue }
                    $nextIndent = $next.Length - $next.TrimStart().Length
                    if ($nextIndent -le $indent -and $next -match '^\s*-\s') { break }
                    if ($nextIndent -gt $indent -and $next -match '^\s*content:\s*\S') { $inline = $true; break }
                }
                if ($inline) { continue }
                $declared++
                $fixture = Join-Path $fixtureBase $rel
                if (-not (Test-Path -LiteralPath $fixture -PathType Leaf)) {
                    $missing.Add("$($evalDir.Name)/$($task.Name): $rel")
                    continue
                }
                $source = Join-Path $repoRoot $rel
                if ((Test-Path -LiteralPath $source -PathType Leaf) -and
                    ((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $fixture).Hash)) {
                    $drift.Add("$($evalDir.Name): $rel")
                }
            }
        }
    }
    if ($missing.Count -gt 0 -or $drift.Count -gt 0) {
        $parts = @()
        if ($missing.Count -gt 0) { $parts += "missing declared fixture(s): $($missing -join '; ')" }
        if ($drift.Count -gt 0) { $parts += "fixture(s) drifted from source: $($drift -join '; ')" }
        return @{ Status = 'FAIL'; Detail = (($parts -join ' | ') + ' - copy the source into evals/<name>/fixtures/ or fix the declaration') }
    }
    return @{ Status = 'PASS'; Detail = "$declared declared file(s) across $($evalFiles.Count) eval(s): every fixture present and in sync with its source" }
}

function Test-SkillPester {
    [CmdletBinding()]
    param()

    # Skill Pester suites (skills/**/*.Tests.ps1) plus the gate's own suites
    # (scripts/**/*.Tests.ps1) are the scripts' own guardrail; without this
    # check they never run in any repo gate
    # (task test is pytest-only). Full mode only — the quick pre-commit
    # gate stays fast.
    $scanRoots = @((Join-Path $repoRoot 'skills'), (Join-Path $repoRoot 'scripts'))
    $testFiles = @($scanRoots | ForEach-Object {
            Get-ChildItem -Path $_ -Recurse -Filter '*.Tests.ps1' -File -ErrorAction SilentlyContinue
        } |
        Where-Object { $_.FullName -notmatch '\\\.archived\\' })
    if ($testFiles.Count -eq 0) {
        return @{ Status = 'SKIP'; Detail = 'no skills/**/*.Tests.ps1 found' }
    }
    if (-not (Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 5 })) {
        return @{ Status = 'FAIL'; Detail = 'Pester 5+ not available - Install-Module Pester -Scope CurrentUser' }
    }
    $dirs = @($testFiles | ForEach-Object { $_.DirectoryName } | Sort-Object -Unique)
    try {
        # Redirect warning (3) and information (6) streams: test code under
        # test writes Write-Information/Write-Warning noise (daily-report
        # evidence blocks, stale-COPILOT_CLI_PATH warnings) that otherwise
        # leaks into git-hook output and reads as push failure (retro 2026-11-21).
        $result = Invoke-Pester -Path $dirs -PassThru -Output None 3>$null 6>$null
    }
    catch {
        return @{ Status = 'FAIL'; Detail = "Invoke-Pester failed: $($_.Exception.Message)" }
    }
    if ($result.FailedCount -gt 0) {
        # Name the failures: a count alone hid that they were all one suite
        # and cost a Linux container round-trip to localize (retro 2026-11-21).
        # Append each failure's first message line and stack position: CI
        # prints only this Detail, and names alone cost a WSL repro cycle to
        # rediscover the assertion (retro 2026-11-24).
        $names = @($result.Failed | Select-Object -First 4 | ForEach-Object { $_.ExpandedPath })
        $more = if ($result.FailedCount -gt 4) { "; +$($result.FailedCount - 4) more" } else { '' }
        $why = @($result.Failed | Select-Object -First 3 | ForEach-Object {
                $er = $_.ErrorRecord
                $msgLines = @("$($er.Exception.Message)" -split '\r?\n' | Where-Object { $_ -and $_.Trim() })
                $msg = if ($msgLines.Count -gt 0) { "$($msgLines[0])".Trim() } else { 'failed' }
                if ($msg.Length -gt 180) { $msg = $msg.Substring(0, 180) + '...' }
                $at = @("$($er.ScriptStackTrace)" -split '\r?\n' | Where-Object { $_ -match ': line \d+' -and $_ -notmatch 'Pester\.psm1' } | Select-Object -First 1)
                $atLine = if ($at.Count -gt 0) { "$($at[0])".Trim() } else { $null }
                if ($atLine) { "$msg [$atLine]" } else { "$msg" }
            })
        $whyText = if ($why.Count -gt 0) { ' | ' + (@($why) -join ' | ') } else { '' }
        return @{ Status = 'FAIL'; Detail = "$($result.FailedCount) failed / $($result.TotalCount) Pester tests ($($testFiles.Count) file(s) in $($dirs.Count) dir(s)): $($names -join '; ')$more$whyText" }
    }
    return @{ Status = 'PASS'; Detail = "$($result.PassedCount) Pester tests green ($($testFiles.Count) file(s) in $($dirs.Count) dir(s))" }
}

function Invoke-SkillTests {
    [CmdletBinding()]
    param()

    # Pytest suites under skills/ (task test): regression tests for skill
    # scripts. Wired into the full gate so a red suite blocks the push -
    # an unwired test suite is silently broken by definition (retro
    # 2026-11-20).
    if (-not (Get-Command python3 -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'python3 not found on PATH (required for the skill test suite)' }
    }
    $tempOut = Join-Path ([System.IO.Path]::GetTempPath()) ("skill-tests-" + [guid]::NewGuid().ToString() + '.txt')
    try {
        Push-Location $repoRoot
        try {
            # --tb=line puts the assertion message on the failure's own line.
            # Without it the gate printed only the node id, so a flake and a
            # real regression looked identical and the only safe response was a
            # full re-run (retro 2026-11-23).
            # -n auto (pytest-xdist) parallelizes the suite: it is hundreds of
            # isolated pwsh subprocess spawns, so serial execution spent
            # 4-6 min per push waiting on the machine. Trial-verified safe
            # (634 passed in 47 s vs ~360 s serial, retro 2026-12-23); without
            # the plugin installed pytest exits nonzero on the unknown -n, so
            # the gate FAILs loudly instead of silently running serial.
            & python3 -m pytest skills -q --tb=line -n auto *> $tempOut
            $code = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }
        $lines = @(Get-Content -Path $tempOut -ErrorAction SilentlyContinue)
    }
    finally {
        Remove-Item -Path $tempOut -ErrorAction SilentlyContinue
    }

    $summary = if ($lines.Count -gt 0) { $lines[$lines.Count - 1] } else { 'pytest produced no output' }
    if ($code -ne 0) {
        # Name the failing test AND why: the traceback line carries the
        # assertion text that separates a flake from a regression.
        $failedNames = @($lines | Where-Object { $_ -match '^FAILED|^ERROR' } | Select-Object -First 3)
        $traceLines = @($lines | Where-Object { $_ -match '^[A-Za-z]:[\\/].*:\d+:' } | Select-Object -First 3)
        $detail = (@($failedNames) + @($traceLines) | Where-Object { $_ }) -join ' | '
        if (-not $detail) { $detail = $summary }
        return @{ Status = 'FAIL'; Detail = "skill tests failed - run: python3 -m pytest skills -q --tb=line -n auto ($detail); install with python3 -m pip install pytest pytest-xdist if the module is missing" }
    }
    return @{ Status = 'PASS'; Detail = "skill tests pass - $summary" }
}

function Test-GateParity {
    [CmdletBinding()]
    param()

    # A skill-lint gate lives in three in-repo copies (scripts/, the skill
    # source, the home-repo seed) because each is a distribution channel, and
    # the installer copies the source verbatim. A hand-edited copy therefore
    # silently forks the shipped standard (retro 2026-12-07: scripts/ still
    # carried a pre-fix validate_skill_frontmatter.py for a week while both
    # shipped copies were corrected). Byte parity is the invariant.
    $parityScript = Join-Path $repoRoot 'scripts' 'workspace' 'check-gate-parity.py'
    if (-not (Test-Path $parityScript)) {
        return @{ Status = 'FAIL'; Detail = 'missing scripts/workspace/check-gate-parity.py' }
    }
    if (-not (Get-Command python3 -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'python3 not found on PATH (required for the gate-parity check)' }
    }
    $out = @(& python3 $parityScript 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -eq 0) {
        return @{ Status = 'PASS'; Detail = ($out | Select-Object -Last 1) }
    }
    $first = @($out | Where-Object { $_ -match '^\[FAIL\]' } | Select-Object -First 2) -join ' | '
    if (-not $first) { $first = ($out -join ' | ') }
    return @{ Status = 'FAIL'; Detail = $first }
}

function Test-SkillVersionBump {
    [CmdletBinding()]
    param()

    # Dogfoods the standard this factory ships: a commit that changes
    # skills/<name>/** must move that skill's metadata.version. The defect
    # this closes (2026-11-30): e3434bb and ac24f6c both rewrote a skill body
    # and left 2.1.0 in place, and no gate noticed - the version-bump rule
    # shipped as installable product but the source repo never ran it.
    #
    # Two lanes, because neither alone covers the hook: the index comparison
    # is the only one that sees a staged-but-uncommitted edit (pre-commit), and
    # the merge-base comparison is the only one that sees an unpushed range
    # (pre-push, CI). Both run; either failing fails the check.
    $bumpScript = Join-Path $repoRoot 'scripts' 'check_skill_version_bump.py'
    if (-not (Test-Path $bumpScript)) {
        return @{ Status = 'FAIL'; Detail = 'missing scripts/check_skill_version_bump.py - re-run: python3 skills/skill-lint-setup/scripts/setup_skill_lint.py --repo .' }
    }
    if (-not (Get-Command python3 -ErrorAction SilentlyContinue)) {
        return @{ Status = 'FAIL'; Detail = 'python3 not found on PATH (required for the skill version-bump gate)' }
    }

    $lanes = @(@{ Args = @('--staged'); Label = 'staged vs HEAD' })
    $hasBase = (& git -C $repoRoot rev-parse --verify --quiet 'origin/main^{commit}' 2>$null)
    if ($hasBase) { $lanes += @{ Args = @('--base', 'origin/main'); Label = 'HEAD vs origin/main' } }

    $failures = [System.Collections.Generic.List[string]]::new()
    $passNotes = [System.Collections.Generic.List[string]]::new()
    foreach ($lane in $lanes) {
        $gateArgs = @($bumpScript, '--root', $repoRoot) + $lane.Args
        Push-Location $repoRoot
        try {
            $out = @(& python3 @gateArgs 2>&1 | ForEach-Object { "$_" })
            $code = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }
        if ($code -eq 0) {
            $skip = ($out | Where-Object { $_ -match '^\[SKIP\]' } | Select-Object -First 1)
            $passNotes.Add($(if ($skip) { "$($lane.Label): no skill files changed" } else { "$($lane.Label): versions moved" }))
            continue
        }
        $violations = @($out | Where-Object { $_ -match '^\[FAIL\]' } | Select-Object -First 3) -join ' | '
        if (-not $violations) { $violations = ($out | Select-Object -Last 2) -join ' | ' }
        $failures.Add("$($lane.Label): $violations")
    }

    if ($failures.Count -gt 0) {
        return @{ Status = 'FAIL'; Detail = "$($failures -join ' ;; ') - bump metadata.version in the changed skills/SKILL.md" }
    }
    return @{ Status = 'PASS'; Detail = ($passNotes -join '; ') }
}

function Test-AuthorIdentity {
    [CmdletBinding()]
    param()

    # A fixture identity leaking into the clone's local config stamps every
    # later commit with an author that does not exist (retro 2026-12-06: the
    # clone carried alice <alice@example.com> and had already pushed commits).
    # Under 0.2 s; runs in -Quick so the first commit cannot carry it.
    $script = Join-Path $repoRoot 'scripts' 'workspace' 'check-author-identity.ps1'
    if (-not (Test-Path $script)) {
        return @{ Status = 'FAIL'; Detail = 'missing scripts/workspace/check-author-identity.ps1' }
    }
    $psExe = (Get-Process -Id $PID).Path
    $out = @(& $psExe -NoProfile -File $script -RepoRoot $repoRoot 2>&1 | ForEach-Object { "$_" })
    $detail = ($out | Select-Object -Last 1) -replace '^\[(PASS|FAIL)\] author: ', ''
    if ($LASTEXITCODE -eq 0) {
        return @{ Status = 'PASS'; Detail = $detail }
    }
    return @{ Status = 'FAIL'; Detail = $detail }
}

function Test-HistoryIntegrity {
    [CmdletBinding()]
    param()

    # A history rewrite (commit-tree / update-ref, retro 2026-12-06) silently
    # severs HEAD from its upstream base when the rebuilt chain forgets to
    # parent its first commit onto the original base. Every merge-base-based
    # check then degrades, and the version-bump gate fails with an unreadable
    # reason. The script names the defect at its source in <0.2 s.
    $script = Join-Path $repoRoot 'scripts' 'workspace' 'check-history-integrity.ps1'
    if (-not (Test-Path $script)) {
        return @{ Status = 'FAIL'; Detail = 'missing scripts/workspace/check-history-integrity.ps1' }
    }
    # Outside a git work tree there is no history to inspect; the gate is inert
    # (not failed), matching how every other check treats a non-git directory.
    $top = (& git -C $repoRoot rev-parse --show-toplevel 2>$null)
    if (-not $top) {
        return @{ Status = 'PASS'; Detail = 'not a git work tree (history gate inert)' }
    }
    $psExe = (Get-Process -Id $PID).Path
    $out = @(& $psExe -NoProfile -File $script -RepoRoot $repoRoot 2>&1 | ForEach-Object { "$_" })
    $detail = ($out | Select-Object -Last 1) -replace '^\[(PASS|FAIL)\] history: ', ''
    if ($LASTEXITCODE -eq 0) {
        return @{ Status = 'PASS'; Detail = $detail }
    }
    return @{ Status = 'FAIL'; Detail = $detail }
}

function Test-PowerShellLint {
    [CmdletBinding()]
    param()

    # Static analysis over every *.ps1 the repo ships (retro 2026-11-21):
    # parse failures plus the param-clobber pattern (an argument overwritten
    # before its first read) - two speckit scripts had shipped unparseable
    # and two clobbers reached main, both without any gate catching them.
    $lintScript = Join-Path $repoRoot 'scripts' 'workspace' 'check-powershell.ps1'
    if (-not (Test-Path $lintScript)) {
        return @{ Status = 'FAIL'; Detail = 'missing scripts/workspace/check-powershell.ps1' }
    }
    # Subprocess: the linter exits with a code, which would take this host down.
    $psExe = (Get-Process -Id $PID).Path
    $out = @(& $psExe -NoProfile -File $lintScript 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -eq 0) {
        $detail = ($out | Select-Object -Last 1) -replace '^\[PASS\] pshlint: ', ''
        return @{ Status = 'PASS'; Detail = $detail }
    }
    $first = @($out | Where-Object { $_ -match '^\[FAIL\]' } | Select-Object -First 2) -join ' | '
    if (-not $first) { $first = ($out -join ' | ') }
    return @{ Status = 'FAIL'; Detail = "$first - run: pwsh scripts/workspace/check-powershell.ps1" }
}

function Invoke-IssueTreeGates {
    [CmdletBinding()]
    param()

    # The issue-tracking tree + HTML view are committed generated artifacts
    # (retro 2026-12-09): this repo is a GitHub-backed issue store, yet nothing
    # gated .issues/tree.<preset>.md or tree.html, so a hand-edited snapshot or a
    # template change without a re-render committed silently. Both checks are
    # offline and fast (issue-tree.ps1 -Check is structural self-consistency;
    # render-issue-tree.ps1 -Check byte-compares the HTML against the snapshot).
    # A plain issue-tree.ps1 run is deliberately not used: in github mode it is a
    # pointer no-op and would gate nothing.
    $manifest = Join-Path $repoRoot '.issues' 'issue-tracker.json'
    if (-not (Test-Path -LiteralPath $manifest)) {
        return @{ Status = 'PASS'; Detail = 'no .issues/issue-tracker.json (issue-tracking not configured - gate inert)' }
    }
    $tracker = 'local-markdown'
    $treeSource = 'local-markdown'
    try {
        $m = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
        $names = @($m.PSObject.Properties.Name)
        if ($names -contains 'tracker' -and -not [string]::IsNullOrWhiteSpace([string]$m.tracker)) { $tracker = [string]$m.tracker }
        if ($names -contains 'treeSource' -and -not [string]::IsNullOrWhiteSpace([string]$m.treeSource)) { $treeSource = [string]$m.treeSource }
    }
    catch {
        return @{ Status = 'FAIL'; Detail = "cannot read .issues/issue-tracker.json: $($_.Exception.Message)" }
    }
    if ($tracker -ne 'local-markdown' -and -not ($tracker -eq 'github' -and $treeSource -eq 'github')) {
        return @{ Status = 'PASS'; Detail = "tracker '$tracker' has no tree artifacts to gate (gate inert)" }
    }
    $treeScript = Join-Path $repoRoot 'skills' 'issue-tracking' 'scripts' 'issue-tree.ps1'
    $renderScript = Join-Path $repoRoot 'skills' 'issue-tracking' 'scripts' 'render-issue-tree.ps1'
    foreach ($script in @($treeScript, $renderScript)) {
        if (-not (Test-Path -LiteralPath $script)) {
            return @{ Status = 'FAIL'; Detail = "missing $(Split-Path -Leaf $script) under skills/issue-tracking/scripts" }
        }
    }
    $psExe = (Get-Process -Id $PID).Path
    $results = [System.Collections.Generic.List[string]]::new()
    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($script in @($treeScript, $renderScript)) {
        Push-Location $repoRoot
        try {
            $out = @(& $psExe -NoProfile -File $script -Check 2>&1 | ForEach-Object { "$_" })
            $code = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }
        $leaf = Split-Path -Leaf $script
        if ($code -eq 0) {
            $results.Add("${leaf}: $(($out | Where-Object { $_ -match 'OK|fresh|consistent' } | Select-Object -Last 1) -replace '^\S+:\s*', '')")
            continue
        }
        $reason = ($out | Where-Object { $_ -and $_ -notmatch '^At |^\s*\+|CategoryInfo|FullyQualifiedErrorId' } | Select-Object -Last 2) -join ' | '
        if (-not $reason) { $reason = ($out | Select-Object -Last 3) -join ' | ' }
        $failures.Add("${leaf}: $reason")
    }
    if ($failures.Count -gt 0) {
        return @{ Status = 'FAIL'; Detail = (($failures -join ' ;; ') + ' - regenerate: pwsh skills/issue-tracking/scripts/render-issue-tree.ps1') }
    }
    return @{ Status = 'PASS'; Detail = ($results -join '; ') }
}

# --- Run -------------------------------------------------------------------
# Checks are scriptblocks so each can be timed as it runs (retro 2026-11-21:
# the gate reported verdicts but never durations, hiding that the advisory
# waza check alone cost ~21 s of every push).
$checks = @(
    @{ Name = 'Markdown lint'; Action = { Test-MarkdownLint } },
    @{ Name = 'Consistency'; Action = { Test-Consistency } },
    @{ Name = 'PowerShell lint'; Action = { Test-PowerShellLint } },
    @{ Name = 'History integrity'; Action = { Test-HistoryIntegrity } },
    @{ Name = 'Author identity'; Action = { Test-AuthorIdentity } },
    @{ Name = 'Gate parity'; Action = { Test-GateParity } },
    @{ Name = 'Issue tree'; Action = { Invoke-IssueTreeGates } },
    @{ Name = 'Skill version bump'; Action = { Test-SkillVersionBump } },
    # 0.3 s and warn-first: a doc defect it alone can see must surface in the
    # cheap gate, not after two 300 s full runs (retro 2026-12-05).
    @{ Name = 'Supply chain'; Action = { Test-SupplyChain } }
)
if (-not $Quick) {
    $checks += @{ Name = 'waza pin parity'; Action = { Test-WazaPin } }
    $checks += @{ Name = 'd2 docs pin parity'; Action = { Test-D2Pin } }
    if (-not $SkipAdvisoryWaza) {
        $checks += @{ Name = 'waza check (advisory)'; Action = { Invoke-WazaCheck } }
    }
    $checks += @(
        @{ Name = 'Eval preflight'; Action = { Test-EvalPreflight } },
        @{ Name = 'Eval fixtures'; Action = { Test-EvalFixtures } },
        @{ Name = 'Skill tests'; Action = { Invoke-SkillTests } },
        @{ Name = 'Skill tests (Pester)'; Action = { Test-SkillPester } }
    )
}

$gateTimer = [System.Diagnostics.Stopwatch]::StartNew()
foreach ($check in $checks) {
    $checkTimer = [System.Diagnostics.Stopwatch]::StartNew()
    $result = & $check.Action
    $checkTimer.Stop()
    Write-CheckResult -Name $check.Name -Status $result.Status -Detail $result.Detail -Seconds $checkTimer.Elapsed.TotalSeconds
    if ($result.Status -eq 'FAIL') {
        $failures.Add($check.Name)
    }
}
$gateTimer.Stop()

if ($failures.Count -gt 0) {
    Write-Host "workspace-check: FAILED ($($failures.Count)): $($failures -join ', ') ($([math]::Round($gateTimer.Elapsed.TotalSeconds,1))s)" -ForegroundColor Red
    # Redirect to the cheap gate (retro 2026-11-27): the three -Quick checks
    # catch every doc/schema/script defect, yet a session that hit a markdown
    # table error and a stale catalog ran this 300 s suite twice (~598 s) to be
    # told things `-Quick` reports in 8.7 s. Naming the covering gate at the
    # moment of failure is the one place the hint is worth its tokens.
    $quickCovered = @($failures | Where-Object { $_ -in @('Markdown lint', 'Consistency', 'PowerShell lint', 'History integrity', 'Author identity', 'Gate parity', 'Issue tree', 'Skill version bump') })
    if ($quickCovered.Count -gt 0 -and -not $Quick) {
        Write-Host "  hint: $($quickCovered -join ', ') also run in '-Quick' (~9 s) - iterate there before re-running the full suite" -ForegroundColor Yellow
    }
    exit 1
}

$mode = if ($Quick) { ' (quick)' } elseif ($SkipAdvisoryWaza) { ' (push)' } else { '' }
Write-Host "workspace-check$mode : all checks passed in $([math]::Round($gateTimer.Elapsed.TotalSeconds,1))s" -ForegroundColor Green
exit 0
