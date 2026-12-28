# GitHub Issue Forms reader and conformance checks for the issue-tracking
# skill (tracker: github).
#
# GitHub Issue Forms (.github/ISSUE_TEMPLATE/*.yml) are validated by the
# github.com web UI only; `gh issue create` and the API bypass every form
# validation. This library reads the forms a repo ships and derives each form's
# required filing shape - the title prefix and the required body sections
# (`## <label>` headings, in form order) - so issue-template.ps1 can emulate a
# form deterministically and check a draft title/body before posting
# (references/issue-templates.md, "GitHub Issue Forms").
#
# Dot-sourced by issue-template.ps1. The preToolUse filing guard is copied
# byte-for-byte into consumer repos and stays self-contained, so it carries its
# own minimal copy of this reader (Get-IssueFormGuidance in
# issue-filing-guard.ps1).

$script:GithubIssueFormsDir = '.github/ISSUE_TEMPLATE'
$script:GithubIssueAcLabelPattern = '(?i)acceptance\s+criteri'
$script:GithubIssueChecklistItemPattern = '^\s*[-*+][ \t]+\[[ xX]\][ \t]+(.+)$'

function ConvertFrom-IssueFormScalar {
    # Unquotes a YAML scalar the Issue Forms schema uses (plain, single-quoted,
    # or double-quoted). Quotes are the only YAML feature the form reader needs
    # beyond the block-scalar skip in Read-GithubIssueFormFile.
    param([string]$Raw)
    if ($null -eq $Raw) { return '' }
    $value = $Raw.Trim()
    if ($value.Length -ge 2 -and $value.StartsWith('"') -and $value.EndsWith('"')) {
        $inner = $value.Substring(1, $value.Length - 2)
        $inner = $inner -replace '\\\\', '\'
        $inner = $inner -replace '\\"', '"'
        return $inner
    }
    if ($value.Length -ge 2 -and $value.StartsWith("'") -and $value.EndsWith("'")) {
        return ($value.Substring(1, $value.Length - 2) -replace "''", "'")
    }
    return $value
}

function Get-IssueFormIndent {
    param([string]$Line)
    $count = 0
    while ($count -lt $Line.Length -and $Line[$count] -eq ' ') { $count++ }
    return $count
}

function Test-IssueFormChecklistText {
    # Same written-criterion rule as the local-markdown template gate: a
    # copied placeholder ('<observable outcome>', 'TBD', '...') names no
    # outcome a reviewer could check, so it does not count.
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $rest = $Text
    $rest = $rest -replace '<[^>]*>', ' '
    $rest = $rest -replace '(?i)\b(TBD|TODO|FIXME)\b', ' '
    $rest = $rest -replace '\.\.\.|…', ' '
    $rest = $rest -replace '[^0-9A-Za-z\u00C0-\uFFFF]', ''
    return ($rest.Length -gt 0)
}

function Read-GithubIssueFormFile {
    # Parses one GitHub Issue Form YAML file. Only the Issue Forms schema is
    # understood: top-level name/title/body, body list items (`- type:`,
    # `attributes.label`, `attributes.options`, `validations.required`), plus a
    # block-scalar skip (`placeholder: |`, `description: >`). Returns the form
    # record with a TitlePrefix (`[Task]` or '') and RequiredFields /
    # RequiredSections in form order.
    param([string]$Path, [string]$Stem, [string]$DisplayPath = '')

    $errors = [System.Collections.Generic.List[string]]::new()
    $name = ''
    $title = ''
    $items = [System.Collections.Generic.List[object]]::new()
    $current = $null
    $inBody = $false
    $itemIndent = -1
    $skipIndent = -1
    $optionsOpen = $false

    try { $lines = [System.IO.File]::ReadAllLines($Path) }
    catch { $lines = @() ; $errors.Add("$Stem`: unreadable issue form file ($($_.Exception.Message))") }

    foreach ($line in $lines) {
        $trim = $line.Trim()
        if ($skipIndent -ge 0) {
            if ($trim.Length -eq 0) { continue }
            if ((Get-IssueFormIndent -Line $line) -gt $skipIndent) { continue }
            $skipIndent = -1
        }
        if ($trim.Length -eq 0 -or $trim.StartsWith('#')) { continue }
        $indent = Get-IssueFormIndent -Line $line

        if ($trim -match '^[A-Za-z0-9_-]+:\s*[|>][-+]?\s*$') {
            $skipIndent = $indent
            $optionsOpen = $false
            continue
        }

        if ($indent -eq 0 -and $trim -notmatch '^-\s') {
            $optionsOpen = $false
            $m = [regex]::Match($trim, '^(?<key>[A-Za-z0-9_-]+):(?<value>.*)$')
            if ($m.Success) {
                $key = $m.Groups['key'].Value
                $value = ConvertFrom-IssueFormScalar -Raw $m.Groups['value'].Value
                if ($key -eq 'name') { $name = $value }
                elseif ($key -eq 'title') { $title = $value }
                $inBody = ($key -eq 'body')
                continue
            }
        }

        if (-not $inBody) { continue }

        if ($trim -match '^-\s+(?<rest>.*)$') {
            if ($itemIndent -lt 0 -or $indent -le $itemIndent) {
                if ($itemIndent -lt 0) { $itemIndent = $indent }
                if ($indent -eq $itemIndent) {
                    if ($null -ne $current) { $items.Add($current) }
                    $current = [pscustomobject]@{
                        Type     = ''
                        Label    = ''
                        Required = $false
                        Options  = [System.Collections.Generic.List[string]]::new()
                    }
                    $optionsOpen = $false
                    $typeMatch = [regex]::Match($Matches['rest'].Trim(), '^type:\s*(?<v>.*)$')
                    if ($typeMatch.Success) { $current.Type = (ConvertFrom-IssueFormScalar -Raw $typeMatch.Groups['v'].Value).ToLowerInvariant() }
                    continue
                }
            }
            if ($null -ne $current -and $optionsOpen -and $indent -gt $itemIndent) {
                $current.Options.Add((ConvertFrom-IssueFormScalar -Raw $Matches['rest'].Trim()))
                continue
            }
            continue
        }

        if ($null -eq $current -or $indent -le $itemIndent) { continue }
        $km = [regex]::Match($trim, '^(?<key>[A-Za-z0-9_-]+):(?<value>.*)$')
        if (-not $km.Success) { continue }
        $key = $km.Groups['key'].Value.ToLowerInvariant()
        $value = ConvertFrom-IssueFormScalar -Raw $km.Groups['value'].Value
        if ($key -eq 'type' -and [string]::IsNullOrWhiteSpace($current.Type)) {
            $current.Type = $value.ToLowerInvariant()
            $optionsOpen = $false
        }
        elseif ($key -eq 'label') {
            $current.Label = $value
            $optionsOpen = $false
        }
        elseif ($key -eq 'required') {
            $current.Required = ($value.Trim() -match '^(?i)true$')
            $optionsOpen = $false
        }
        elseif ($key -eq 'options') {
            $optionsOpen = [string]::IsNullOrWhiteSpace($value)
        }
        else {
            $optionsOpen = $false
        }
    }
    if ($null -ne $current) { $items.Add($current) }

    if ([string]::IsNullOrWhiteSpace($name)) { $errors.Add("$Stem`: missing the name: field") }
    if ($items.Count -eq 0) { $errors.Add("$Stem`: missing the body: field list") }

    $requiredFields = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    foreach ($item in $items) {
        if ([string]::IsNullOrWhiteSpace($item.Type) -or $item.Type -eq 'markdown') { continue }
        if (-not $item.Required) { continue }
        if ([string]::IsNullOrWhiteSpace($item.Label)) {
            $errors.Add("$Stem`: a required '$($item.Type)' field has no attributes.label")
            continue
        }
        $label = $item.Label.Trim()
        $key = $label.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $requiredFields.Add([pscustomobject]@{
                Label   = $label
                Type    = $item.Type
                Options = @($item.Options.ToArray())
            })
    }

    $prefix = ''
    $pm = [regex]::Match($title, '^\s*(\[[^\]]+\])')
    if ($pm.Success) { $prefix = $pm.Groups[1].Value }

    return [pscustomobject]@{
        Stem             = $Stem
        File             = $(if ([string]::IsNullOrWhiteSpace($DisplayPath)) { $Path } else { $DisplayPath })
        Name             = $name
        Title            = $title
        TitlePrefix      = $prefix
        RequiredFields   = @($requiredFields.ToArray())
        RequiredSections = @($requiredFields.ToArray() | ForEach-Object { $_.Label })
        Errors           = @($errors.ToArray())
    }
}

function Get-GithubIssueForms {
    # Reads every GitHub Issue Form under -Dir (default .github/ISSUE_TEMPLATE;
    # config.yml/config.yaml excluded - they configure the form chooser, not a
    # form). Returns @{ Dir; Exists; Forms; Errors }. A missing directory is not
    # an error: GitHub Issue Forms are optional.
    param([string]$Dir = $script:GithubIssueFormsDir)

    $forms = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $resolved = if ([System.IO.Path]::IsPathRooted($Dir)) { $Dir } else { Join-Path (Get-Location).Path $Dir }
    if (-not (Test-Path -LiteralPath $resolved)) {
        return [pscustomobject]@{ Dir = $Dir; Exists = $false; Forms = @(); Errors = @() }
    }
    $displayDir = $Dir -replace '\\', '/'
    $files = @(Get-ChildItem -LiteralPath $resolved -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '\.(yml|yaml)$' -and $_.Name -notmatch '^config\.(yml|yaml)$'
        } | Sort-Object Name)
    foreach ($file in $files) {
        $stem = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        $form = Read-GithubIssueFormFile -Path $file.FullName -Stem $stem -DisplayPath "$displayDir/$($file.Name)"
        foreach ($err in $form.Errors) { $errors.Add($err) }
        $forms.Add($form)
    }
    $byPrefix = @{}
    foreach ($form in $forms) {
        if ([string]::IsNullOrWhiteSpace($form.TitlePrefix)) { continue }
        $key = $form.TitlePrefix.ToLowerInvariant()
        if ($byPrefix.ContainsKey($key)) {
            $errors.Add("$($form.Stem): title prefix $($form.TitlePrefix) is also declared by '$($byPrefix[$key])'")
        }
        else { $byPrefix[$key] = $form.Stem }
    }
    return [pscustomobject]@{ Dir = $Dir; Exists = $true; Forms = @($forms.ToArray()); Errors = @($errors.ToArray()) }
}

function Get-GithubIssueFormByKey {
    # Resolves a form by its file stem ('task') or its title-prefix token
    # ('[Task]' or 'Task'), case-insensitive.
    param($Set, [string]$Key)
    if ($null -eq $Set -or [string]::IsNullOrWhiteSpace($Key)) { return $null }
    $needle = $Key.Trim().ToLowerInvariant()
    $token = $needle.Trim('[', ']', ' ')
    foreach ($form in @($Set.Forms)) {
        if ($form.Stem.ToLowerInvariant() -eq $needle) { return $form }
        if ($form.Stem.ToLowerInvariant() -eq $token) { return $form }
        if (-not [string]::IsNullOrWhiteSpace($form.TitlePrefix)) {
            if ($form.TitlePrefix.Trim('[', ']', ' ').ToLowerInvariant() -eq $token) { return $form }
            if ($form.TitlePrefix.ToLowerInvariant() -eq $needle) { return $form }
        }
    }
    return $null
}

function Get-GithubIssueFormForTitle {
    # The form whose TitlePrefix the draft title starts with, or $null when no
    # prefixed form matches (or no form declares a prefix - no constraint).
    param($Set, [string]$Title)
    if ($null -eq $Set) { return $null }
    $prefixed = @($Set.Forms | Where-Object { -not [string]::IsNullOrWhiteSpace($_.TitlePrefix) })
    if ($prefixed.Count -eq 0) { return $null }
    $text = if ($null -eq $Title) { '' } else { $Title.Trim() }
    foreach ($form in $prefixed) {
        if ($text.StartsWith($form.TitlePrefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $form }
    }
    return $null
}

function Get-GithubIssueFormHeadings {
    # Level-2 headings of a markdown body with their line positions, ignoring
    # fenced code blocks. Returns an array of @{ Label; StartLine; EndLine }.
    param([string]$Body)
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
    return @($headings.ToArray())
}

function Get-GithubIssueFormSectionLines {
    # Content lines under the `## <Label>` heading (case-insensitive), or $null
    # when the heading is absent.
    param([string]$Body, [string]$Label)
    $lines = @()
    if ($null -ne $Body) { $lines = $Body -split "`r?`n" }
    foreach ($heading in @(Get-GithubIssueFormHeadings -Body $Body)) {
        if ($heading.Label.Trim() -ine $Label.Trim()) { continue }
        if ($heading.EndLine -le ($heading.StartLine + 1)) { return @() }
        return @($lines[($heading.StartLine + 1)..($heading.EndLine - 1)])
    }
    return $null
}

function Get-GithubIssueFormMissingSections {
    # Required section labels the draft body does not carry as `## <label>`.
    param($Form, [string]$Body)
    $headings = @(Get-GithubIssueFormHeadings -Body $Body | ForEach-Object { $_.Label.Trim().ToLowerInvariant() })
    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($section in @($Form.RequiredSections)) {
        if ($headings -notcontains $section.Trim().ToLowerInvariant()) { $missing.Add($section) }
    }
    return @($missing.ToArray())
}

function Test-GithubIssueFormAcceptance {
    # Every acceptance-criteria heading present in the draft body must carry at
    # least one written checklist item ('- [ ] ...' with real content). Returns
    # the offending heading labels (empty when satisfied).
    param([string]$Body)
    $offending = [System.Collections.Generic.List[string]]::new()
    foreach ($heading in @(Get-GithubIssueFormHeadings -Body $Body)) {
        if ($heading.Label -notmatch $script:GithubIssueAcLabelPattern) { continue }
        $written = $false
        foreach ($line in @(Get-GithubIssueFormSectionLines -Body $Body -Label $heading.Label)) {
            $m = [regex]::Match($line, $script:GithubIssueChecklistItemPattern)
            if ($m.Success -and (Test-IssueFormChecklistText -Text $m.Groups[1].Value)) { $written = $true; break }
        }
        if (-not $written) { $offending.Add($heading.Label) }
    }
    return @($offending.ToArray())
}

function Get-GithubIssueFormViolations {
    # Composes the filing conformance violations for a draft issue against the
    # repo's GitHub Issue Forms: the title prefix, the required `## <label>`
    # sections (in form order) and the acceptance-criteria written-item rule.
    # -Body may be $null (section checks skipped). Returns @{ Form; Violations }.
    param($Set, [string]$Title, [string]$Body, [string]$Form = '')

    $violations = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Set -or @($Set.Forms).Count -eq 0) {
        return [pscustomobject]@{ Form = $null; Violations = @() }
    }
    $resolved = $null
    $draftTitle = if ($null -eq $Title) { '' } else { $Title.Trim() }

    if (-not [string]::IsNullOrWhiteSpace($Form)) {
        $resolved = Get-GithubIssueFormByKey -Set $Set -Key $Form
        if ($null -eq $resolved) {
            $stems = (@($Set.Forms) | ForEach-Object { $_.Stem }) -join ', '
            $violations.Add("unknown issue form '$Form' (forms: $stems)")
            return [pscustomobject]@{ Form = $null; Violations = @($violations.ToArray()) }
        }
        if (-not [string]::IsNullOrWhiteSpace($resolved.TitlePrefix) -and
            -not $draftTitle.StartsWith($resolved.TitlePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $violations.Add("title must start with the '$($resolved.TitlePrefix)' prefix of the '$($resolved.Stem)' issue form (got: '$draftTitle')")
        }
    }
    else {
        $prefixed = @($Set.Forms | Where-Object { -not [string]::IsNullOrWhiteSpace($_.TitlePrefix) })
        if ($prefixed.Count -gt 0) {
            $resolved = Get-GithubIssueFormForTitle -Set $Set -Title $draftTitle
            if ($null -eq $resolved) {
                $prefixes = (@($prefixed) | ForEach-Object { $_.TitlePrefix }) -join ', '
                $violations.Add("title must start with one of the GitHub Issue Form prefixes ($prefixes) (got: '$draftTitle')")
            }
        }
    }

    if ($null -ne $Body -and $null -ne $resolved) {
        foreach ($section in @(Get-GithubIssueFormMissingSections -Form $resolved -Body $Body)) {
            $violations.Add("missing required section '## $section' (issue form '$($resolved.Stem)')")
        }
        foreach ($heading in @(Test-GithubIssueFormAcceptance -Body $Body)) {
            $violations.Add("section '$heading' needs at least one written checklist item ('- [ ] ...') (issue form '$($resolved.Stem)')")
        }
    }
    return [pscustomobject]@{ Form = $resolved; Violations = @($violations.ToArray()) }
}
