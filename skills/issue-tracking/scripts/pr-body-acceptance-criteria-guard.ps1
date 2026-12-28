<#
.SYNOPSIS
    preToolUse hook: a pull request body may not restate an issue's acceptance criteria.
.DESCRIPTION
    Registered in .github/hooks/hooks.json for the `powershell` tool by the
    issue-tracking skill's wire-pr-body-guard.ps1. The issue body's
    acceptance-criteria checkbox list is the single record of criterion status
    (references/issue-templates.md, "The Acceptance Criteria Status Surface"),
    ticked by editing the issue body. A pull request body that repeats the
    checklist in a section of its own creates a second, stale copy of that record.

    Denies `gh pr create` / `gh pr edit` when the body - inline `--body`/`-b`, a `--body-file`
    whose file exists locally, or a PowerShell here-string body - carries a markdown heading
    naming acceptance criteria (`## Acceptance criteria`, `## Acceptance criteria for #12`).
    Allows every other command, a body that only references the issue, and prose that merely
    mentions the criteria.

    Contract: payload JSON on stdin (a single call with toolName/toolArgs, or a toolCalls[]
    envelope), verdict on stdout as
    {"permissionDecision":"deny","permissionDecisionReason":"..."}; exit 0 always and prints
    nothing when it allows. Fail-open: a hook bug must never lock a session.
#>
$ErrorActionPreference = 'Stop'

$script:HeadingPattern = '(?im)^[ \t]{0,3}#{1,6}[ \t]*acceptance[ \t]+criteria\b'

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

function Split-HereStrings {
    <#
        Returns the command with here-string bodies removed plus each here-string body.
        A here-string body is data, not commands, so it must not be tokenized as statements
        but is exactly what a `gh pr create --body @'...'@` body carries.
    #>
    param([string]$Command)
    $kept = [System.Collections.Generic.List[string]]::new()
    $bodies = [System.Collections.Generic.List[string]]::new()
    $terminator = $null
    $current = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($Command -split "`r?`n")) {
        if ($null -ne $terminator) {
            if ($line.Trim() -eq $terminator) {
                $bodies.Add(($current -join "`n"))
                $current.Clear()
                $terminator = $null
            }
            else {
                $current.Add($line)
            }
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
    return [pscustomobject]@{
        Code   = ($kept -join "`n")
        Bodies = $bodies
    }
}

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
                if ($Command[$i] -eq '`' -and $i + 1 -lt $n) {
                    # PowerShell double-quoted escapes: evaluate the newline-bearing ones so a
                    # `--body "## Acceptance criteria..."` argument is seen as the text it becomes.
                    $esc = $Command[$i + 1]
                    switch -CaseSensitive ($esc) {
                        'n' { [void]$sb.Append("`n") }
                        'r' { [void]$sb.Append("`r") }
                        't' { [void]$sb.Append("`t") }
                        default { [void]$sb.Append($esc) }
                    }
                    $i += 2
                    continue
                }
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

function Resolve-BodyFileText {
    param([string]$Value, [string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq '-') { return $null }
    try {
        $path = if ([System.IO.Path]::IsPathRooted($Value)) { $Value }
                 elseif (-not [string]::IsNullOrWhiteSpace($Cwd)) { Join-Path $Cwd $Value }
                 else { $Value }
        if (Test-Path -LiteralPath $path -PathType Leaf) { return [System.IO.File]::ReadAllText($path) }
    }
    catch { }
    return $null
}

function Get-PullRequestBodyTexts {
    <#
        Pulls every body text this `gh pr create|edit` statement supplies: inline
        `--body`/`-b`, the contents of `--body-file`/`-F`, and any here-string bodies
        present in the command.
    #>
    param([string[]]$Tokens, [string]$Cwd, [System.Collections.Generic.List[string]]$HereStringBodies)

    $texts = [System.Collections.Generic.List[string]]::new()

    $isPrEdit = $false
    for ($i = 0; $i + 2 -lt $Tokens.Count; $i++) {
        if ($Tokens[$i] -notmatch '^(?i)gh(\.exe)?$') { continue }
        if ($Tokens[$i + 1] -notmatch '^(?i)pr$') { continue }
        if ($Tokens[$i + 2] -notmatch '^(?i)(create|edit)$') { continue }
        $isPrEdit = $true
        for ($j = $i + 3; $j -lt $Tokens.Count; $j++) {
            $token = $Tokens[$j]
            $value = $null
            $isFile = $false

            if ($token -match '^(?i)--body-file=(?<v>.*)$') { $value = $Matches['v']; $isFile = $true }
            elseif ($token -match '^(?i)--body=(?<v>.*)$') { $value = $Matches['v'] }
            elseif ($token -match '^(?i)-F=(?<v>.*)$') { $value = $Matches['v']; $isFile = $true }
            elseif ($token -match '^(?i)-b=(?<v>.*)$') { $value = $Matches['v'] }
            elseif ($token -match '^(?i)(?:--body-file|-F)$') {
                if ($j + 1 -lt $Tokens.Count) { $value = $Tokens[$j + 1]; $j++ }
                $isFile = $true
            }
            elseif ($token -match '^(?i)(?:--body|-b)$') {
                if ($j + 1 -lt $Tokens.Count) { $value = $Tokens[$j + 1]; $j++ }
            }
            elseif ($token -match '^(?i)-F(?<v>[^-].*)$') { $value = $Matches['v']; $isFile = $true }
            elseif ($token -match '^(?i)-b(?<v>[^-].*)$') { $value = $Matches['v'] }

            if ($null -eq $value) { continue }
            if ($isFile) {
                $fileText = Resolve-BodyFileText -Value $value -Cwd $Cwd
                if ($null -ne $fileText) { $texts.Add($fileText) }
            }
            else {
                $texts.Add($value)
            }
        }
        break
    }

    if ($isPrEdit) {
        foreach ($body in $HereStringBodies) { $texts.Add($body) }
    }
    return $texts
}

function Test-BodyRestatesAcceptanceCriteria {
    param([string[]]$BodyTexts)
    foreach ($text in $BodyTexts) {
        if ([string]::IsNullOrWhiteSpace($text)) { continue }
        # An inline PowerShell `--body "..."` argument carries the backtick escapes verbatim in
        # the command text; they are newlines once PowerShell evaluates the string.
        $normalized = $text -replace '`r`n', "`n" -replace '`n', "`n" -replace '`r', "`n"
        if ($normalized -match $script:HeadingPattern) { return $true }
    }
    return $false
}

function Get-ViolationFromCommand {
    param([string]$Command, [string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $null }
    $split = Split-HereStrings -Command $Command
    $segments = [System.Collections.Generic.List[object]]::new()
    Split-CommandSegments -Command $split.Code -Segments $segments
    foreach ($segment in $segments) {
        $bodies = @(Get-PullRequestBodyTexts -Tokens $segment -Cwd $Cwd -HereStringBodies $split.Bodies)
        if ($bodies.Count -eq 0) { continue }
        if (Test-BodyRestatesAcceptanceCriteria -BodyTexts $bodies) {
            return (@($bodies) | Where-Object { ($_ -replace '`r`n', "`n" -replace '`n', "`n" -replace '`r', "`n") -match $script:HeadingPattern } | Select-Object -First 1)
        }
    }
    return $null
}

if ($MyInvocation.InvocationName -eq '.') {
    return
}

$violatingLine = $null
try {
    $raw = [Console]::In.ReadToEnd()
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $payload = $raw | ConvertFrom-Json

        $cwd = Get-Value -Object $payload -Names @('cwd', 'workingDirectory')
        if ([string]::IsNullOrWhiteSpace([string]$cwd)) { $cwd = (Get-Location).Path }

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

            $hit = Get-ViolationFromCommand -Command $command -Cwd ([string]$cwd)
            if ($hit) { $violatingLine = $hit; break }
        }
    }
}
catch {
    # Fail-open: a hook bug must never deny a tool call.
    $violatingLine = $null
}

if ($violatingLine) {
    $heading = ([string]$violatingLine).Trim()
    $reason = "A pull request body must not restate the issue's acceptance criteria (found heading '$heading'). " +
        "The issue body's acceptance-criteria checkboxes are the single record of criterion status: tick the criteria " +
        "satisfied by this change in the issue body ('gh issue edit <issue> --body-file <file>'), and let the pull " +
        "request body only reference the issue (for example 'Refs: #<issue>' plus a pointer that the criteria are " +
        "ticked on the issue). Remove the acceptance-criteria section from the pull request body " +
        "(issue-tracking skill, references/issue-templates.md, 'The Acceptance Criteria Status Surface')."
    @{ permissionDecision = 'deny'; permissionDecisionReason = $reason } | ConvertTo-Json -Compress
}
exit 0
