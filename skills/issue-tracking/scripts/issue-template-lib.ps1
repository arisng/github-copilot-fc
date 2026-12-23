# Shared issue-template model for the issue-tracking skill.
# Format: references/issue-templates.md (GitHub-conventional markdown
# templates: YAML frontmatter + markdown body skeleton).
#
# Single source of truth for:
#   - the store frontmatter contract (core fields, link fields, enums);
#   - the template vocabulary and template self-validation;
#   - registry resolution (skill defaults + consumer overrides registered in
#     .issues/issue-tracker.json via issueTemplatesDir/issueTemplateOverrides);
#   - per-issue template conformance (fields + required body sections).
#
# Dot-sourced by issue-tree.ps1 (enforcement), issue-template.ps1 (CLI) and
# issue-tracker-init.ps1 (registration validation). Callers pass paths and
# display labels; this library never resolves locations on its own.

# --- Store contract (template-independent; the tree grammar depends on it) ---
# Statuses follow the shared issue contract (references/issue-field-contract.md):
# GitHub's native planning statuses are canonical, `blocked` is the one
# sanctioned local extension (GitHub realizes it as a `blocked` label), and the
# pre-3.0 values `open`/`dropped` stay accepted as legacy aliases (open -> todo,
# dropped -> not-planned) so an existing store keeps passing the gate.
$issueCanonicalStatus = @('draft', 'backlog', 'todo', 'in-progress', 'in-review', 'blocked', 'done', 'not-planned', 'duplicate')
$issueLegacyStatus = @('open', 'dropped')
$issueValidStatus = @($issueCanonicalStatus) + @($issueLegacyStatus)
# Live = not closed: every status that still owes acceptance criteria and counts
# as remaining work in the theme-completion rule. Settled = closed; only `done`
# completes work - not-planned/duplicate/dropped close it without completing,
# so they leave the completion denominator.
$issueLiveStatus = @('draft', 'backlog', 'todo', 'in-progress', 'in-review', 'blocked', 'open')
$issueSettledStatus = @('done', 'not-planned', 'duplicate', 'dropped')
$issueCompletedStatus = @('done')
$issueExcludedStatus = @('not-planned', 'duplicate', 'dropped')
$issueValidPriority = @('P0', 'P1', 'P2', 'P3')

# --- Taxonomy: `type` is classification, grouping is a LABEL ------------------
# `type` mirrors GitHub's native issue type (a single-select field that is NOT a
# label): one value per issue, drawn from an owner-scoped vocabulary. The skill
# ships GitHub's own defaults and lets a consumer repo replace them through the
# manifest key `issueTypes` (references/manifest-schema.md).
#
# A theme IS an issue (references/ADR-0001-a-theme-is-an-issue.md). Grouping is
# therefore carried by the `type` axis, and `theme` is a first-class type in
# every tracker this skill supports: GitHub's native issue type, or a local
# file's `type:`. The old label model (`theme`, `theme:<slug>`) is gone - it
# gave grouping no place for intent or discussion, and it let the same store
# describe two different trees depending on which script read it.
$issueDefaultTypes = @('task', 'bug', 'feature', 'theme')
$issueExtensionTypes = @('epic', 'chore')
$issueThemeType = 'theme'
# GitHub stores display names ("Theme"); every comparison is case-insensitive
# because a manifest may legitimately carry either spelling.
$issueTaxonomyMaxTypes = 25   # GitHub's per-owner issue-type ceiling
# Kept for callers that only need the defaults (issue-template.ps1 -List/Show).
$issueValidType = $issueDefaultTypes

# Core frontmatter fields every issue may carry (id/title/status/priority/type/
# created are required; labels/milestone/development/relationships are optional
# shared-contract fields - references/issue-field-contract.md). Link fields are
# the tree relations every issue may carry. `labels` mirrors GitHub's label set
# and carries no grouping meaning; `milestone` mirrors GitHub's milestone title;
# `development` lists linked pull requests; `relationships` carries typed links
# to other issues. Templates extend this per type via their
# requiredFields/optionalFields lists - never by replacing the core.
$issueCoreFields = @('id', 'title', 'status', 'priority', 'type', 'created', 'labels', 'milestone', 'development', 'relationships')
$issueLinkFields = @('theme', 'parent', 'order')
# Typed relations for the `relationships` field: <relation>:<NNNN> entries.
# GitHub realizes these as typed issue links (blocked-by/blocking, related,
# duplicate); a file store has no timeline, so the relation lives in frontmatter.
$issueRelationshipTypes = @('relates-to', 'blocked-by', 'duplicates')
# A child may not repeat its parent's type (references/issue-field-contract.md):
# type-agnostic, so it holds for every taxonomy type - a theme holds no theme,
# an epic no epic, a task no task. An untyped side (GitHub issues often carry no
# native type) is not a conflict.
$issueParentTypeError = "a child issue must not repeat its parent's type - a theme holds no theme, an epic no epic, a task no task (references/issue-field-contract.md)"

# --- Template frontmatter vocabulary (references/issue-templates.md) ---------
# GitHub-conventional metadata keys (name/about/title/labels/assignees),
# stamping keys written into new issues, and the field-extension lists.
$issueTemplateMetaKeys = @('name', 'about', 'description', 'title', 'labels', 'assignees')
$issueTemplateStampKeys = @('type', 'status', 'priority')
$issueTemplateFieldKeys = @('requiredFields', 'optionalFields')
$issueTemplateSectionKeys = @('checklistSections')
$issueTemplateKeys = @($issueTemplateMetaKeys) + @($issueTemplateStampKeys) + @($issueTemplateFieldKeys) + @($issueTemplateSectionKeys)

# A checklist item is a markdown task-list line with content: '- [ ] text' or
# '- [x] text'. An empty box is not a written criterion, so it does not count.
$issueChecklistItemPattern = '^\s*[-*+][ \t]+\[[ xX]\][ \t]+(.+)$'

# Acceptance criteria are owed by work that is still live: every non-closed
# status (draft, backlog, todo, in-progress, in-review, blocked - plus the
# legacy alias open) must carry a written criterion, while settled records
# (done, not-planned, duplicate, dropped) are exempt (their outcome is already
# settled, and inventing criteria after the fact produces fiction rather than
# evidence). A manifest may replace this set with `checklistStatuses`; any other
# status value, and a missing status, stays enforced (fail closed).
$issueChecklistStatuses = @($issueLiveStatus)

function Test-IssueChecklistText {
    # A copied template placeholder ('<observable outcome>', 'TBD', '...') is not
    # a written acceptance criterion: it names no outcome a reviewer could check.
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $rest = $Text
    $rest = $rest -replace '<[^>]*>', ' '
    $rest = $rest -replace '(?i)\b(TBD|TODO|FIXME)\b', ' '
    $rest = $rest -replace '\.\.\.|…', ' '
    $rest = $rest -replace '[^0-9A-Za-z\u00C0-\uFFFF]', ''
    return ($rest.Length -gt 0)
}

function Test-IssueRepoRelativePath {
    # Repo-relative only: no rooted paths, no '..' segments (same rule the
    # manifest writer enforces for issuesDir/archiveDir/treeFile).
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    if ([System.IO.Path]::IsPathRooted($Value)) { return $false }
    foreach ($seg in ($Value -split '[\\/]')) {
        if ($seg -eq '..') { return $false }
    }
    return $true
}

function Get-IssueTypeTaxonomy {
    # Resolves the effective `type` taxonomy: the skill defaults, replaced
    # wholesale by the manifest's `issueTypes` array when present. Returns
    # @{ Types = string[]; IsDefault = bool; Errors = string[] }.
    # Validation mirrors GitHub's real constraints (kebab-ish names, unique,
    # at most 25) so a manifest cannot declare a taxonomy GitHub would reject.
    param(
        $Overrides,
        [string]$Label = 'issueTypes'
    )
    $errors = @()
    if ($null -eq $Overrides) {
        return @{ Types = @($issueDefaultTypes); IsDefault = $true; Errors = @() }
    }
    $values = @()
    if ($Overrides -is [string]) {
        $values = @(ConvertTo-StringList -Value $Overrides)
    }
    else {
        foreach ($entry in @($Overrides)) {
            if ($null -eq $entry) { continue }
            # A shell may hand the whole list over as one comma-separated
            # string even for an array parameter (pwsh -File does).
            foreach ($part in (ConvertTo-StringList -Value ([string]$entry))) { $values += $part }
        }
    }
    if ($values.Count -eq 0) {
        $errors += "$Label must list at least one type (omit the key to keep the defaults: $($issueDefaultTypes -join ', '))"
        return @{ Types = @(); IsDefault = $false; Errors = $errors }
    }
    if ($values.Count -gt $issueTaxonomyMaxTypes) {
        $errors += "$Label lists $($values.Count) types - GitHub allows at most $issueTaxonomyMaxTypes per owner"
    }
    $seen = @{}
    $clean = @()
    foreach ($raw in $values) {
        $name = ([string]$raw).Trim().ToLowerInvariant()
        if ($name -eq '') {
            $errors += "$Label contains an empty type name"
            continue
        }
        if ($name -notmatch '^[a-z0-9][a-z0-9-]{0,31}$') {
            $errors += "$Label entry '$raw' is not a kebab-case type name (a-z, 0-9, '-', max 32 chars)"
            continue
        }
        if ($seen.ContainsKey($name)) {
            $errors += "$Label lists '$name' twice"
            continue
        }
        $seen[$name] = $true
        $clean += $name
    }
    # A theme is an issue (references/ADR-0001), so a taxonomy that omits the theme
    # type cannot express the model: every theme root would be unclassifiable.
    # Refused rather than injected - a manifest must state what the repo
    # actually configured, or it lies about the repo.
    if ($clean.Count -gt 0 -and $clean -notcontains $issueThemeType) {
        $errors += "$Label must include '$issueThemeType' - a theme is an issue (references/ADR-0001-a-theme-is-an-issue.md)"
    }
    return @{ Types = $clean; IsDefault = $false; Errors = $errors }
}

function Get-IssueChecklistStatuses {
    # Resolves the acceptance-criteria status scope: the skill default
    # (every live status - see $issueChecklistStatuses), replaced wholesale by
    # the manifest's `checklistStatuses` array when present. Returns
    # @{ Statuses = string[]; Errors = string[] }.
    # Every entry must be a known status: an unknown value would silently
    # narrow the gate (a typo would disable enforcement for the statuses the
    # author meant to require), so it fails closed here instead.
    param(
        $Overrides,
        [string]$Label = 'checklistStatuses'
    )
    $errors = @()
    if ($null -eq $Overrides) {
        return @{ Statuses = @($issueChecklistStatuses); Errors = @() }
    }
    $values = @()
    if ($Overrides -is [string]) {
        $values = @(ConvertTo-StringList -Value $Overrides)
    }
    else {
        foreach ($entry in @($Overrides)) {
            if ($null -eq $entry) { continue }
            foreach ($part in (ConvertTo-StringList -Value ([string]$entry))) { $values += $part }
        }
    }
    if ($values.Count -eq 0) {
        $errors += "$Label must list at least one status (omit the key for the default: $($issueChecklistStatuses -join ', '))"
        return @{ Statuses = @(); Errors = $errors }
    }
    $seen = @{}
    $clean = @()
    foreach ($raw in $values) {
        $name = ([string]$raw).Trim().ToLowerInvariant()
        if ($name -eq '') {
            $errors += "$Label contains an empty status"
            continue
        }
        if ($issueValidStatus -notcontains $name) {
            $errors += "$Label entry '$raw' is not a known status (one of: $($issueValidStatus -join ', '))"
            continue
        }
        if ($seen.ContainsKey($name)) {
            $errors += "$Label lists '$name' twice"
            continue
        }
        $seen[$name] = $true
        $clean += $name
    }
    return @{ Statuses = $clean; Errors = $errors }
}

function Test-IssueThemeType {
    # A record is a theme root when its type IS the theme type. Case-insensitive:
    # GitHub returns the display name ("Theme") while the manifest and local
    # frontmatter carry the kebab name ("theme"), and a comparison that missed
    # that silently never matched (the defect class this rule replaces).
    param([string]$Type)
    if ([string]::IsNullOrWhiteSpace($Type)) { return $false }
    return ($Type.Trim() -ieq $issueThemeType)
}

function Test-IssueChildParentTypeConflict {
    # Type-agnostic containment rule: a child may not repeat its parent's type.
    # Both sides must be typed - an untyped side ('' - the GitHub normal case for
    # an issue with no native type) is never a conflict. Case-insensitive after
    # trim, because GitHub returns display names ("Task") while the store carries
    # kebab names ("task").
    param([string]$ChildType, [string]$ParentType)
    if ([string]::IsNullOrWhiteSpace($ChildType) -or [string]::IsNullOrWhiteSpace($ParentType)) { return $false }
    return ($ChildType.Trim() -ieq $ParentType.Trim())
}

function Get-IssueTemplateDefaultPath {
    # Shipped template for a type: defaults at assets/issue-templates/<type>.md,
    # extension types one level down at assets/issue-templates/extensions/.
    # Returns $null for a type the skill ships no template for (the repo must
    # register an override).
    param(
        [string]$DefaultsDir,
        [string]$Type
    )
    if ($issueDefaultTypes -contains $Type) {
        return (Join-Path -Path $DefaultsDir -ChildPath "$Type.md")
    }
    if ($issueExtensionTypes -contains $Type) {
        return (Join-Path -Path $DefaultsDir -ChildPath "extensions/$Type.md")
    }
    return $null
}

function Read-IssueDocument {
    # Parses one markdown issue or template file: YAML-style frontmatter
    # (--- delimited, scalar 'key: value' lines) plus the body. Level-2 body
    # headings ('## Text') are the section names templates enforce; fenced
    # code blocks are skipped so an example heading never counts.
    # Returns @{ Frontmatter = hashtable or $null; Headings = string[]; Error = string or $null }.
    param([string]$Path)
    $result = [pscustomobject]@{
        Frontmatter = $null
        Headings    = @()
        Checklists  = @()
        Error       = $null
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        $result.Error = 'file not found'
        return $result
    }
    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    if ($lines.Count -lt 3 -or $lines[0].Trim() -ne '---') {
        $result.Error = 'missing or malformed YAML frontmatter'
        return $result
    }
    $fm = @{}
    $closed = $false
    $bodyStart = 0
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line.Trim() -eq '---') {
            $closed = $true
            $bodyStart = $i + 1
            break
        }
        if ($line -match '^([A-Za-z_][A-Za-z0-9_]*):[ \t]*(.*)$') {
            $key = $Matches[1]
            $value = $Matches[2].Trim()
            # Strip inline comments the way the README format example shows
            # them (never for title: - a title may legitimately contain ' #').
            if ($key -ne 'title' -and $value -match ' #') {
                $value = ($value -split ' #', 2)[0].Trim()
            }
            if ($value.Length -ge 2 -and
                ($value[0] -eq '"' -or $value[0] -eq "'") -and
                $value[$value.Length - 1] -eq $value[0]) {
                $value = $value.Substring(1, $value.Length - 2)
            }
            $fm[$key] = $value
        }
    }
    if (-not $closed) {
        $result.Error = 'missing or malformed YAML frontmatter'
        return $result
    }
    $result.Frontmatter = $fm
    $headings = New-Object System.Collections.Generic.List[string]
    # Section-level checklist detection: a template opts a section in by listing
    # it in `checklistSections`, and the gate then requires at least one written
    # task-list item under that heading in every issue filed from it.
    $checklists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $inFence = $false
    foreach ($line in ($lines | Select-Object -Skip $bodyStart)) {
        if ($line -match '^\s*```') {
            $inFence = -not $inFence
            continue
        }
        if ($inFence) { continue }
        if ($line -match '^##[ \t]+(.+?)[ \t]*$') {
            $headings.Add($Matches[1])
            $current = [pscustomobject]@{ Name = $Matches[1]; HasChecklist = $false }
            $checklists.Add($current)
            continue
        }
        if ($null -ne $current -and $line -match $issueChecklistItemPattern) {
            if (Test-IssueChecklistText -Text $Matches[1]) { $current.HasChecklist = $true }
        }
    }
    $result.Headings = $headings.ToArray()
    $result.Checklists = $checklists.ToArray()
    return $result
}

function ConvertTo-StringList {
    # 'a, b' or '[a, "b"]' or '' -> string[] (template list fields).
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
    $raw = $Value.Trim()
    if ($raw.StartsWith('[') -and $raw.EndsWith(']')) {
        $raw = $raw.Substring(1, $raw.Length - 2).Trim()
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($part in ($raw -split ',')) {
        $item = $part.Trim()
        if ($item.Length -ge 2 -and
            ($item[0] -eq '"' -or $item[0] -eq "'") -and
            $item[$item.Length - 1] -eq $item[0]) {
            $item = $item.Substring(1, $item.Length - 2)
        }
        if (-not [string]::IsNullOrWhiteSpace($item)) { $items.Add($item) }
    }
    return $items.ToArray()
}

function Test-IssueDevelopmentRef {
    # One `development` entry: a pull-request URL or an owner/repo#N ref (the
    # two shapes a GitHub development link and a cross-repo PR cite).
    param([string]$Ref)
    if ([string]::IsNullOrWhiteSpace($Ref)) { return $false }
    if ($Ref -match '^https?://\S+$') { return $true }
    if ($Ref -match '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+#\d+$') { return $true }
    return $false
}

function Get-IssueRelationshipPairs {
    # Parses the `relationships` value: a comma list of <relation>:<NNNN>
    # entries. Returns @{ Pairs = array of @{ Relation; Target }; Errors = [] }.
    # Malformed entries are reported, never dropped - a typed link the gate
    # cannot see is a link that silently rots.
    param([string]$Value)
    $pairs = @()
    $errors = @()
    foreach ($entry in @(ConvertTo-StringList -Value $Value)) {
        $parts = $entry -split ':', 2
        if ($parts.Count -ne 2) {
            $errors += "'$entry' must look like <relation>:<NNNN> (relations: $($issueRelationshipTypes -join ', '))"
            continue
        }
        $relation = $parts[0].Trim().ToLowerInvariant()
        $target = $parts[1].Trim()
        if ($issueRelationshipTypes -notcontains $relation) {
            $errors += "'$entry' names unknown relation '$($parts[0].Trim())' (relations: $($issueRelationshipTypes -join ', '))"
            continue
        }
        if ($target -notmatch '^\d{4}$') {
            $errors += "'$entry' target '$target' is not a 4-digit issue id"
            continue
        }
        $pairs += @{ Relation = $relation; Target = $target }
    }
    return @{ Pairs = $pairs; Errors = $errors }
}

function ConvertTo-IssueTemplate {
    # Parses and validates one template file. Returns
    # @{ Template = pscustomobject or $null; Errors = string[] } where every
    # error is '<Label>: <reason>' (Label is the caller's display path).
    param(
        [string]$Path,
        [string]$Label,
        [string[]]$ValidTypes
    )
    $errors = @()
    if ($null -eq $ValidTypes -or $ValidTypes.Count -eq 0) { $ValidTypes = @($issueDefaultTypes) }
    $doc = Read-IssueDocument -Path $Path
    if ($null -ne $doc.Error) {
        return @{ Template = $null; Errors = @("$Label`: $($doc.Error)") }
    }
    $fm = $doc.Frontmatter

    foreach ($key in $fm.Keys) {
        if ($issueTemplateKeys -notcontains $key) {
            $errors += "$Label`: unknown template frontmatter field '$key'"
        }
    }

    $get = {
        param($Name)
        if ($fm.ContainsKey($Name) -and -not [string]::IsNullOrWhiteSpace($fm[$Name])) {
            return $fm[$Name]
        }
        return $null
    }
    $name = & $get 'name'
    $about = & $get 'about'
    if ($null -eq $about) { $about = & $get 'description' }
    $type = & $get 'type'
    $status = & $get 'status'
    $priority = & $get 'priority'

    if ($null -eq $name) { $errors += "$Label`: template frontmatter field 'name' is required" }
    if ($null -eq $about) { $errors += "$Label`: template frontmatter field 'about' is required" }
    if ($null -eq $type) {
        $errors += "$Label`: template frontmatter field 'type' is required"
    }
    elseif ($ValidTypes -notcontains $type) {
        $errors += "$Label`: template type '$type' is not one of the configured types: $($ValidTypes -join ', ')"
    }
    if ($null -ne $status -and $issueValidStatus -notcontains $status) {
        $errors += "$Label`: template status default '$status' is not one of: $($issueValidStatus -join ', ')"
    }
    if ($null -ne $priority -and $issueValidPriority -notcontains $priority) {
        $errors += "$Label`: template priority default '$priority' is not one of: $($issueValidPriority -join ', ')"
    }

    $requiredFields = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('requiredFields')) { $fm['requiredFields'] } else { '' }))
    $optionalFields = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('optionalFields')) { $fm['optionalFields'] } else { '' }))
    $declared = @{}
    foreach ($field in ($requiredFields + $optionalFields)) {
        if ($field -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
            $errors += "$Label`: field declaration '$field' is not a frontmatter field name"
            continue
        }
        if ($declared.ContainsKey($field)) {
            $errors += "$Label`: field '$field' is declared twice"
            continue
        }
        if ($issueCoreFields -contains $field) {
            $errors += "$Label`: field '$field' is part of the core issue contract and cannot be redeclared"
            continue
        }
        if ($issueLinkFields -contains $field) {
            $errors += "$Label`: field '$field' is a reserved link field and cannot be redeclared"
            continue
        }
        $declared[$field] = $true
    }

    $sections = @($doc.Headings | Select-Object -Unique)
    if ($sections.Count -eq 0) {
        $errors += "$Label`: template body must declare at least one required section ('## ' heading)"
    }

    $checklistSections = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('checklistSections')) { $fm['checklistSections'] } else { '' }))
    $sectionNames = @{}
    foreach ($section in $sections) { $sectionNames[$section.Trim().ToLowerInvariant()] = $section }
    foreach ($entry in $checklistSections) {
        $key = $entry.Trim().ToLowerInvariant()
        if (-not $sectionNames.ContainsKey($key)) {
            $errors += "$Label`: checklistSections names '$entry' but the template body declares no such section (required sections: $($sections -join ', '))"
        }
    }

    if ($errors.Count -gt 0) {
        return @{ Template = $null; Errors = $errors }
    }
    $template = [pscustomobject]@{
        Path           = $Path
        Label          = $Label
        Type           = $type
        Name           = $name
        About          = $about
        Title          = $(if ($fm.ContainsKey('title')) { $fm['title'] } else { '' })
        Labels         = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('labels')) { $fm['labels'] } else { '' }))
        Assignees      = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('assignees')) { $fm['assignees'] } else { '' }))
        Status         = $status
        Priority       = $priority
        RequiredFields = $requiredFields
        OptionalFields = $optionalFields
        Sections       = $sections
        ChecklistSections = $checklistSections
    }
    return @{ Template = $template; Errors = @() }
}

function Get-IssueTemplateSet {
    # Resolves the effective template set: one template per configured issue
    # type, replaced per type by a consumer override registered in the manifest
    # (issueTemplatesDir + issueTemplateOverrides). Broken defaults and broken
    # registrations fail closed.
    # Returns @{ Templates = hashtable type->template; Errors = string[] }.
    param(
        [string]$DefaultsDir,
        [string]$TemplatesDir,
        [string]$TemplatesLabel,
        $Overrides,
        [string[]]$ValidTypes
    )
    $templates = @{}
    $errors = @()
    if ($null -eq $ValidTypes -or $ValidTypes.Count -eq 0) { $ValidTypes = @($issueDefaultTypes) }
    if ([string]::IsNullOrWhiteSpace($TemplatesLabel)) { $TemplatesLabel = $TemplatesDir }

    $overrideMap = @{}
    if ($null -ne $Overrides) {
        if ($Overrides -is [System.Collections.IDictionary]) {
            foreach ($key in $Overrides.Keys) {
                $overrideMap[[string]$key] = [string]$Overrides[$key]
            }
        }
        else {
            foreach ($prop in $Overrides.PSObject.Properties) {
                $overrideMap[$prop.Name] = [string]$prop.Value
            }
        }
    }
    foreach ($typeName in $overrideMap.Keys) {
        if ($ValidTypes -notcontains $typeName) {
            $errors += "${TemplatesLabel}: issueTemplateOverrides registers unknown type '$typeName' (configured types: $($ValidTypes -join ', '))"
        }
    }

    foreach ($typeName in $ValidTypes) {
        $path = $null
        $label = $null
        if ($overrideMap.ContainsKey($typeName)) {
            $fileName = $overrideMap[$typeName]
            if ($fileName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.md$') {
                $errors += "${TemplatesLabel}: issueTemplateOverrides entry for '$typeName' is not a plain .md filename: '$fileName'"
                continue
            }
            if ([string]::IsNullOrWhiteSpace($TemplatesDir)) {
                $errors += "issueTemplateOverrides registers '$typeName' but issueTemplatesDir is empty"
                continue
            }
            $path = Join-Path -Path $TemplatesDir -ChildPath $fileName
            $label = "$TemplatesLabel/$fileName"
        }
        else {
            $path = Get-IssueTemplateDefaultPath -DefaultsDir $DefaultsDir -Type $typeName
            if ($null -eq $path) {
                $errors += "type '$typeName' ships no skill default template - register one in issueTemplateOverrides"
                continue
            }
            $isExtension = $issueExtensionTypes -contains $typeName
            $label = "skill assets/issue-templates/$(if ($isExtension) { 'extensions/' })$typeName.md"
        }
        if (-not (Test-Path -LiteralPath $path)) {
            if ($overrideMap.ContainsKey($typeName)) {
                $errors += "${label}: registered template not found (issueTemplateOverrides points at it)"
            }
            else {
                $errors += "${label}: skill default template not found (skill assets must ship with the scripts)"
            }
            continue
        }
        $parsed = ConvertTo-IssueTemplate -Path $path -Label $label -ValidTypes $ValidTypes
        foreach ($err in $parsed.Errors) { $errors += $err }
        if ($null -eq $parsed.Template) { continue }
        if ($parsed.Template.Type -ne $typeName) {
            $errors += "${label}: template declares type '$($parsed.Template.Type)' but is registered for '$typeName'"
            continue
        }
        $templates[$typeName] = $parsed.Template
    }
    return @{ Templates = $templates; Errors = $errors }
}

function Test-IssueTemplateConformance {
    # Validates one issue's parsed frontmatter and body headings against its
    # template. Returns bare reasons; the caller prints them with the file
    # name and template identity.
    #
    # -Status / -ChecklistStatuses scope the acceptance-criteria rules: a record
    # whose status is not in the enforced set may omit the checklist sections
    # and their items, while every other rule (unknown fields, template fields,
    # plain required sections) still applies. A missing status is enforced.
    param(
        $Frontmatter,
        [string[]]$Headings,
        $Template,
        $Checklists = $null,
        [string]$Status = '',
        [string[]]$ChecklistStatuses = $null
    )
    $errors = @()
    $allowed = @{}
    foreach ($field in ($issueCoreFields + $issueLinkFields + $Template.RequiredFields + $Template.OptionalFields)) {
        $allowed[$field] = $true
    }
    foreach ($key in $Frontmatter.Keys) {
        if (-not $allowed.ContainsKey($key)) {
            $errors += "unknown frontmatter field '$key' (template '$($Template.Type)' does not declare it)"
        }
    }
    foreach ($field in $Template.RequiredFields) {
        if (-not $Frontmatter.ContainsKey($field) -or [string]::IsNullOrWhiteSpace($Frontmatter[$field])) {
            $errors += "missing required frontmatter field '$field' (template '$($Template.Type)')"
        }
    }
    $headingSet = @{}
    foreach ($heading in $Headings) {
        $headingSet[$heading.Trim().ToLowerInvariant()] = $true
    }
    # Status scope: which statuses owe acceptance criteria. An empty set means
    # "enforce everywhere", so a caller that omits the argument keeps the
    # strict behaviour instead of silently disabling the rule.
    $enforcedStatuses = @($issueChecklistStatuses)
    if ($null -ne $ChecklistStatuses -and @($ChecklistStatuses).Count -gt 0) {
        $enforcedStatuses = @($ChecklistStatuses)
    }
    $statusKey = $Status.Trim().ToLowerInvariant()
    $checklistEnforced = ($statusKey -eq '') -or ($enforcedStatuses -contains $statusKey)
    $checklistKeys = @{}
    if ($null -ne $Template.ChecklistSections) {
        foreach ($entry in @($Template.ChecklistSections)) {
            if ($null -eq $entry) { continue }
            $checklistKeys[$entry.Trim().ToLowerInvariant()] = $true
        }
    }
    foreach ($section in $Template.Sections) {
        $sectionKey = $section.Trim().ToLowerInvariant()
        if (-not $headingSet.ContainsKey($sectionKey)) {
            # An exempt status is not held to a checklist section at all: the
            # absence is the intended shape, not a missing required section.
            if (-not $checklistEnforced -and $checklistKeys.ContainsKey($sectionKey)) { continue }
            $errors += "missing required section '$section' (template '$($Template.Type)') - template file: $($Template.Label)"
        }
    }
    # Checklist sections: a heading that exists but carries no written task-list
    # item is an unstated criterion, not an accepted one. Only checked when the
    # caller supplied the parsed section contents.
    if ($checklistEnforced -and $null -ne $Checklists -and $null -ne $Template.ChecklistSections) {
        $withItems = @{}
        foreach ($entry in @($Checklists)) {
            if ($null -eq $entry) { continue }
            if ($entry.HasChecklist) { $withItems[$entry.Name.Trim().ToLowerInvariant()] = $true }
        }
        foreach ($section in @($Template.ChecklistSections)) {
            $key = $section.Trim().ToLowerInvariant()
            if (-not $headingSet.ContainsKey($key)) { continue }  # already reported above
            if (-not $withItems.ContainsKey($key)) {
                $errors += "section '$section' needs at least one written checklist item ('- [ ] ...') (template '$($Template.Type)')"
            }
        }
    }
    return $errors
}
