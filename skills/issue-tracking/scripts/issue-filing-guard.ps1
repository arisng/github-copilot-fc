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
    -AsOf yyyy-MM-dd / ISSUE_TRACKING_ASOF for a fixed date). Everything else
    passes: gh issue edit backfills, read-only calls, comments, here-string
    bodies, and quoted prose.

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

# Returns the filing-contract requirement(s) a `gh issue create` statement breaks,
# as a readable phrase, or $null when the statement satisfies the contract.
function Get-IssueFilingViolation {
    param([string[]]$Tokens, [string]$ExpectedMilestone)

    # `#` at a token boundary starts a comment: the rest of the statement is prose.
    $effective = [System.Collections.Generic.List[string]]::new()
    foreach ($token in $Tokens) {
        if ($token -match '^#') { break }
        $effective.Add($token)
    }

    for ($i = 0; $i + 2 -lt $effective.Count; $i++) {
        if ($effective[$i] -notmatch '^(?i)gh(\.exe)?$') { continue }
        if ($effective[$i + 1] -notmatch '^(?i)issue$') { continue }
        if ($effective[$i + 2] -notmatch '^(?i)create$') { continue }

        $hasParent = $false
        $milestoneValues = [System.Collections.Generic.List[string]]::new()

        for ($j = $i + 3; $j -lt $effective.Count; $j++) {
            $token = $effective[$j]
            $nextIsValue = $j + 1 -lt $effective.Count -and $effective[$j + 1] -notmatch '^-'

            if ($token -match '^(?i)--parent=(?<v>.*)$') {
                if ($Matches['v'].Trim().Length -gt 0) { $hasParent = $true }
            }
            elseif ($token -ieq '--parent') {
                if ($nextIsValue) {
                    if ($effective[$j + 1].Trim().Length -gt 0) { $hasParent = $true }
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
        }

        $problems = [System.Collections.Generic.List[string]]::new()
        if (-not $hasParent) { $problems.Add('a native parent issue (--parent <number>)') }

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
                $found = Get-IssueFilingViolation -Tokens $segment -ExpectedMilestone $expectedMilestone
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
        "If the parent or active milestone is unclear, ask the user instead of filing without one. " +
        "Backfill an already-filed issue with: gh issue edit <n> --parent <n> --milestone `"<name>`"."
    @{ permissionDecision = 'deny'; permissionDecisionReason = $reason } | ConvertTo-Json -Compress
}
exit 0
