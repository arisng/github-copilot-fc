<#
.SYNOPSIS
    preToolUse hook: a new issue must carry a native parent issue and the active milestone.
.DESCRIPTION
    Enforces the issue-tracking filing contract (references/filing-contract.md) on
    gh issue create. The script is self-contained: wire-filing-guard.ps1 copies it
    byte-for-byte into a consumer repo's .github/hooks/issue-filing-guard.ps1 and
    registers it in .github/hooks/hooks.json for the powershell tool.

    The consumer manifest .issues/issue-tracker.json is read from the current
    directory. No manifest, an unreadable manifest, or a tracker other than
    `github` allows every call (the guard is inert outside the github tracker).

    Denies gh issue create when --parent is missing or empty, when --milestone is
    missing or empty, and - when the manifest declares activeMilestone - when the
    milestone does not equal the active milestone after date-token expansion
    ({yyyy}, {yyMM}, {yy}, {MM}, {M} resolved against today, or against
    -AsOf yyyy-MM-dd / ISSUE_TRACKING_ASOF for a fixed date). A Theme is the one
    root issue type: gh issue create --type Theme is exempt from --parent (a
    theme never sits under another theme) and still carries the active milestone.

    Also denies gh issue create --type <T> --parent <n> when the parent's native
    issue type equals <T>: a child may not repeat its parent's type
    (references/issue-field-contract.md#parent-and-child-types-differ). The
    parent's type is read from ISSUE_TRACKING_PARENT_TYPE_MAP ("<n>=<Type>,...")
    when that variable is defined - including empty, which disables the lookup -
    otherwise from `gh api repos/<repo>/issues/<n> --jq .type.name` using the
    manifest `repo`; an absent, unreadable or untyped parent allows the call.
    A `gh issue create --help` / `-h` statement files nothing and passes.

    When --milestone names the active milestone resolved for the filing date and
    the repo carries no milestone of that title, denies and names
    ensure-active-milestone.ps1: GitHub never creates the next month's milestone
    itself. The titles come from ISSUE_TRACKING_EXISTING_MILESTONES
    ("Milestone 2612,Milestone 2701") when that variable is defined - including
    empty, which says the repo has none - otherwise from
    `gh api repos/<repo>/milestones?state=all&per_page=100 --paginate --jq .[].title`;
    a failed lookup allows the call.

    When the repo ships GitHub Issue Forms (.github/ISSUE_TEMPLATE/*.yml), the
    same statement must also mirror a form: the --title starts with one form's
    title prefix, and - when the body is knowable (a literal --body or a
    readable --body-file; a here-string or variable body is skipped) - carries
    every required `## <label>` section of the matched form and at least one
    written acceptance-criteria checklist item. A --type Theme statement is
    exempt from the parent requirement and from the form mirroring: a Theme is
    the root issue type and no Issue Form exists for it. Everything else passes:
    gh issue edit backfills, read-only calls, comments, here-string bodies, and
    quoted prose.

    Contract: payload JSON on stdin (a single call with toolName/toolArgs, or a
    toolCalls[] envelope), verdict on stdout as
    {"permissionDecision":"deny","permissionDecisionReason":"..."}; exit 0 always.
    It prints NOTHING when it allows.

    Fail-open by design: a bug in this guard must never deny a tool call.
#>
param(
    [string]$AsOf
)
$ErrorActionPreference = 'Stop'

# Resolves the filing date for activeMilestone token expansion: the -AsOf
# argument, else ISSUE_TRACKING_ASOF, else today. Unparseable values fall back
# to today (a guard must not misbehave on a bad override).
function Get-FilingDate {
    param([string]$AsOfValue)
    $raw = $AsOfValue
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = $env:ISSUE_TRACKING_ASOF }
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParseExact(
                $raw.Trim(),
                'yyyy-MM-dd',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None,
                [ref]$parsed)) {
            return $parsed
        }
    }
    return (Get-Date)
}

# Expands the date tokens a monthly-named active milestone uses, so
# `Milestone {yyMM}` resolves to `Milestone 2612` in December 2026.
function Resolve-ActiveMilestoneName {
    param([string]$Template, [datetime]$Date)
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $name = $Template
    $name = $name.Replace('{yyyy}', $Date.ToString('yyyy', $culture))
    $name = $name.Replace('{yyMM}', $Date.ToString('yyMM', $culture))
    $name = $name.Replace('{yy}', $Date.ToString('yy', $culture))
    $name = $name.Replace('{MM}', $Date.ToString('MM', $culture))
    $name = $name.Replace('{M}', $Date.ToString('M', $culture))
    return $name
}

# Reads the consumer manifest from the current directory; $null when absent or
# unreadable (the guard then allows, fail-open).
function Get-TrackerManifest {
    $path = Join-Path -Path (Get-Location).Path -ChildPath '.issues/issue-tracker.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json) }
    catch { return $null }
}

# Reads a property from either a dictionary or a PSObject - the two shapes a JSON
# payload arrives as depending on how the harness (or a test) deserialized it.
function Get-Value {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($name in $Names) {
            if ($Object.Contains($name) -and $null -ne $Object[$name]) { return $Object[$name] }
        }
        return $null
    }
    foreach ($name in $Names) {
        $prop = $Object.PSObject.Properties[$name]
        if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    }
    return $null
}

# A here-string body is data, not commands: drop it before tokenizing so a body
# that quotes `gh issue create --title x` is never read as a real invocation.
function Remove-HereStringBodies {
    param([string]$Command)
    $kept = [System.Collections.Generic.List[string]]::new()
    $terminator = $null
    foreach ($line in ($Command -split "`r?`n")) {
        if ($null -ne $terminator) {
            if ($line.Trim() -eq $terminator) { $terminator = $null }
            continue
        }
        $m = [regex]::Match($line, '@(["''])\s*$')
        if ($m.Success) {
            $terminator = if ($m.Groups[1].Value -eq '"') { '"@' } else { "'@" }
            $kept.Add($line.Substring(0, $m.Index))
            continue
        }
        $kept.Add($line)
    }
    return ($kept -join "`n")
}

# Splits a PowerShell command line into statements (one per `;`, `|`, `&`, `&&`, `||`
# or newline outside quotes) and each statement into words, honouring single quotes,
# double quotes and backtick escapes. Fills the caller's list instead of returning a
# list of arrays, because PowerShell unrolls nested arrays on the way out.
function Split-CommandSegments {
    param([string]$Command, [System.Collections.Generic.List[object]]$Segments)
    $tokens = [System.Collections.Generic.List[string]]::new()
    $sb = [System.Text.StringBuilder]::new()
    $inToken = $false
    $i = 0
    $n = $Command.Length

    while ($i -lt $n) {
        $c = $Command[$i]

        if ($c -eq '`' -and $i + 1 -lt $n) {
            $next = $Command[$i + 1]
            # A backtick before whitespace is a line continuation, not a character.
            if (-not [char]::IsWhiteSpace($next)) { [void]$sb.Append($next); $inToken = $true }
            $i += 2
            continue
        }

        if ($c -eq "'") {
            $i++
            while ($i -lt $n) {
                if ($Command[$i] -eq "'") {
                    if ($i + 1 -lt $n -and $Command[$i + 1] -eq "'") { [void]$sb.Append("'"); $i += 2; continue }
                    $i++
                    break
                }
                [void]$sb.Append($Command[$i])
                $i++
            }
            $inToken = $true
            continue
        }

        if ($c -eq '"') {
            $i++
            while ($i -lt $n) {
                if ($Command[$i] -eq '`' -and $i + 1 -lt $n) { [void]$sb.Append($Command[$i + 1]); $i += 2; continue }
                if ($Command[$i] -eq '"') { $i++; break }
                [void]$sb.Append($Command[$i])
                $i++
            }
            $inToken = $true
            continue
        }

        if ([char]::IsWhiteSpace($c) -or $c -eq ';' -or $c -eq '|' -or $c -eq '&') {
            if ($inToken) {
                $tokens.Add($sb.ToString())
                [void]$sb.Clear()
                $inToken = $false
            }
            $endsStatement = $c -eq ';' -or $c -eq '|' -or $c -eq '&' -or $c -eq "`n" -or $c -eq "`r"
            if ($endsStatement -and $tokens.Count -gt 0) {
                $Segments.Add($tokens.ToArray())
                $tokens.Clear()
            }
            $i++
            continue
        }

        [void]$sb.Append($c)
        $inToken = $true
        $i++
    }

    if ($inToken) { $tokens.Add($sb.ToString()) }
    if ($tokens.Count -gt 0) { $Segments.Add($tokens.ToArray()) }
}

# --- GitHub Issue Forms guidance (references/issue-templates.md) -------------
# Self-contained minimal Issue Forms reader: the guard is copied byte-for-byte
# into the consumer repo, so it reads .github/ISSUE_TEMPLATE/*.yml itself. Only
# the title prefix and each required field label matter here; any failure
# returns an empty list so the guard fails open.
function ConvertFrom-GuardScalar {
    param([string]$Raw)
    if ($null -eq $Raw) { return '' }
    $value = $Raw.Trim()
    if ($value.Length -ge 2 -and $value.StartsWith('"') -and $value.EndsWith('"')) {
        return ($value.Substring(1, $value.Length - 2) -replace '\\"', '"')
    }
    if ($value.Length -ge 2 -and $value.StartsWith("'") -and $value.EndsWith("'")) {
        return ($value.Substring(1, $value.Length - 2) -replace "''", "'")
    }
    return $value
}

function Add-GuardIssueFormField {
    param([string]$Type, [string]$Label, [bool]$Required, $Sections, $Seen)
    if ([string]::IsNullOrWhiteSpace($Type) -or $Type -eq 'markdown' -or -not $Required) { return }
    if ([string]::IsNullOrWhiteSpace($Label)) { return }
    $trimmed = $Label.Trim()
    $key = $trimmed.ToLowerInvariant()
    if ($Seen.ContainsKey($key)) { return }
    $Seen[$key] = $true
    $Sections.Add($trimmed)
}

function Read-GuardIssueForm {
    param([string]$Path, [string]$Stem)
    $title = ''
    $sections = [System.Collections.Generic.List[string]]::new()
    $seen = @{}
    try { $lines = [System.IO.File]::ReadAllLines($Path) } catch { return $null }
    $inBody = $false
    $itemIndent = -1
    $skipIndent = -1
    $currentType = ''
    $currentLabel = ''
    $currentRequired = $false

    foreach ($line in $lines) {
        $trim = $line.Trim()
        if ($skipIndent -ge 0) {
            if ($trim.Length -eq 0) { continue }
            if (($line.Length - $line.TrimStart().Length) -gt $skipIndent) { continue }
            $skipIndent = -1
        }
        if ($trim.Length -eq 0 -or $trim.StartsWith('#')) { continue }
        $indent = $line.Length - $line.TrimStart().Length
        if ($trim -match '^[A-Za-z0-9_-]+:\s*[|>][-+]?\s*$') {
            $skipIndent = $indent
            continue
        }
        if ($indent -eq 0 -and $trim -notmatch '^-\s') {
            $m = [regex]::Match($trim, '^(?<key>[A-Za-z0-9_-]+):(?<value>.*)$')
            if ($m.Success) {
                $key = $m.Groups['key'].Value
                if ($key -eq 'title') { $title = ConvertFrom-GuardScalar -Raw $m.Groups['value'].Value }
                $inBody = ($key -eq 'body')
                continue
            }
        }
        if (-not $inBody) { continue }
        if ($trim -match '^-\s+(?<rest>.*)$') {
            if ($itemIndent -lt 0) { $itemIndent = $indent }
            if ($indent -eq $itemIndent) {
                Add-GuardIssueFormField -Type $currentType -Label $currentLabel -Required $currentRequired -Sections $sections -Seen $seen
                $currentType = ''
                $currentLabel = ''
                $currentRequired = $false
                $tm = [regex]::Match($Matches['rest'].Trim(), '^type:\s*(?<v>.*)$')
                if ($tm.Success) { $currentType = (ConvertFrom-GuardScalar -Raw $tm.Groups['v'].Value).ToLowerInvariant() }
            }
            continue
        }
        if ($indent -le $itemIndent) { continue }
        $km = [regex]::Match($trim, '^(?<key>[A-Za-z0-9_-]+):(?<value>.*)$')
        if (-not $km.Success) { continue }
        $key = $km.Groups['key'].Value.ToLowerInvariant()
        $value = ConvertFrom-GuardScalar -Raw $km.Groups['value'].Value
        if ($key -eq 'type' -and [string]::IsNullOrWhiteSpace($currentType)) { $currentType = $value.ToLowerInvariant() }
        elseif ($key -eq 'label') { $currentLabel = $value }
        elseif ($key -eq 'required') { $currentRequired = ($value.Trim() -match '^(?i)true$') }
    }
    Add-GuardIssueFormField -Type $currentType -Label $currentLabel -Required $currentRequired -Sections $sections -Seen $seen

    $prefix = ''
    $pm = [regex]::Match($title, '^\s*(\[[^\]]+\])')
    if ($pm.Success) { $prefix = $pm.Groups[1].Value }
    return [pscustomobject]@{ Stem = $Stem; TitlePrefix = $prefix; RequiredSections = @($sections.ToArray()) }
}

function Get-IssueFormGuidance {
    $forms = [System.Collections.Generic.List[object]]::new()
    $dir = Join-Path -Path (Get-Location).Path -ChildPath '.github/ISSUE_TEMPLATE'
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    try {
        $files = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '\.(yml|yaml)$' -and $_.Name -notmatch '^config\.(yml|yaml)$'
            } | Sort-Object Name)
        foreach ($file in $files) {
            $form = Read-GuardIssueForm -Path $file.FullName -Stem ([System.IO.Path]::GetFileNameWithoutExtension($file.Name))
            if ($null -ne $form) { $forms.Add($form) }
        }
    }
    catch { return @() }
    return @($forms.ToArray())
}

function Get-GuardBodyViolations {
    # Checks a knowable draft body against the matched form: required sections
    # and the written acceptance-criteria checklist item. Returns phrases.
    param([string]$Body, $Form)
    $violations = [System.Collections.Generic.List[string]]::new()
    $lines = @()
    if ($null -ne $Body) { $lines = $Body -split "`r?`n" }
    $headings = [System.Collections.Generic.List[object]]::new()
    $inFence = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^\s{0,3}(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        $m = [regex]::Match($line, '^\s{0,3}##\s+(?<label>.+?)\s*#*\s*$')
        if ($m.Success) {
            if ($headings.Count -gt 0) { $headings[$headings.Count - 1].EndLine = $i }
            $headings.Add([pscustomobject]@{ Label = $m.Groups['label'].Value.Trim(); StartLine = $i; EndLine = $lines.Count })
        }
    }
    $labels = @($headings | ForEach-Object { $_.Label.ToLowerInvariant() })
    $missing = @()
    foreach ($section in @($Form.RequiredSections)) {
        if ($labels -notcontains $section.Trim().ToLowerInvariant()) { $missing += "'## $section'" }
    }
    if ($missing.Count -gt 0) {
        $violations.Add("the required section(s) $($missing -join ', ') of the '$($Form.Stem)' issue form")
    }
    foreach ($heading in $headings) {
        if ($heading.Label -notmatch '(?i)acceptance\s+criteri') { continue }
        $written = $false
        if ($heading.EndLine -gt ($heading.StartLine + 1)) {
            foreach ($line in @($lines[($heading.StartLine + 1)..($heading.EndLine - 1)])) {
                $im = [regex]::Match($line, '^\s*[-*+][ \t]+\[[ xX]\][ \t]+(.+)$')
                if (-not $im.Success) { continue }
                $rest = $im.Groups[1].Value
                $rest = $rest -replace '<[^>]*>', ' '
                $rest = $rest -replace '(?i)\b(TBD|TODO|FIXME)\b', ' '
                $rest = $rest -replace '\.\.\.|…', ' '
                $rest = $rest -replace '[^0-9A-Za-z\u00C0-\uFFFF]', ''
                if ($rest.Length -gt 0) { $written = $true; break }
            }
        }
        if (-not $written) {
            $violations.Add("at least one written acceptance-criteria checklist item ('- [ ] ...') under '## $($heading.Label)' of the '$($Form.Stem)' issue form")
        }
    }
    return @($violations.ToArray())
}

# Resolves a parent issue's native type for the parent/child type rule.
# ISSUE_TRACKING_PARENT_TYPE_MAP ("1386=Task,1577=Feature") is the test seam:
# when the variable is defined - including empty - no gh call is made. Otherwise
# one REST read of the issue (which carries .type.name) using the manifest
# `repo`. Returns $null on any failure: the guard allows rather than guesses.
function Get-ParentNativeType {
    param([string]$ParentNumber, [string]$Repo)
    if ($null -ne $env:ISSUE_TRACKING_PARENT_TYPE_MAP) {
        foreach ($entry in ($env:ISSUE_TRACKING_PARENT_TYPE_MAP -split '[,;]')) {
            $m = [regex]::Match($entry.Trim(), '^(?<n>\d+)\s*=\s*(?<t>.+)$')
            if ($m.Success -and $m.Groups['n'].Value -eq $ParentNumber) { return $m.Groups['t'].Value.Trim() }
        }
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($Repo)) { return $null }
    try {
        $gh = if ([string]::IsNullOrWhiteSpace($env:ISSUE_TRACKING_GH_CMD)) { 'gh' } else { $env:ISSUE_TRACKING_GH_CMD }
        $out = & $gh api "repos/$Repo/issues/$ParentNumber" --jq '.type.name' 2>$null
        if ($LASTEXITCODE -ne 0 -or $null -eq $out) { return $null }
        $text = (($out | ForEach-Object { "$_" }) -join ' ').Trim()
        if ($text.Length -eq 0 -or $text -eq 'null') { return $null }
        return $text
    }
    catch { return $null }
}

# Lists the repo's milestone titles, or $null when the lookup is unavailable.
# ISSUE_TRACKING_EXISTING_MILESTONES ("Milestone 2612,Milestone 2701") is the
# test seam: when the variable is defined - including empty - no gh call is made.
function Get-RepoMilestoneTitles {
    param([string]$Repo)
    if ($null -ne $env:ISSUE_TRACKING_EXISTING_MILESTONES) {
        return @($env:ISSUE_TRACKING_EXISTING_MILESTONES -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    if ([string]::IsNullOrWhiteSpace($Repo)) { return $null }
    try {
        $gh = if ([string]::IsNullOrWhiteSpace($env:ISSUE_TRACKING_GH_CMD)) { 'gh' } else { $env:ISSUE_TRACKING_GH_CMD }
        $out = & $gh api "repos/$Repo/milestones?state=all&per_page=100" --paginate --jq '.[].title' 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    }
    catch { return $null }
}

# Returns the filing-contract requirement(s) a `gh issue create` statement breaks,
# as a readable phrase, or $null when the statement satisfies the contract.
function Get-IssueFilingViolation {
    param([string[]]$Tokens, [string]$ExpectedMilestone, [object[]]$Forms, [string]$Repo)

    # `#` at a token boundary starts a comment: the rest of the statement is
    # prose. This is applied while consuming options (below), so a `--body`
    # value such as "## Goal" is never mistaken for a comment.
    $effective = $Tokens

    for ($i = 0; $i + 2 -lt $effective.Count; $i++) {
        if ($effective[$i] -match '^#') { break }
        if ($effective[$i] -notmatch '^(?i)gh(\.exe)?$') { continue }
        if ($effective[$i + 1] -notmatch '^(?i)issue$') { continue }
        if ($effective[$i + 2] -notmatch '^(?i)create$') { continue }

        # `--help` / `-h` prints usage; it files nothing.
        $isHelp = $false
        for ($k = $i + 3; $k -lt $effective.Count; $k++) {
            $helpToken = $effective[$k]
            if ($helpToken -match '^#') { break }
            if ($helpToken -ieq '--help' -or $helpToken -ieq '-h') { $isHelp = $true; break }
        }
        if ($isHelp) { continue }

        $hasParent = $false
        $parentValue = $null
        $childType = $null
        $milestoneValues = [System.Collections.Generic.List[string]]::new()
        $titleValue = $null
        $bodyValue = $null
        $bodyKnown = $false
        $bodyFilePath = $null

        for ($j = $i + 3; $j -lt $effective.Count; $j++) {
            $token = $effective[$j]
            if ($token -match '^#') { break }
            $nextIsValue = $j + 1 -lt $effective.Count -and $effective[$j + 1] -notmatch '^-'

            if ($token -match '^(?i)--parent=(?<v>.*)$') {
                if ($Matches['v'].Trim().Length -gt 0) { $hasParent = $true; $parentValue = $Matches['v'].Trim() }
            }
            elseif ($token -ieq '--parent') {
                if ($nextIsValue) {
                    if ($effective[$j + 1].Trim().Length -gt 0) { $hasParent = $true; $parentValue = $effective[$j + 1].Trim() }
                    $j++
                }
            }
            elseif ($token -ieq '--milestone' -or $token -ieq '-m') {
                if ($nextIsValue) {
                    if ($effective[$j + 1].Trim().Length -gt 0) { $milestoneValues.Add($effective[$j + 1]) }
                    $j++
                }
            }
            elseif ($token -match '^(?i)(?:--milestone|-m)=(?<v>.*)$') {
                if ($Matches['v'].Trim().Length -gt 0) { $milestoneValues.Add($Matches['v']) }
            }
            elseif ($token -match '^(?i)-m(?<v>[^-=].*)$') {
                if ($Matches['v'].Trim().Length -gt 0) { $milestoneValues.Add($Matches['v']) }
            }
            elseif ($token -match '^(?i)--title=(?<v>.*)$') {
                $titleValue = $Matches['v']
            }
            elseif ($token -ieq '--title' -or $token -ieq '-t') {
                if ($nextIsValue) { $titleValue = $effective[$j + 1]; $j++ }
            }
            elseif ($token -match '^(?i)--body=(?<v>.*)$') {
                $bodyValue = $Matches['v']
                $bodyKnown = $true
            }
            elseif ($token -ieq '--body' -or $token -ieq '-b') {
                if ($nextIsValue) { $bodyValue = $effective[$j + 1]; $bodyKnown = $true; $j++ }
            }
            elseif ($token -match '^(?i)--body-file=(?<v>.*)$') {
                $bodyFilePath = $Matches['v']
            }
            elseif ($token -ieq '--body-file' -or $token -ieq '-F') {
                if ($nextIsValue) { $bodyFilePath = $effective[$j + 1]; $j++ }
            }
            elseif ($token -match '^(?i)--type=(?<v>.*)$') {
                if ($Matches['v'].Trim().Length -gt 0) { $childType = $Matches['v'].Trim() }
            }
            elseif ($token -ieq '--type') {
                if ($nextIsValue) { $childType = $effective[$j + 1].Trim(); $j++ }
            }
        }

        $problems = [System.Collections.Generic.List[string]]::new()
        # A Theme is the root issue type: no parent exists to name, so the parent
        # requirement does not apply to --type Theme. Every other type still needs one.
        $isRootTheme = ($null -ne $childType -and $childType -ieq 'Theme')
        if (-not $hasParent -and -not $isRootTheme) { $problems.Add('a native parent issue (--parent <number>)') }

        if ($milestoneValues.Count -eq 0) {
            if ($ExpectedMilestone) {
                $problems.Add("the active milestone (--milestone `"$ExpectedMilestone`")")
            }
            else {
                $problems.Add('a milestone (--milestone <name>)')
            }
        }
        elseif ($ExpectedMilestone) {
            $matchesActive = $false
            foreach ($value in $milestoneValues) {
                if ($value.Trim() -ieq $ExpectedMilestone) { $matchesActive = $true; break }
            }
            if (-not $matchesActive) {
                $got = $milestoneValues[$milestoneValues.Count - 1].Trim()
                $problems.Add("the active milestone (--milestone `"$ExpectedMilestone`", not `"$got`")")
            }
            else {
                $titles = Get-RepoMilestoneTitles -Repo $Repo
                if ($null -ne $titles -and @($titles | Where-Object { $_ -ieq $ExpectedMilestone }).Count -eq 0) {
                    $problems.Add("an active milestone that exists in $Repo (--milestone `"$ExpectedMilestone`" resolves for the filing date but $Repo has no such milestone yet) - create it with ensure-active-milestone.ps1")
                }
            }
        }

        if ($null -ne $parentValue -and $parentValue -match '^\d+$' -and -not [string]::IsNullOrWhiteSpace($childType)) {
            $parentType = Get-ParentNativeType -ParentNumber $parentValue -Repo $Repo
            if (-not [string]::IsNullOrWhiteSpace($parentType) -and $parentType.Trim() -ieq $childType) {
                $problems.Add("a native type that differs from its parent's (--type $childType repeats parent #$parentValue, also $parentType) - file the child under the theme issue or pick the type its work really is")
            }
        }

        # No Issue Form exists for the Theme type, so a root Theme is exempt from
        # the form mirroring as well as from the parent requirement.
        if (-not $isRootTheme -and $null -ne $Forms -and @($Forms).Count -gt 0) {
            $prefixed = @($Forms | Where-Object { -not [string]::IsNullOrWhiteSpace($_.TitlePrefix) })
            $matched = $null
            if ($prefixed.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($titleValue)) {
                foreach ($candidate in $prefixed) {
                    if ($titleValue.Trim().StartsWith($candidate.TitlePrefix, [System.StringComparison]::OrdinalIgnoreCase)) { $matched = $candidate; break }
                }
                if ($null -eq $matched) {
                    $prefixes = (@($prefixed) | ForEach-Object { $_.TitlePrefix }) -join ', '
                    $problems.Add("a title starting with one of the GitHub Issue Form prefixes ($prefixes) - got '$($titleValue.Trim())'")
                }
            }
            if ($null -ne $matched) {
                $bodyText = $null
                if ($bodyKnown) { $bodyText = $bodyValue }
                elseif (-not [string]::IsNullOrWhiteSpace($bodyFilePath) -and $bodyFilePath -ne '-') {
                    $candidatePath = $bodyFilePath
                    if (-not [System.IO.Path]::IsPathRooted($candidatePath)) {
                        $candidatePath = Join-Path -Path (Get-Location).Path -ChildPath $candidatePath
                    }
                    if (Test-Path -LiteralPath $candidatePath) {
                        try { $bodyText = [System.IO.File]::ReadAllText($candidatePath) } catch { $bodyText = $null }
                    }
                }
                if ($null -ne $bodyText) {
                    foreach ($phrase in @(Get-GuardBodyViolations -Body $bodyText -Form $matched)) { $problems.Add($phrase) }
                }
            }
        }

        if ($problems.Count -gt 0) { return ($problems -join '; ') }
    }
    return $null
}

$violation = $null
try {
    # Always drain stdin: the harness writes the hook payload there.
    $raw = [Console]::In.ReadToEnd()
    $manifest = Get-TrackerManifest

    if ($null -ne $manifest -and ([string]$manifest.tracker) -ieq 'github' -and -not [string]::IsNullOrWhiteSpace($raw)) {
        $expectedMilestone = $null
        $milestoneProperty = $manifest.PSObject.Properties['activeMilestone']
        if ($null -ne $milestoneProperty -and -not [string]::IsNullOrWhiteSpace([string]$milestoneProperty.Value)) {
            $expectedMilestone = Resolve-ActiveMilestoneName -Template ([string]$milestoneProperty.Value).Trim() -Date (Get-FilingDate -AsOfValue $AsOf)
        }

        $payload = $raw | ConvertFrom-Json
        $forms = @(Get-IssueFormGuidance)
        $repoValue = $null
        $repoProperty = $manifest.PSObject.Properties['repo']
        if ($null -ne $repoProperty -and -not [string]::IsNullOrWhiteSpace([string]$repoProperty.Value)) {
            $repoValue = ([string]$repoProperty.Value).Trim()
        }

        # A single call carries toolName/toolArgs; the envelope carries toolCalls[].
        $calls = [System.Collections.Generic.List[object]]::new()
        $envelope = Get-Value -Object $payload -Names @('toolCalls')
        if ($null -ne $envelope) { foreach ($c in @($envelope)) { $calls.Add($c) } }
        else { $calls.Add($payload) }

        foreach ($call in $calls) {
            $name = [string](Get-Value -Object $call -Names @('name', 'toolName'))
            if ($name -ne 'powershell') { continue }

            $toolArgs = Get-Value -Object $call -Names @('args', 'toolArgs', 'tool_input', 'arguments')
            if ($toolArgs -is [string]) {
                try { $toolArgs = $toolArgs | ConvertFrom-Json } catch { $toolArgs = $null }
            }
            if ($null -eq $toolArgs) { continue }

            $command = Get-Value -Object $toolArgs -Names @('command')
            if ($command -isnot [string] -or [string]::IsNullOrWhiteSpace($command)) { continue }

            $segments = [System.Collections.Generic.List[object]]::new()
            Split-CommandSegments -Command (Remove-HereStringBodies -Command $command) -Segments $segments
            foreach ($segment in $segments) {
                $found = Get-IssueFilingViolation -Tokens $segment -ExpectedMilestone $expectedMilestone -Forms $forms -Repo $repoValue
                if ($found) { $violation = $found; break }
            }
            if ($violation) { break }
        }
    }
}
catch {
    # Fail-open: a hook bug must never deny a tool call.
    $violation = $null
}

if ($violation) {
    $reason = "The issue-tracking filing contract requires every new issue to carry $violation. " +
        "Pass --parent <owning theme or epic issue> (a native sub-issue link, not a body reference) and " +
        "--milestone `"<active milestone>`" (the repo's single active milestone, declared by activeMilestone " +
        "in .issues/issue-tracker.json; see the issue-tracking skill references/filing-contract.md). " +
        "When the repo ships GitHub Issue Forms (.github/ISSUE_TEMPLATE/*.yml), mirror one form: use its " +
        "title prefix and its required `## <label>` sections, with at least one written acceptance-criteria " +
        "checklist item (references/issue-templates.md). " +
        "A Theme is the root issue type: file it with --type Theme and no --parent. " +
        "A child issue's native type must differ from its parent's (file it under the theme issue or pick the type its work really is). " +
        "If the parent, active milestone or form is unclear, ask the user instead of filing without one. " +
        "Backfill an already-filed issue with: gh issue edit <n> --parent <n> --milestone `"<name>`"."
    @{ permissionDecision = 'deny'; permissionDecisionReason = $reason } | ConvertTo-Json -Compress
}
exit 0
