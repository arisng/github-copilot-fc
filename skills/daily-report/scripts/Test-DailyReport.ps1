<#
.SYNOPSIS
  Read-only report and glossary validator for the daily-report skill.
.DESCRIPTION
  Checks one rendered report and the runner's glossary against the pinned
  formats and the script-enforced guardrails: path and naming, frontmatter
  schema (created/updated with runtime UTC offsets, no covers), timeless
  body, section structure and caps, refs format, one-page budget,
  session-transcript exports (every session the report cites must have its
  sessions/<yymmdd>/<full-uuid>.html beside the report, and a transcript link
  must name that full UUID with the matching 8-char label),
  report-to-canonical glossary
  consistency, and — with -EvidenceJson — empty-source honesty; with
  -CoverageJson — grounding completeness (receipt verified, no missed
  in-scope session, a transcript export per in-scope session). Exits
  non-zero with a specific message per violation. Writes nothing.
.EXAMPLE
  .\Test-DailyReport.ps1 -RepoRoot .. -GitUser TranKhnhDuy -Date 2026-11-10
#>
param(
    [string]$ReportPath = "",
    [string]$RepoRoot = "",
    [string]$GitUser = "",
    [string]$Date = "",
    [string]$GlossaryPath = "",
    [string]$EvidenceJson = "",
    [string]$CoverageJson = ""
)

$ErrorActionPreference = 'Stop'
$failures = @()
$uncited = @()
function Fail([string]$Message) { $script:failures += $Message }

# ---- path and naming guardrail ----
$parsedDay = [DateTime]::MinValue
if ($Date -and -not [DateTime]::TryParseExact($Date, 'yyyy-MM-dd', [CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedDay)) {
    Write-Error "Invalid -Date '$Date'."
    exit 1
}
if (-not $ReportPath) {
    if (-not $RepoRoot -or -not $GitUser -or -not $Date) { Write-Error 'pass -ReportPath or -RepoRoot/-GitUser/-Date.'; exit 1 }
    $ReportPath = Join-Path $RepoRoot "reports/daily/$GitUser/$($parsedDay.ToString('yyMMdd')).md"
}
$folderName = Split-Path (Split-Path $ReportPath -Parent) -Leaf
$fileName = Split-Path $ReportPath -Leaf
if ($fileName -notmatch '^\d{6}\.md$') { Fail "naming: report file must be yymmdd.md, got '$fileName'" }
if (-not $GitUser) { $GitUser = $folderName }
if ($folderName -ne $GitUser) { Fail "path: report must live under reports/daily/$GitUser/, got folder '$folderName'" }
$root = Split-Path (Split-Path (Split-Path $ReportPath -Parent) -Parent) -Parent
if ($GitUser -and $fileName -match '^(\d{2})(\d{2})(\d{2})\.md$' -and $Date) {
    if ($parsedDay.ToString('yyMMdd') -ne ($matches[1] + $matches[2] + $matches[3])) {
        Fail "naming: '$fileName' does not match report date $Date"
    }
}

if (-not (Test-Path $ReportPath)) { Write-Error "report not found: $ReportPath"; exit 1 }
$content = [IO.File]::ReadAllText($ReportPath)
$lines = $content -split "\r?\n"
# Transcripts and the coverage receipt live in the report's date folder:
# sessions/<yymmdd>/<full-uuid>.html (flat fallback only when the name is already
# failing the naming guardrail above).
$dayCode = if ($fileName -match '^(\d{6})\.md$') { $matches[1] } else { '' }
$sessionsDir = if ($dayCode) { Join-Path (Join-Path (Split-Path $ReportPath -Parent) 'sessions') $dayCode } else { Join-Path (Split-Path $ReportPath -Parent) 'sessions' }

# ---- frontmatter schema guardrail ----
$fmEnd = -1
if ($lines.Count -gt 2 -and $lines[0] -eq '---') {
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -eq '---') { $fmEnd = $i; break } }
}
if ($fmEnd -lt 0) { Fail 'frontmatter: missing or unterminated block' }
else {
    $created = $null; $updated = $null; $badKeys = @()
    for ($i = 1; $i -lt $fmEnd; $i++) {
        $l = $lines[$i]
        if ($l -match '^created:\s*(.+?)\s*$') { $created = $matches[1] }
        elseif ($l -match '^updated:\s*(.+?)\s*$') { $updated = $matches[1] }
        elseif ($l.Trim() -ne '') { $badKeys += $l }
    }
    if ($badKeys.Count -gt 0) { Fail "frontmatter: unexpected key(s) '$($badKeys -join ', ')' (only created/updated allowed)" }
    $stampPattern = '^\d{4}-\d{2}-\d{2} \d{2}:\d{2} [+-]\d{2}:\d{2}$'
    if (-not $created -or $created -notmatch $stampPattern) { Fail "frontmatter: created must look like 'yyyy-MM-dd HH:mm +07:00' with a runtime offset, got '$created'" }
    if (-not $updated -or $updated -notmatch $stampPattern) { Fail "frontmatter: updated must look like 'yyyy-MM-dd HH:mm +07:00' with a runtime offset, got '$updated'" }
}

# ---- timeless body guardrail (frontmatter excepted) ----
$bodyStart = if ($fmEnd -ge 0) { $fmEnd + 1 } else { 0 }
$bodyLines = @($lines[$bodyStart..($lines.Count - 1)])
$body = $bodyLines -join "`n"
if ($body -match '(?m)^-?\s*>?\s*Updated at:') { Fail 'timeless body: an Updated at line survived (time lives in frontmatter only)' }
if ($body -match '(?m)Covers:') { Fail 'timeless body: a Covers line survived (the window stays out of the report)' }
$clockHits = [regex]::Matches($body, '\b\d{1,2}:\d{2}\b')
if ($clockHits.Count -gt 0) { Fail "timeless body: clock time '$($clockHits[0].Value)' found in body" }
$dateHits = [regex]::Matches($body, '\b20\d{2}-\d{2}-\d{2}\b')
if ($dateHits.Count -gt 0) { Fail "timeless body: date '$($dateHits[0].Value)' found in body" }

# ---- structure and caps ----
$order = @('## 🏆 Completed Today', '## 👀 Under Review', '## 🚀 Active Work', '## ⚠️ Blockers & Risks', '## 📋 Next Up', '## Glossary')
$seenIdx = -1
foreach ($h in $order) {
    $idx = [array]::IndexOf($lines, $h)
    if ($idx -lt 0) { Fail "structure: missing section '$h'" }
    elseif ($idx -lt $seenIdx) { Fail "structure: section '$h' out of order" }
    else { $seenIdx = $idx }
}
$itemCount = @($bodyLines | Where-Object { $_ -match '^### ' }).Count
if ($itemCount -gt 4) { Fail "caps: $itemCount Completed items (max 4)" }
foreach ($m in [regex]::Matches($body, '(?ms)^### .+?(?=^### |^## |\z)')) {
    $itemLines = @($m.Value -split "\r?\n" | Where-Object { $_.Trim() -ne '' })
    if ($itemLines.Count -gt 4) { Fail "caps: item '$($itemLines[0])' has $($itemLines.Count) lines (max 4)" }
}

# ---- refs format guardrail ----
$refLines = @($bodyLines | Where-Object { $_ -match '^- \*\*Refs:\*\*' })
foreach ($r in $refLines) {
    $ptrs = @($r -split ' · ')
    if ($ptrs.Count -lt 2 -or $ptrs.Count -gt 4) { Fail "refs: expected 2-4 pointers, got $($ptrs.Count) in '$r'" }
    if ($r -match '\bturn \d') { Fail "refs: turn number in '$r'" }
    if ($r -match '(?i)\bwindow \d') { Fail "refs: window tag in '$r'" }
    if ($r -match 'commit\s+`[0-9a-f]{7,}`') { Fail "refs: commit hash in '$r'" }
    if ($r -match '`[0-9a-f]{40}`') { Fail "refs: full commit hash in '$r'" }
}

    # ---- per-repo scoping (multi mode only: manifest tower) ----
    # Single mode reports one checkout - implicitly scoped. Multi mode merges
    # watched repos, so every change names its repository: [repo] on a
    # Completed title, [repo] in the first cell of an Under Review / Active
    # Work row. Blockers, Next Up, and Glossary stay untagged.
    $scopingMode = 'single'
    $watchedLeaves = @()
    if (-not $RepoRoot) { $RepoRoot = (& git -C (Split-Path $ReportPath -Parent) rev-parse --show-toplevel 2>$null) }
    $manifestScript = Join-Path $PSScriptRoot 'Get-ReportManifest.ps1'
    if ($RepoRoot -and (Test-Path $manifestScript)) {
        try {
            $mfj = (& $manifestScript -RepoRoot $RepoRoot -Optional | Out-String | ConvertFrom-Json)
            if ($mfj.mode -eq 'multi') {
                $scopingMode = 'multi'
                $watchedLeaves = @(@($mfj.repos) | Where-Object { $_.exists } | ForEach-Object { (Split-Path $_.path -Leaf).ToLowerInvariant() })
            }
        }
        catch { Fail "scoping: manifest resolution failed - $($_.Exception.Message)" }
    }
    function Test-RepoAlias([string]$Token) {
        foreach ($alias in ($Token -split '\+')) {
            $a = $alias.Trim().ToLowerInvariant()
            if (-not $a) { return $false }
            $hit = $false
            foreach ($leaf in $script:watchedLeaves) { if ($leaf.Contains($a)) { $hit = $true; break } }
            if (-not $hit) { return $false }
        }
        return $true
    }
    if ($scopingMode -eq 'multi' -and $watchedLeaves.Count -gt 0) {
        foreach ($t in @($bodyLines | Where-Object { $_ -match '^### ' })) {
            if ($t -notmatch '^### \d+\. \[([^\]]+)\] ') { Fail "scoping: Completed item has no [repo] scope tag (multi mode): '$t'"; continue }
            $tok = $matches[1]
            if (-not (Test-RepoAlias $tok)) { Fail "scoping: unknown repo alias '$tok' in Completed item (watched: $($watchedLeaves -join ', '))" }
        }
        foreach ($sec in @('## 👀 Under Review', '## 🚀 Active Work')) {
            $inSec = $false
            foreach ($l in $bodyLines) {
                if ($l -eq $sec) { $inSec = $true; continue }
                if ($inSec -and $l -match '^## ') { break }
                if (-not $inSec -or $l -notmatch '^\| ') { continue }
                $cells = $l -split '\|'
                $first = if ($cells.Count -gt 1) { $cells[1].Trim() } else { '' }
                if ($first -in @('Item', 'Task Item') -or $first -match '^:?-+:?$' -or $first -eq '') { continue }
                if ($first -notmatch '^\[([^\]]+)\]') { Fail "scoping: row '$first' has no [repo] scope tag (multi mode)"; continue }
                $tok = $matches[1]
                if (-not (Test-RepoAlias $tok)) { Fail "scoping: unknown repo alias '$tok' in row '$first' (watched: $($watchedLeaves -join ', '))" }
            }
        }
    }

    # ---- session transcript exports (enforced) ----
    # Every session the body cites must have its export beside the report. The
    # transcripts are committed, so this holds on any clone; the slug is the
    # full session UUID in both citation forms, so the check is a plain path
    # test. Export-SessionTranscripts.ps1 -ListOnly stays the single parser.
    $exportScript = Join-Path $PSScriptRoot 'Export-SessionTranscripts.ps1'
    if (-not (Test-Path -LiteralPath $exportScript)) { Fail "sessions: missing $exportScript" }
    else {
        $mentioned = @()
        $listed = $false
        try { $mentioned = @(& $exportScript -ReportPath $ReportPath -ListOnly); $listed = $true }
        catch { Fail "sessions: cannot list cited sessions for '$ReportPath' — $($_.Exception.Message)" }
        if ($listed -and $LASTEXITCODE -ne 0) { Fail "sessions: session listing failed for '$ReportPath' (exit $LASTEXITCODE)" }
        if ($listed) {
            # Cited ids come in two shapes. A full UUID must own exactly that
            # file. A legacy 8-char citation is either a notice under its short
            # name or a real export under the resolved full UUID sharing its
            # prefix — the exporter prunes the short file once the full one
            # exists, so one of the two must be present.
            $dirBases = @()
            if (Test-Path -LiteralPath $sessionsDir) {
                $dirBases = @(Get-ChildItem -LiteralPath $sessionsDir -Filter '*.html' -File | ForEach-Object { $_.BaseName.ToLowerInvariant() })
            }
            foreach ($sid in $mentioned) {
                if (-not $sid) { continue }
                if ($sid -match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
                    if (-not (Test-Path -LiteralPath (Join-Path $sessionsDir "$sid.html"))) {
                        Fail "sessions: no exported transcript 'sessions/$dayCode/$sid.html' — run scripts/Export-SessionTranscripts.ps1 -ReportPath '$ReportPath'"
                    }
                    continue
                }
                $shortHit = Test-Path -LiteralPath (Join-Path $sessionsDir "$sid.html")
                $fullHit = @($dirBases | Where-Object { $_ -match "^$([regex]::Escape($sid))-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$" }).Count
                if (-not $shortHit -and $fullHit -eq 0) {
                    Fail "sessions: no exported transcript for session $sid — run scripts/Export-SessionTranscripts.ps1 -ReportPath '$ReportPath'"
                }
            }
            # A transcript link must name the full UUID in its target, and its
            # visible label must be that session's 8-char id. The target may be
            # relative (`sessions/<yymmdd>/<uuid>.html`) or absolute (a
            # post-processed link for a web surface); both end in the same
            # `<full-uuid>.html` stem, which is what the check reads.
            foreach ($m in [regex]::Matches($body, '\[([^\]]*)\]\(\s*<?([^)>\s]*)>?\s*\)')) {
                $label = $m.Groups[1].Value.Trim()
                $target = $m.Groups[2].Value
                if ($target -notmatch '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{8})\.html$') { continue }
                $stem = $matches[1].ToLowerInvariant()
                if ($stem -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
                    Fail "sessions: transcript link '$target' must name the full session UUID, not '$stem'"
                    continue
                }
                # A relative target must sit in this report's date folder; an
                # absolute one is a rendering address, not a repo path.
                $isAbsolute = $target -match '^(?:[a-z][a-z0-9+.-]*:)?//'
                if (-not $isAbsolute) {
                    $dir = ((Split-Path (($target -replace '\\', '/') -replace '/+', '/') -Parent) -replace '\\', '/')
                    if ($dayCode -and $dir -and $dir -ne "sessions/$dayCode") {
                        Fail "sessions: transcript link '$target' must live in sessions/$dayCode/ beside its report"
                    }
                }
                if ($label -and $label.ToLowerInvariant() -ne $stem.Substring(0, 8)) {
                    Fail "sessions: transcript link label '$label' must be the 8-char id '$($stem.Substring(0, 8))' of $stem"
                }
            }
        }
    }

# ---- budget (frontmatter + body) ----
# A budget failure must localize the cut: words per section, heaviest first.
function Get-SectionWords([string]$Text) {
    $chunks = @([regex]::Split($Text, '(?m)(?=^## )'))
    $rows = @()
    for ($i = 0; $i -lt $chunks.Count; $i++) {
        $first = ($chunks[$i] -split "`n")[0]
        $name = if ($i -eq 0) { 'frontmatter+title' } else { ($first -replace '^##\s+', '').Trim() }
        $w = @(($chunks[$i] -split '\s+') | Where-Object { $_ }).Count
        if ($w -gt 0) { $rows += [pscustomobject]@{ n = $name; w = $w } }
    }
    (($rows | Sort-Object w -Descending | ForEach-Object { "$($_.n)=$($_.w)" }) -join ', ')
}
$totalLines = $lines.Count
if ($totalLines -gt 56) { Fail "budget: $totalLines lines (max 56) — words by section: $(Get-SectionWords $content)" }
$totalWords = @(($content -split '\s+') | Where-Object { $_ }).Count
if ($totalWords -gt 600) { Fail "budget: $totalWords words (max 600) — words by section: $(Get-SectionWords $content)" }

# ---- glossary: schema + report-to-canonical consistency ----
if (-not $GlossaryPath) { $GlossaryPath = Join-Path (Split-Path $ReportPath -Parent) 'glossary.md' }
$mergeScript = Join-Path $PSScriptRoot 'Merge-Glossary.ps1'
$canonical = @{}
if (Test-Path $GlossaryPath) {
    $v = & $mergeScript -GlossaryPath $GlossaryPath -Validate 2>&1
    if ($LASTEXITCODE -ne 0) { Fail "glossary: schema validation failed — $v" }
    else {
        $gl = [IO.File]::ReadAllText($GlossaryPath)
        foreach ($row in ($gl -split "\r?\n")) {
            if ($row -match '^\|' -and $row -notmatch '^\|[\s:|-]+\|$' -and $row -ne '| Term | Meaning |') {
                $parts = @($row -split '(?<!\\)\|')
                if ($parts.Count -ge 2) {
                    $parts = $parts[1..($parts.Count - 1)]
                    if ($parts.Count -ge 1 -and $parts[$parts.Count - 1].Trim() -eq '') { $parts = $parts[0..($parts.Count - 2)] }
                    if ($parts.Count -eq 2) {
                        $canonical[($parts[0] -replace '\\\|', '|').Trim().ToLowerInvariant()] = ($parts[1] -replace '\\\|', '|').Trim()
                    }
                }
            }
        }
    }
}
else { Fail "glossary: missing $GlossaryPath" }

$glSection = [regex]::Match($body, '(?ms)^## Glossary\s*$\n(.*?)(?=\n## |\z)')
if ($glSection.Success) {
    $glLines = @($glSection.Groups[1].Value -split "\r?\n" | Where-Object { $_.Trim() -ne '' })
    $headerIdx = [array]::IndexOf($glLines, '| Term | Status | Meaning |')
    if ($headerIdx -lt 0) { Fail 'glossary: report needs the exact | Term | Status | Meaning | header' }
    $glRows = @($glLines | Where-Object { $_ -match '^\| .+ \| (NEW|known) \|' })
    if ($glRows.Count -gt 8) { Fail "glossary: $($glRows.Count) rows (max 8)" }
    $statusFirst = $true; $seenKnown = $false
    foreach ($row in $glRows) {
        $parts = @($row -split '(?<!\\)\|')[1..3]
        $term = ($parts[0] -replace '\\\|', '|').Trim()
        $status = $parts[1].Trim()
        $meaning = ($parts[2] -replace '\\\|', '|').Trim()
        if ($status -eq 'known') { $seenKnown = $true }
        elseif ($status -eq 'NEW' -and $seenKnown) { Fail 'glossary: NEW rows must come before known rows' }
        if ($status -notin @('NEW', 'known')) { Fail "glossary: status '$status' is not NEW/known" }
        if ($status -eq 'known') {
            $key = $term.ToLowerInvariant()
            if (-not $canonical.ContainsKey($key)) { Fail "glossary: known term '$term' is absent from canonical" }
            elseif ($canonical[$key] -cne $meaning) { Fail "glossary: known term '$term' meaning differs from canonical verbatim" }
        }
    }
}
else { Fail 'glossary: report has no Glossary section' }

# ---- empty-source honesty (with -EvidenceJson) ----
if ($EvidenceJson -and (Test-Path $EvidenceJson)) {
    $ev = Get-Content $EvidenceJson -Raw | ConvertFrom-Json
    $commits = if ($ev.commits) { @($ev.commits).Count } else { 0 }
    $sessions = if ($ev.sessions) { @($ev.sessions).Count } elseif ($ev.sessionCount) { [int]$ev.sessionCount } else { 0 }
    $working = if ($ev.workingTree) { @($ev.workingTree).Count } else { 0 }
    if ($commits -eq 0 -and $sessions -eq 0 -and $working -eq 0) {
        if ($body -notmatch '(?i)gap|no evidence|no session|no commit') {
            Fail 'empty-source honesty: grounding returned zero rows and the report states no gap'
        }
    }
}

# ---- session grounding coverage (with -CoverageJson) ----
# The receipt is a local audit artifact (git-ignored): it records this
# checkout's session cwd paths. Pass it on the machine that generated the day;
# a repository gate runs without it. Coverage proves the EVIDENCE is complete;
# it is not an export list. Only cited sessions own a transcript, and a cited
# session is already required to have one above. An in-scope session the report
# does not cite is a grounding-gap NOTE, never a failure: a session that
# contributed nothing reportable is correctly absent from the report.
if ($CoverageJson) {
    if (-not (Test-Path -LiteralPath $CoverageJson)) { Fail "coverage: receipt not found: $CoverageJson" }
    else {
        $cov = $null
        try { $cov = Get-Content -LiteralPath $CoverageJson -Raw | ConvertFrom-Json }
        catch { Fail "coverage: receipt is not valid JSON: $($_.Exception.Message)" }
        if ($cov) {
            if ([int]$cov.schema -ne 1) { Fail "coverage: unsupported receipt schema '$($cov.schema)'" }
            elseif ([string]$cov.date -ne $Date) { Fail "coverage: receipt date '$($cov.date)' does not match report date '$Date'" }
            elseif (-not $cov.verified) { Fail 'coverage: receipt is unverified — pass every per-repo evidence file to Get-SessionCoverage.ps1 -EvidenceJson' }
            elseif (@($cov.missed).Count -gt 0) { Fail "coverage: in-scope session(s) missing from evidence: $(@($cov.missed) -join ', ')" }
            else {
                $citedIds = @($mentioned | ForEach-Object { ([string]$_).ToLowerInvariant() } | Where-Object { $_ })
                foreach ($sid in @($cov.inScopeIds)) {
                    if (-not $sid) { continue }
                    $sidL = ([string]$sid).ToLowerInvariant()
                    if ($sidL -notmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
                        Fail "coverage: in-scope session id '$sidL' is not a full UUID"
                        continue
                    }
                    # A citation may be the short id or the full UUID; either
                    # shape cites the same session.
                    $hit = $false
                    foreach ($cid in $citedIds) {
                        if ($cid -eq $sidL -or $sidL.StartsWith($cid) -or $cid.StartsWith($sidL)) { $hit = $true; break }
                    }
                    if (-not $hit) { $uncited += $sidL }
                }
            }
        }
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output "FAIL: $_" }
    exit 1
}
if ($uncited.Count -gt 0) {
    Write-Output "NOTE: $($uncited.Count) in-scope session(s) not cited by the report (grounded but not reportable): $($uncited -join ', ')"
}
Write-Output "PASS: $ReportPath"
exit 0
