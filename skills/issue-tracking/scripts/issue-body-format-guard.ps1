<#
.SYNOPSIS
    preToolUse hook: an issue body must keep its markdown line structure.
.DESCRIPTION
    Registered in .github/hooks/hooks.json for the `powershell` tool. Issue bodies are
    authored as multi-line markdown; a body whose newlines were replaced by spaces
    collapses every `##` heading, list and checkbox into one unreadable line.

    That collapse has a repeatable cause in PowerShell: a native command's output
    assigned to a variable (`$body = gh issue view 1 --json body --jq .body`) is a
    string array, not a string. Passing that array where a `string` is expected -
    `[IO.File]::WriteAllText($path, $body)` or `--body "$body"` - joins the lines with
    $OFS (a space) and the whole body lands on one line. The guard checks the
    `gh issue create|edit` call for both the cause and the symptom:

      1. Same-command array coercion. A variable assigned from a native command (or a
         method call on one) that is then passed bare to WriteAllText/AppendAllText or
         interpolated into an inline `--body "..."` in the same command.
      2. Collapsed markdown content. The body supplied to `gh issue create|edit` -
         inline `--body`/`-b`, the file of `--body-file`/`-F` (with `$env:NAME` and
         `%NAME%` resolved so a `$env:TEMP` scratch file is read), or a here-string -
         has no line breaks while carrying markdown headings/checkboxes, or has two
         heading markers on one physical line.

    Denies with the fix named (join explicitly with `-join "`n"`); allows every other
    command, a properly line-structured body, and a body file that cannot be read.

    Contract: payload JSON on stdin (a single call with toolName/toolArgs, or a
    toolCalls[] envelope), verdict on stdout as
    {"permissionDecision":"deny","permissionDecisionReason":"..."}; exit 0 always.
    It prints NOTHING when it allows. Fail-open by design: a bug in this hook must
    never lock a session, so every error path exits 0 and allows.
#>
$ErrorActionPreference = 'Stop'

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
        but is still candidate body text for `gh issue ... --body`.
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

function Expand-PathText {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Value }
    $v = [Environment]::ExpandEnvironmentVariables($Value)
    $v = [regex]::Replace($v, '\$env:(?<n>[A-Za-z_][A-Za-z0-9_]*)', {
            param($m)
            $resolved = [Environment]::GetEnvironmentVariable($m.Groups['n'].Value)
            if ($null -eq $resolved) { $m.Value } else { $resolved }
        })
    return $v
}

function Resolve-BodyFileText {
    param([string]$Value, [string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq '-') { return $null }
    try {
        $raw = $Value.Trim().Trim('"').Trim("'")
        $expanded = Expand-PathText -Value $raw
        $path = if ([System.IO.Path]::IsPathRooted($expanded)) { $expanded }
                elseif (-not [string]::IsNullOrWhiteSpace($Cwd)) { Join-Path $Cwd $expanded }
                else { $expanded }
        if (Test-Path -LiteralPath $path -PathType Leaf) { return [System.IO.File]::ReadAllText($path) }
    }
    catch { }
    return $null
}

function Test-IssueMutationSegment {
    param([string[]]$Tokens)
    if ($Tokens.Count -lt 3) { return $false }
    if ($Tokens[0] -notmatch '^(?i)gh(\.exe)?$') { return $false }
    if ($Tokens[1] -notmatch '^(?i)issue$') { return $false }
    if ($Tokens[2] -notmatch '^(?i)(create|edit)$') { return $false }
    return $true
}

function Get-IssueBodyTexts {
    <#
        Pulls every body text this `gh issue create|edit` statement supplies: inline
        `--body`/`-b`, the contents of `--body-file`/`-F`, and any here-string bodies
        present in the command.
    #>
    param([string[]]$Tokens, [string]$Cwd, [System.Collections.Generic.List[string]]$HereStringBodies)

    $texts = [System.Collections.Generic.List[string]]::new()
    for ($j = 3; $j -lt $Tokens.Count; $j++) {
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

    foreach ($body in $HereStringBodies) { $texts.Add($body) }
    return $texts
}

function Test-CollapsedMarkdown {
    <#
        True when a body lost its line structure: the whole body is one line carrying
        markdown block syntax, or a single physical line carries two heading markers /
        a heading after prose.
    #>
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $normalized = $Text -replace "`r`n", "`n" -replace "`r", "`n"
    $normalized = $normalized -replace '`r`n', "`n" -replace '`n', "`n" -replace '`r', "`n"
    $lines = @($normalized -split "`n")

    if ($lines.Count -eq 1) {
        if ($normalized.Length -ge 120) {
            if ($normalized -match '(?:^|[ \t])#{2,6}[ \t]+\S') { return $true }
            if ($normalized -match '\[[ xX]\]') { return $true }
        }
    }

    $headingPattern = '(?:^|[ \t])#{2,6}[ \t]+\S'
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $headings = [regex]::Matches($line, $headingPattern)
        if ($headings.Count -ge 2) { return $true }
        if ($line -match '\S[ \t]+#{2,6}[ \t]+[A-Za-z]') {
            $withoutCode = [regex]::Replace($line, '`[^`]*`', '')
            if ($withoutCode -match '\S[ \t]+#{2,6}[ \t]+[A-Za-z]') { return $true }
        }
    }
    return $false
}

function Get-RiskyBodyWriteDetail {
    <#
        Detects the PowerShell array-coercion cause inside one command: a variable that
        holds a native command's line array (or a method call on it) passed bare to a
        string parameter that writes the issue body.
    #>
    param([string]$Code)
    if ($Code -notmatch '(?i)gh(?:\.exe)?\s+issue\s+(?:create|edit)\b') { return $null }

    $tracked = @{}
    $keywords = '^(?i)(if|elseif|else|foreach|for|while|switch|return|throw|try|catch|finally|param|function|default|begin|process|end|new)$'

    foreach ($line in ($Code -split "`r?`n")) {
        $m = [regex]::Match($line, '^\s*\$(?<n>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?<rhs>.+?)\s*$')
        if (-not $m.Success) { continue }
        $name = $m.Groups['n'].Value
        $rhs = $m.Groups['rhs'].Value
        if ($rhs -match '(?i)-join\b|\[string\]::Join|\[string\]\s*\(') { continue }

        $refsTracked = $false
        foreach ($t in $tracked.Keys) {
            if ($rhs -match ('\$' + [regex]::Escape($t) + '\b')) { $refsTracked = $true; break }
        }
        if ($refsTracked) { $tracked[$name] = $true; continue }

        if ($rhs -match '^[A-Za-z_./\\][A-Za-z0-9_./\\:-]*(\.exe)?(\s|$)') {
            $first = ($rhs -split '\s+')[0]
            if ($first -notmatch $keywords -and $rhs -notmatch '^(?i)(true|false|null)\b') {
                $tracked[$name] = $true
            }
        }
    }
    if ($tracked.Count -eq 0) { return $null }

    foreach ($m in [regex]::Matches($Code, '(?i)(?:WriteAllText|AppendAllText)\s*\((?<args>[^)]*)\)')) {
        $parts = $m.Groups['args'].Value -split ',', 2
        if ($parts.Count -lt 2) { continue }
        $valueExpr = $parts[1].Trim()
        if ($valueExpr -match '(?i)-join\b|\[string\]::Join|@\(' ) { continue }
        $varMatch = [regex]::Match($valueExpr, '^\s*\$(?<n>[A-Za-z_][A-Za-z0-9_]*)')
        if ($varMatch.Success -and $tracked.ContainsKey($varMatch.Groups['n'].Value)) {
            return "WriteAllText(..., $valueExpr)"
        }
    }

    foreach ($m in [regex]::Matches($Code, '(?i)(?:--body|-b)\s+"(?<v>[^"]*)"')) {
        $v = $m.Groups['v'].Value
        if ($v -match '(?i)-join\b') { continue }
        foreach ($t in $tracked.Keys) {
            if ($v -match ('\$' + [regex]::Escape($t) + '\b')) { return "--body `"$v`"" }
        }
    }

    return $null
}

function Get-IssueBodyViolation {
    param([string]$Command, [string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $null }

    $split = Split-HereStrings -Command $Command

    $risky = Get-RiskyBodyWriteDetail -Code $split.Code
    if ($risky) {
        return [pscustomobject]@{
            Kind   = 'array-coercion'
            Detail = $risky
        }
    }

    $segments = [System.Collections.Generic.List[object]]::new()
    Split-CommandSegments -Command $split.Code -Segments $segments
    foreach ($segment in $segments) {
        if (-not (Test-IssueMutationSegment -Tokens $segment)) { continue }
        $bodies = @(Get-IssueBodyTexts -Tokens $segment -Cwd $Cwd -HereStringBodies $split.Bodies)
        foreach ($body in $bodies) {
            if (Test-CollapsedMarkdown -Text $body) {
                return [pscustomobject]@{
                    Kind   = 'collapsed-body'
                    Detail = $body
                }
            }
        }
    }
    return $null
}

if ($MyInvocation.InvocationName -eq '.') {
    return
}

$violation = $null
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

            $violation = Get-IssueBodyViolation -Command $command -Cwd ([string]$cwd)
            if ($violation) { break }
        }
    }
}
catch {
    # Fail-open: a hook bug must never deny a tool call.
    $violation = $null
}

if ($violation) {
    if ($violation.Kind -eq 'array-coercion') {
        $reason = "An issue body edit would collapse its markdown onto one line: $($violation.Detail) " +
            "passes a PowerShell line array (native command output, or a method call on it) where a string is " +
            'expected, so the lines join with $OFS (a space). Build a string explicitly - ' +
            '($text -join "`n") or [string]::Join([Environment]::NewLine, $text) - before writing the body ' +
            'file, then run gh issue edit <n> --body-file <file>.'
    }
    else {
        $preview = $violation.Detail
        if ($preview.Length -gt 120) { $preview = $preview.Substring(0, 120) + '...' }
        $reason = "An issue body must keep its markdown line structure, but the body passed to gh issue is " +
            "collapsed onto one line (starts: '$preview'). Rejoin the lines with -join `"``n`" before writing " +
            'the body file, then re-run the gh issue command.'
    }
    @{ permissionDecision = 'deny'; permissionDecisionReason = $reason } | ConvertTo-Json -Compress
}
exit 0
