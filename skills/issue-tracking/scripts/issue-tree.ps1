<#
.SYNOPSIS
    Validates issue-to-theme relations, (re)generates the tree file, or dumps the
    store as machine rows (-Inventory).

.DESCRIPTION
    A theme is a prioritized workstream - the root grouping and the superset of
    the tree. A record is a theme ROOT when its `type` IS the theme type
    (`type: theme`, references/ADR-0001); labels carry no grouping meaning, so
    a `theme` or `theme:<slug>` label never makes a root - it is the retired
    model. `type` stays GitHub's native issue-type field: classification by
    default, and the grouping marker when it is `theme`.
    Every active non-root issue must relate to exactly one theme - directly via
    `theme: NNNN`, or indirectly via a `parent:` chain that ends at a theme (or
    at an issue carrying a theme). An epic is an intermediate grouping INSIDE a
    theme, so it must resolve like any other non-theme issue; only a theme root
    may be the target of `theme:`.

    Checks:
      1. Frontmatter: required fields, id matches filename, status/priority/type
         enums, numeric order, created as a YYYY-MM-DD date. The `type` enum is
         the configured taxonomy (skill defaults task|bug|feature, replaced
         wholesale by the manifest's issueTypes array). Template conformance
         (scripts/issue-template-lib.ps1): the resolved template (skill defaults
         in assets/issue-templates, replaced per type by manifest-registered
         overrides) must accept every frontmatter field, get its required
         fields, and see its required body sections - errors print as TEMPLATE
         lines (references/issue-templates.md).
      2. Theme relations: resolvable, no cycles, theme refs point at a theme
         root, every theme has at least one active child, and a theme's status
         agrees with its completion (100% must be a settled status - done,
         not-planned, duplicate or dropped; 'done' must be 100%). Completion is
         the view's formula: done / (children - closed without completing).
         Parent chains are also checked for a child that repeats its parent's
         type (a theme under a theme, an epic under an epic, a task under a
         task - any taxonomy type; an untyped side is not a conflict).
         LOCAL-MARKDOWN ONLY: in github mode the sync derives each theme
         header's status from its members, so there is no authored value to
         contradict and -Check stays a structural check by design.
      3. -Check also fails when the tree file is missing or stale.

    Store resolution (repo-agnostic): .issues/issue-tracker.json, read relative to
    the current directory, supplies tracker / treeSource / issuesDir / treeFile /
    archiveDir; falls back to .issues, .issues/tree.md and .issues/archived when
    the manifest is absent (a legacy .github/issue-tracker.json is refused with
    migration instructions - references/migration.md). The compound guard runs only for
    (tracker == 'local-markdown') OR (tracker == 'github' AND treeSource == 'github');
    azure-devops and every other tracker stay refused, and a missing treeSource
    behaves as local-markdown so old github manifests fail closed
    (issue-tracking skill, step 0).

    Github tree source (tracker: github + treeSource: github) - the committed
    treeFile is the source of truth; this script never regenerates it:
      default     no-op: prints "github tree source: run sync-github-tree.ps1
                  to regenerate" (exit 0, never writes)
      -Check      structural self-consistency of treeFile only (parser +
                  count cross-checks; no store dir, no byte-compare)
      -Inventory  parse treeFile and print its data rows (no NEXT_ID - GitHub
                  assigns issue numbers); with -Brief, SUMMARY only

    Modes (local-markdown: all validate first; errors print as THEME lines and
    exit 1):
      default     regenerate the tree file (exits before writing when invalid)
      -Check      validate only + tree freshness (repo issue lint, pre-commit gate)
      -Inventory  print one pipe row per issue, then the next free id:
                    id|type|status|priority|theme|parent|order|file|labels|title
                    NEXT_ID|NNNN   (max id across active + archived *and every
                    worktree checkout of this clone*, plus one, skipping ids
                    reserved by issue-new-id leases)
      -Inventory -Brief  summary + next id only, no rows:
                    SUMMARY|themes=N|issues=N
                    NEXT_ID|NNNN
                  tree grammar (blank and comment lines are not data; title is always the
    last field and may contain '|'):
                  SUMMARY|themes=N|issues=N|P0=N|P1=N|P2=N|P3=N|blocked=N
                  NEXT|id|theme|priority|status|title   (absent when nothing actionable)
                  ## THEME|id|priority|status|title
                  - id|theme|parent|priority|status|title  (indent = nesting, 3 spaces
                    per level; parent "-" = theme root)

    Run from the repo root. The script ships inside the issue-tracking skill folder
    (next to its SKILL.md), so invoke it by its own path - installed at:
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 - the issue store is
    resolved relative to the current directory, never relative to this file.

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Check
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Inventory
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tree.ps1 -Inventory -Brief
#>
param(
    [switch]$Check,
    [switch]$Inventory,
    [switch]$Brief,
    [switch]$Fix,
    [switch]$Changed
)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-id-lib.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-template-lib.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'git-index-lib.ps1')

if ($Brief -and -not $Inventory) {
    "issue-tree: -Brief applies to -Inventory only (run -Inventory -Brief)"
    exit 1
}
if ($Changed -and -not $Inventory) {
    "issue-tree: -Changed applies to -Inventory only (run -Inventory -Changed)"
    exit 1
}
if ($Brief -and $Changed) {
    "issue-tree: pass either -Brief or -Changed with -Inventory, not both"
    exit 1
}
if ($Fix -and ($Check -or $Inventory)) {
    "issue-tree: -Fix regenerates and stages; pass it alone (not with -Check or -Inventory)"
    exit 1
}

# --- Store resolution: manifest first, .issues fallback (repo-agnostic) ------
$issuesDir = '.issues'
$treePath = Join-Path -Path $issuesDir -ChildPath 'tree.md'
$archiveDir = Join-Path -Path $issuesDir -ChildPath 'archived'
$issueTemplatesDir = '.github/ISSUE_TEMPLATE'
$issueTemplateOverrides = $null
$issueTypesOverride = $null
$checklistStatusesOverride = $null
$manifestPath = Join-Path -Path '.issues' -ChildPath 'issue-tracker.json'
$legacyManifestPath = Join-Path -Path '.github' -ChildPath 'issue-tracker.json'
if (-not (Test-Path -LiteralPath $manifestPath) -and (Test-Path -LiteralPath $legacyManifestPath)) {
    "issue-tree: legacy manifest at .github/issue-tracker.json - migrate it first: New-Item -ItemType Directory -Force .issues; git mv .github/issue-tracker.json .issues/issue-tracker.json (issue-tracking skill, references/migration.md)"
    exit 1
}
$tracker = 'local-markdown'
$treeSource = 'local-markdown'
$githubMode = $false
$hasTrackerManifest = $false
if (Test-Path -LiteralPath $manifestPath) {
    $hasTrackerManifest = $true
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $names = @($manifest.PSObject.Properties.Name)
    if ($names -contains 'tracker' -and
        -not [string]::IsNullOrWhiteSpace([string]$manifest.tracker)) {
        $tracker = [string]$manifest.tracker
    }
    if ($names -contains 'treeSource' -and
        -not [string]::IsNullOrWhiteSpace([string]$manifest.treeSource)) {
        $treeSource = [string]$manifest.treeSource
    }
    # Compound guard (sketch v6 section 1.2): run for the local store or for a
    # github tree source only. azure-devops (and any other tracker) stays
    # refused by the explicit tracker clause; a missing treeSource behaves as
    # local-markdown, so old github manifests fail closed until the manifest
    # declares treeSource: github.
    if ($tracker -ne 'local-markdown' -and
        -not ($tracker -eq 'github' -and $treeSource -eq 'github')) {
        "issue-tree: tracker '$tracker' is not supported by this script - it handles local-markdown, or github with treeSource: github (issue-tracking skill, step 0)"
        if ($tracker -eq 'github') {
            "issue-tree: treeSource is '$treeSource' - set treeSource: 'github' in .issues/issue-tracker.json to use the synced github tree"
        }
        exit 1
    }
    $githubMode = ($tracker -eq 'github' -and $treeSource -eq 'github')
    if ($names -contains 'issuesDir' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.issuesDir)) {
        $issuesDir = [string]$manifest.issuesDir
    }
    if ($names -contains 'treeFile' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.treeFile)) {
        $treePath = [string]$manifest.treeFile
    }
    else {
        $treePath = Join-Path -Path $issuesDir -ChildPath 'tree.md'
    }
    if ($names -contains 'archiveDir' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.archiveDir)) {
        $archiveDir = [string]$manifest.archiveDir
    }
    else {
        $archiveDir = Join-Path -Path $issuesDir -ChildPath 'archived'
    }
    # Template registry (references/issue-templates.md): consumer overrides of
    # the skill-default issue templates, resolved per issue type.
    if ($names -contains 'issueTemplatesDir' -and
        -not [string]::IsNullOrWhiteSpace([string]$manifest.issueTemplatesDir)) {
        $issueTemplatesDir = [string]$manifest.issueTemplatesDir
    }
    if ($names -contains 'issueTemplateOverrides') {
        $issueTemplateOverrides = $manifest.issueTemplateOverrides
    }
    # Taxonomy (references/manifest-schema.md): `issueTypes` replaces the shipped
    # default type vocabulary wholesale. Absent = the defaults (task/bug/feature).
    if ($names -contains 'issueTypes') {
        $issueTypesOverride = $manifest.issueTypes
    }
    # Acceptance-criteria scope (references/issue-templates.md): which statuses
    # owe a written criterion. Absent = every live status (see
    # $issueChecklistStatuses in issue-template-lib.ps1).
    if ($names -contains 'checklistStatuses') {
        $checklistStatusesOverride = $manifest.checklistStatuses
    }
}
$issuesLabel = $issuesDir -replace '\\', '/'
$treeLabel = $treePath -replace '\\', '/'

# --- Github tree source: parse-only semantics (sketch v6 section 1.3) --------
# treeSource: github means the committed treeFile is the source of truth.
# Never regenerate it here, never require the local store: -Inventory echoes
# the parsed data rows, -Check is structural self-consistency (parser +
# count cross-checks, no byte-compare against a regeneration), and a plain
# run is a no-op pointer to the sync script.
function Read-GithubTreeFile {
    param([string]$Path)
    $state = [pscustomobject]@{
        Fail       = $null
        DataLines  = New-Object System.Collections.Generic.List[string]
        Summary    = @{}
        RowIds     = @{}
        ThemeTotal = 0
        RowTotal   = 0
    }
    $summarySeen = $false
    $nextId = $null
    $currentThemeId = $null
    $sectionIds = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($state.Fail) { break }
        if ($line -match '^SUMMARY\|') {
            $summarySeen = $true
            $state.DataLines.Add($line)
            foreach ($seg in (($line -split '\|') | Select-Object -Skip 1)) {
                if ($seg -match '^([^=]+)=(\d+)$') {
                    $key = $Matches[1]
                    $rawValue = $Matches[2]
                    if ($key -notmatch '^[A-Za-z0-9_]+$') {
                        $state.Fail = "SUMMARY key '$key' is invalid (allowed: A-Z a-z 0-9 _)"
                        break
                    }
                    $value = 0L
                    if (-not [long]::TryParse($rawValue, [ref]$value)) {
                        $state.Fail = "SUMMARY segment '$seg' value is out of range"
                        break
                    }
                    $state.Summary[$key] = $value
                }
                else {
                    $state.Fail = "malformed SUMMARY segment '$seg'"
                    break
                }
            }
            continue
        }
        if ($line -match '^NEXT\|') {
            $f = $line -split '\|', 6
            if ($f.Count -lt 6) { $state.Fail = 'malformed NEXT line'; continue }
            $nextId = $f[1]
            $state.DataLines.Add($line)
            continue
        }
        if ($line -match '^## THEME\|') {
            $f = $line -split '\|', 5
            if ($f.Count -lt 5) { $state.Fail = 'malformed THEME line'; continue }
            $currentThemeId = $f[1]
            $sectionIds = @{}
            $state.ThemeTotal++
            $state.DataLines.Add($line)
            continue
        }
        if ($line -match '^( *)- \|') { $state.Fail = 'malformed row line'; continue }
        if ($line -match '^( *)- ') {
            $indent = $Matches[1].Length
            if ($indent % 3 -ne 0) { $state.Fail = "row indent $indent is not a multiple of 3"; continue }
            $f = ($line -replace '^( *)- ', '') -split '\|', 6
            if ($f.Count -lt 6) { $state.Fail = "malformed row '$line'"; continue }
            if ($null -eq $currentThemeId) { $state.Fail = "row '$($f[0])' appears before any THEME section"; continue }
            if ($f[1] -ne $currentThemeId) { $state.Fail = "row '$($f[0])' theme '$($f[1])' != section '$currentThemeId'"; continue }
            if ($state.RowIds.ContainsKey($f[0])) { $state.Fail = "duplicate row id '$($f[0])'"; continue }
            # Non-root = nested row that names a parent: it must resolve to an
            # earlier row of this section (dead "no visible parent" branch,
            # audit F.3). Root rows (depth 0, or parent "-" / empty) keep a
            # foreign parent as a retained hint - promotion severing is legal.
            $depth = [int]($indent / 3)
            $parentId = $f[2]
            if ($depth -gt 0 -and -not [string]::IsNullOrWhiteSpace($parentId) -and
                $parentId -ne '-' -and -not $sectionIds.ContainsKey($parentId)) {
                $state.Fail = "row '$($f[0])' parent '$parentId' does not exist earlier in section '$currentThemeId'"
                continue
            }
            $state.RowIds[$f[0]] = $true
            $sectionIds[$f[0]] = $true
            $state.RowTotal++
            $state.DataLines.Add($line)
            continue
        }
        # blank, comment and heading lines are not data
    }
    if ($state.Fail) { return $state }
    if (-not $summarySeen) { $state.Fail = 'no SUMMARY line'; return $state }
    if ($state.ThemeTotal -eq 0) { $state.Fail = 'no THEME sections'; return $state }
    if ($state.Summary.ContainsKey('themes') -and $state.Summary['themes'] -ne $state.ThemeTotal) {
        $state.Fail = "SUMMARY themes=$($state.Summary['themes']) but parsed $($state.ThemeTotal) sections"
        return $state
    }
    if ($state.Summary.ContainsKey('issues') -and $state.Summary['issues'] -ne $state.RowTotal) {
        $state.Fail = "SUMMARY issues=$($state.Summary['issues']) but parsed $($state.RowTotal) rows"
        return $state
    }
    if ($state.Summary.ContainsKey('total') -and $state.Summary['total'] -lt $state.RowTotal) {
        $state.Fail = "SUMMARY total=$($state.Summary['total']) is below issues=$($state.RowTotal)"
        return $state
    }
    if ($null -ne $nextId -and -not $state.RowIds.ContainsKey($nextId)) {
        $state.Fail = "NEXT id '$nextId' does not exist in the tree"
        return $state
    }
    return $state
}

if ($githubMode) {
    if ($Check -and $Inventory) {
        "issue-tree: pass either -Check or -Inventory, not both"
        exit 1
    }
    if (-not $Check -and -not $Inventory) {
        "github tree source: run sync-github-tree.ps1 to regenerate"
        exit 0
    }
    # One snapshot per preset when the manifest registers several: treeFile is
    # the base, each preset syncs to tree.<name>.md (references/manifest-schema.md).
    $githubTreePaths = @($treePath)
    $presetNames = @()
    if ($names -contains 'githubQueryPresets') {
        foreach ($rawPreset in @($manifest.githubQueryPresets)) {
            if ($null -eq $rawPreset -or [string]::IsNullOrWhiteSpace([string]$rawPreset.name)) { continue }
            $presetNames += ([string]$rawPreset.name).Trim()
        }
    }
    if ($presetNames.Count -gt 1) {
        $githubTreePaths = @()
        foreach ($presetName in $presetNames) { $githubTreePaths += (($treePath -replace '\.md$', '') + '.' + $presetName + '.md') }
    }
    foreach ($githubTreeCandidate in $githubTreePaths) {
        $githubTreePath = [string]$githubTreeCandidate
        $absGithubTree = Join-Path -Path (Get-Location).Path -ChildPath $githubTreePath
        if (-not (Test-Path -LiteralPath $absGithubTree)) {
        $githubTreeLabel = $githubTreePath -replace '\\', '/'
            "TREE    $githubTreeLabel is missing - run: pwsh <skill-folder>/scripts/sync-github-tree.ps1"
            exit 1
        }
        $parsed = Read-GithubTreeFile -Path $absGithubTree
        if ($parsed.Fail) {
            "TREE    ${githubTreeLabel}: $($parsed.Fail)"
            "issue-tree: FAILED - fix the TREE errors above, then re-run"
            exit 1
        }
        if ($Inventory) {
            if ($Brief) {
                "SUMMARY|themes=$($parsed.ThemeTotal)|issues=$($parsed.RowTotal)"
            }
            else {
                foreach ($dataLine in $parsed.DataLines) { $dataLine }
            }
            continue
        }
        "issue-tree: OK ($($parsed.ThemeTotal) themes, $($parsed.RowTotal) issues, $githubTreeLabel structurally consistent)"
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $issuesDir)) {
    "issue-tree: issue store '$issuesLabel' not found - create it, or point .issues/issue-tracker.json issuesDir at it"
    exit 1
}
# Enums and the frontmatter contract live in issue-template-lib.ps1 (single
# source shared with the template CLI and the manifest writer).
$validStatus = $issueValidStatus
$validPriority = $issueValidPriority
$taxonomy = Get-IssueTypeTaxonomy -Overrides $issueTypesOverride
# Templates resolve against the taxonomy: a theme is an issue, so `theme` is a
# normal type with a shipped template, not a legacy alias needing a bypass.
$validType = @($taxonomy.Types)
$templateTypes = @($taxonomy.Types)

# Acceptance-criteria scope (references/issue-templates.md): a broken manifest
# entry fails the gate rather than silently narrowing the rule.
$checklistScope = Get-IssueChecklistStatuses -Overrides $checklistStatusesOverride
$checklistStatuses = @($checklistScope.Statuses)

$fail = $false
foreach ($taxonomyError in $taxonomy.Errors) {
    $fail = $true
    "TEMPLATE   $taxonomyError"
}
foreach ($scopeError in $checklistScope.Errors) {
    $fail = $true
    "TEMPLATE   $scopeError"
}

$fail = $false

# --- Template set: skill defaults + manifest-registered overrides -----------
# references/issue-templates.md. A broken default or a broken registration
# fails the gate here, before any store file is looked at.
$templatesLabel = $issueTemplatesDir -replace '\\', '/'
$templateSet = @{ Templates = @{}; Errors = @() }
if (-not (Test-IssueRepoRelativePath -Value $issueTemplatesDir)) {
    $fail = $true
    "TEMPLATE   ${templatesLabel}: issueTemplatesDir must be repo-relative (no root, no ..)"
}
elseif ($templateTypes.Count -gt 0) {
    $templateSet = Get-IssueTemplateSet `
        -DefaultsDir (Join-Path -Path $PSScriptRoot -ChildPath '..\assets\issue-templates') `
        -TemplatesDir $issueTemplatesDir `
        -TemplatesLabel $templatesLabel `
        -Overrides $issueTemplateOverrides `
        -ValidTypes $templateTypes
    foreach ($templateError in $templateSet.Errors) {
        $fail = $true
        "TEMPLATE   $templateError"
    }
}

function Get-PriorityRank {
    param([string]$Priority)
    switch ($Priority) {
        'P0' { return 0 }
        'P1' { return 1 }
        'P2' { return 2 }
        'P3' { return 3 }
        default { return 9 }
    }
}

function Get-ChildLines {
    # Nested sub-issues of one parent inside a theme, depth-first, sorted input.
    param(
        [string]$ParentId,
        $ThemeChildren,
        [int]$Depth,
        $Seen
    )
    $result = @()
    foreach ($child in $ThemeChildren) {
        if ($child.Parent -ne $ParentId) { continue }
        if ($Seen.ContainsKey($child.Id)) { continue }
        $Seen[$child.Id] = $true
        $indent = '   ' * $Depth
        $result += "$indent- $($child.Id)|$($child.ResolvedTheme)|$($child.Parent)|$($child.Priority)|$($child.Status)|$($child.Title)"
        $result += Get-ChildLines -ParentId $child.Id -ThemeChildren $ThemeChildren -Depth ($Depth + 1) -Seen $Seen
    }
    return $result
}

# Frontmatter parsing lives in issue-template-lib.ps1 (Read-IssueDocument) -
# one parser for store files and templates, so comment/quote semantics cannot
# drift between the validator and the template gate.

# --- 1. Load and validate frontmatter ---------------------------------------
$records = @()
$byId = @{}

# Store shape: the enumeration below only sees NNNN-slug.md, so any other file
# at the store root is silently invisible to the tree, the HTML view and every
# rule that reads a record. ADR-0003's principle ("refuse rather than emit a
# plausible-looking tree") applies to a file the tree cannot see at all: name it
# here instead of skipping it. README.md and the generated tree file are the
# allowed root files; archived/ accepts any shape by design.
#
# Scoped to a manifest-declared store: without .issues/issue-tracker.json there
# is no tracker to be inconsistent with, so the shape rule would break a
# consumer it is meant to help.
$storeRoot = @(Get-ChildItem -LiteralPath $issuesDir -File -Filter '*.md')
$storeAllowed = @('README.md', (Split-Path -Leaf $treePath))
foreach ($stray in $(if ($hasTrackerManifest) { $storeRoot } else { @() })) {
    if ($storeAllowed -contains $stray.Name) { continue }
    if ($stray.Name -match '^\d{4}-.+\.md$') { continue }
    $fail = $true
    "THEME   $issuesLabel/$($stray.Name): not NNNN-slug.md - the tree cannot see this file (rename it with an id from issue-new-id.ps1, or move it to $archiveDir/)"
}

$files = $storeRoot |
    Where-Object { $_.Name -match '^\d{4}-' } |
    Sort-Object Name

foreach ($file in $files) {
    $fileId = $file.Name.Substring(0, 4)
    $doc = Read-IssueDocument -Path $file.FullName
    $fm = $doc.Frontmatter
    if ($null -eq $fm) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): missing or malformed YAML frontmatter"
        continue
    }
    foreach ($required in @('id', 'title', 'status', 'priority', 'type', 'created')) {
        if (-not $fm.ContainsKey($required) -or [string]::IsNullOrWhiteSpace($fm[$required])) {
            $fail = $true
            "THEME   $issuesLabel/$($file.Name): missing required frontmatter field '$required'"
        }
    }
    if ($fm.ContainsKey('id') -and $fm['id'] -ne $fileId) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): id '$($fm['id'])' does not match the filename"
    }
    if ($fm.ContainsKey('status') -and $validStatus -notcontains $fm['status']) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): invalid status '$($fm['status'])'"
    }
    if ($fm.ContainsKey('priority') -and $validPriority -notcontains $fm['priority']) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): invalid priority '$($fm['priority'])'"
    }
    if ($fm.ContainsKey('type') -and $validType -notcontains $fm['type']) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): invalid type '$($fm['type'])' (configured types: $($templateTypes -join ', '))"
    }
    if ($fm.ContainsKey('created') -and -not [string]::IsNullOrWhiteSpace($fm['created'])) {
        $createdDate = [datetime]::MinValue
        if ($fm['created'] -notmatch '^\d{4}-\d{2}-\d{2}$' -or
            -not [datetime]::TryParseExact($fm['created'], 'yyyy-MM-dd',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None,
                [ref]$createdDate)) {
            $fail = $true
            "THEME   $issuesLabel/$($file.Name): created '$($fm['created'])' is not a YYYY-MM-DD date"
        }
    }
    $order = 999
    if ($fm.ContainsKey('order') -and -not [string]::IsNullOrWhiteSpace($fm['order'])) {
        $parsedOrder = 0
        if ([int]::TryParse($fm['order'], [ref]$parsedOrder)) {
            $order = $parsedOrder
        }
        else {
            $fail = $true
            "THEME   $issuesLabel/$($file.Name): order '$($fm['order'])' is not an integer"
        }
    }
    # Shared-contract fields (references/issue-field-contract.md): shapes are
    # validated here; `relationships` targets are resolved once every record is
    # loaded (a target may be filed after its referrer).
    $recordRelationships = @()
    if ($fm.ContainsKey('development') -and -not [string]::IsNullOrWhiteSpace($fm['development'])) {
        foreach ($devRef in @(ConvertTo-StringList -Value $fm['development'])) {
            if (-not (Test-IssueDevelopmentRef -Ref $devRef)) {
                $fail = $true
                "THEME   $issuesLabel/$($file.Name): development '$devRef' is not a URL or an owner/repo#N pull-request ref"
            }
        }
    }
    if ($fm.ContainsKey('relationships') -and -not [string]::IsNullOrWhiteSpace($fm['relationships'])) {
        $relationshipParse = Get-IssueRelationshipPairs -Value $fm['relationships']
        foreach ($relationshipError in $relationshipParse.Errors) {
            $fail = $true
            "THEME   $issuesLabel/$($file.Name): relationships $relationshipError"
        }
        $recordRelationships = @($relationshipParse.Pairs)
    }
    # Template conformance (references/issue-templates.md): field policy and
    # required body sections come from the resolved template. A file whose
    # type has no usable template is already failed by the template set above.
    if ($fm.ContainsKey('type') -and
        $templateSet.Templates.ContainsKey([string]$fm['type'])) {
        $fileTemplate = $templateSet.Templates[[string]$fm['type']]
        $conformanceErrors = Test-IssueTemplateConformance -Frontmatter $fm `
            -Headings $doc.Headings -Template $fileTemplate -Checklists $doc.Checklists `
            -Status $(if ($fm.ContainsKey('status')) { [string]$fm['status'] } else { '' }) `
            -ChecklistStatuses $checklistStatuses
        foreach ($templateError in $conformanceErrors) {
            $fail = $true
            "TEMPLATE   $issuesLabel/$($file.Name): $templateError"
        }
    }
    if ($byId.ContainsKey($fileId)) {
        $fail = $true
        "THEME   $issuesLabel/$($file.Name): duplicate issue id $fileId"
        continue
    }
    $record = [pscustomobject]@{
        File          = $file.Name
        Id            = $fileId
        Title         = $(if ($fm.ContainsKey('title')) { $fm['title'] } else { '' })
        Status        = $(if ($fm.ContainsKey('status')) { $fm['status'] } else { '' })
        Priority      = $(if ($fm.ContainsKey('priority')) { $fm['priority'] } else { '' })
        Type          = $(if ($fm.ContainsKey('type')) { $fm['type'] } else { '' })
        Labels        = @(ConvertTo-StringList -Value $(if ($fm.ContainsKey('labels')) { $fm['labels'] } else { '' }))
        Theme         = $(if ($fm.ContainsKey('theme')) { $fm['theme'] } else { '' })
        Parent        = $(if ($fm.ContainsKey('parent')) { $fm['parent'] } else { '' })
        Relationships = $recordRelationships
        Order         = $order
        IsThemeRoot   = $false
        ResolvedTheme = ''
    }
    $record.IsThemeRoot = Test-IssueThemeType -Type $record.Type
    $byId[$fileId] = $record
    $records += $record
}

# --- 2. Parent chains: exist, no cycles --------------------------------------
foreach ($record in $records) {
    if ([string]::IsNullOrWhiteSpace($record.Parent)) { continue }
    $visited = @{}
    $visited[$record.Id] = $true
    $cursor = $record
    while (-not [string]::IsNullOrWhiteSpace($cursor.Parent)) {
        if ($visited.ContainsKey($cursor.Parent)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): parent chain cycles at '$($cursor.Parent)'"
            break
        }
        if (-not $byId.ContainsKey($cursor.Parent)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): parent '$($cursor.Parent)' does not exist"
            break
        }
        $visited[$cursor.Parent] = $true
        $parentRecord = $byId[$cursor.Parent]
        if (Test-IssueChildParentTypeConflict -ChildType $cursor.Type -ParentType $parentRecord.Type) {
            # Report and keep walking: a deeper repetition is its own violation.
            $fail = $true
            "THEME   $issuesLabel/$($record.File): child $($cursor.Id) has the same type '$($cursor.Type)' as its parent $($parentRecord.Id) - $issueParentTypeError"
        }
        $cursor = $parentRecord
    }
}

# --- 3. Theme relations ------------------------------------------------------
foreach ($record in $records) {
    if ($record.IsThemeRoot) {
        if (-not [string]::IsNullOrWhiteSpace($record.Theme)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): a theme must not declare 'theme:'"
        }
        if (-not [string]::IsNullOrWhiteSpace($record.Parent)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): a theme must not declare 'parent:'"
        }
        continue
    }
    if (-not [string]::IsNullOrWhiteSpace($record.Theme)) {
        if (-not $byId.ContainsKey($record.Theme)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): theme '$($record.Theme)' does not exist"
        }
        elseif (-not $byId[$record.Theme].IsThemeRoot) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): theme '$($record.Theme)' is not a theme root (set its type to 'theme')"
        }
        else {
            $record.ResolvedTheme = $record.Theme
        }
        continue
    }
    if ([string]::IsNullOrWhiteSpace($record.Parent)) {
        $fail = $true
        "THEME   $issuesLabel/$($record.File): not related to a theme - add 'theme: <id>' (or a parent chain ending at a theme)"
        continue
    }
    # Indirect relation: walk the parent chain until a theme (or a themed issue).
    $seen = @{}
    $seen[$record.Id] = $true
    $cursor = $record
    $resolved = $null
    $chainError = $null
    while (-not [string]::IsNullOrWhiteSpace($cursor.Parent)) {
        if ($seen.ContainsKey($cursor.Parent)) {
            $chainError = "parent chain cycles at '$($cursor.Parent)'"
            break
        }
        if (-not $byId.ContainsKey($cursor.Parent)) {
            $chainError = "parent '$($cursor.Parent)' does not exist"
            break
        }
        $seen[$cursor.Parent] = $true
        $cursor = $byId[$cursor.Parent]
        if ($cursor.IsThemeRoot) {
            $resolved = $cursor.Id
            break
        }
        if (-not [string]::IsNullOrWhiteSpace($cursor.Theme)) {
            if (-not $byId.ContainsKey($cursor.Theme) -or -not $byId[$cursor.Theme].IsThemeRoot) {
                $chainError = "parent '$($cursor.Id)' references invalid theme '$($cursor.Theme)'"
            }
            else {
                $resolved = $cursor.Theme
            }
            break
        }
    }
    if ($chainError) {
        $fail = $true
        "THEME   $issuesLabel/$($record.File): $chainError"
    }
    elseif ($null -eq $resolved) {
        $fail = $true
        "THEME   $issuesLabel/$($record.File): parent chain '$($record.Parent)' does not reach a theme"
    }
    else {
        $record.ResolvedTheme = $resolved
    }
}

# --- 3b. Relationships: targets exist, no self-reference ---------------------
# Typed links (references/issue-field-contract.md): every <relation>:<NNNN>
# entry must resolve to a record in this store and may not point at itself.
foreach ($record in $records) {
    foreach ($pair in @($record.Relationships)) {
        if ($pair.Target -eq $record.Id) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): relationships '$($pair.Relation):$($pair.Target)' points at itself"
        }
        elseif (-not $byId.ContainsKey($pair.Target)) {
            $fail = $true
            "THEME   $issuesLabel/$($record.File): relationships '$($pair.Relation):$($pair.Target)' does not exist"
        }
    }
}

# Every theme must carry active work (otherwise it is clutter to archive), and
# its status must agree with its completion - a theme rendered at 100% beside an
# 'open' pill is self-contradictory. Completion is the view's own definition
# (assets/tree-template.html): done / (children - closed without completing),
# an all-excluded theme being vacuously complete. Status stays authoritative
# (enforced, not derived), and the two directions are mutually exclusive, so any
# reported state has a fix.
foreach ($record in $records) {
    if (-not $record.IsThemeRoot) { continue }
    $members = @($records | Where-Object {
        -not $_.IsThemeRoot -and $_.ResolvedTheme -eq $record.Id
    })
    if ($members.Count -eq 0) {
        $fail = $true
        "THEME   $issuesLabel/$($record.File): theme has no active child issues"
        continue
    }
    $countable = $members.Count - @($members | Where-Object { $issueExcludedStatus -contains $_.Status }).Count
    $doneCount = @($members | Where-Object { $issueCompletedStatus -contains $_.Status }).Count
    $pct = 100
    if ($countable -gt 0) {
        # Round half away from zero: JavaScript's Math.round, so this percentage
        # and the one the HTML view prints can never drift apart.
        $pct = [int][math]::Round($doneCount * 100 / $countable,
            [System.MidpointRounding]::AwayFromZero)
    }
    $complete = ($doneCount -eq $countable)
    if ($complete -and -not ($issueSettledStatus -contains $record.Status)) {
        $fail = $true
        $scope = "$doneCount of $countable child issues done"
        if ($countable -eq 0) { $scope = 'every child is excluded (closed without completing)' }
        "THEME   $issuesLabel/$($record.File): theme is 100% complete ($scope) but status is '$($record.Status)' - set a settled status ('done', 'not-planned', 'duplicate' or 'dropped')"
    }
    elseif (($issueCompletedStatus -contains $record.Status) -and -not $complete) {
        $fail = $true
        $remaining = @($members |
            Where-Object { -not ($issueSettledStatus -contains $_.Status) } |
            Group-Object Status |
            Sort-Object Name |
            ForEach-Object { "$($_.Count) $($_.Name)" })
        "THEME   $issuesLabel/$($record.File): theme is marked done but only $pct% complete ($($countable - $doneCount) of $countable child issues not done: $($remaining -join ', '))"
    }
}

if ($fail) {
    "issue-tree: FAILED - fix the THEME and TEMPLATE errors above, then re-run"
    exit 1
}

if ($Check -and $Inventory) {
    "issue-tree: pass either -Check or -Inventory, not both"
    exit 1
}

# --- 4. Inventory: the store as machine rows ---------------------------------
if ($Inventory) {
    $changedLeaves = $null
    $changedCount = 0
    if ($Changed) {
        # Uncommitted changes under the store: staged, unstaged and untracked
        # all count (git status --porcelain vs HEAD), which is exactly the set a
        # session has touched since the last commit.
        $changedLeaves = @{}
        if (Get-Command git -ErrorAction SilentlyContinue) {
            $prefix = (($issuesDir -replace '\\', '/').TrimEnd('/')) + '/'
            foreach ($line in @(git status --porcelain -- $issuesDir 2>$null)) {
                if ([string]::IsNullOrWhiteSpace($line) -or $line.Length -lt 4) { continue }
                $path = $line.Substring(3).Trim().Trim('"')
                if ($path -match '^(.*) -> (.*)$') { $path = $Matches[2] }
                $leaf = ($path -replace '\\', '/')
                if (-not $leaf.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $changedLeaves[$leaf.Substring($prefix.Length)] = $true
            }
        }
        if ($changedLeaves.Count -eq 0) {
            "issue-tree: no uncommitted changes under $issuesDir"
        }
    }
    if (-not $Brief) {
        'id|type|status|priority|theme|parent|order|file|labels|title'
        foreach ($record in $records) {
            if ($null -ne $changedLeaves -and -not $changedLeaves.ContainsKey($record.File)) { continue }
            $changedCount++
            $themeField = '-'
            if (-not [string]::IsNullOrWhiteSpace($record.ResolvedTheme)) {
                $themeField = $record.ResolvedTheme
            }
            $parentField = '-'
            if (-not [string]::IsNullOrWhiteSpace($record.Parent)) {
                $parentField = $record.Parent
            }
            $labelsField = '-'
            if ($record.Labels.Count -gt 0) {
                $labelsField = ($record.Labels -join ',')
            }
            "$($record.Id)|$($record.Type)|$($record.Status)|$($record.Priority)|$themeField|$parentField|$($record.Order)|$($record.File)|$labelsField|$($record.Title)"
        }
    }
    $maxId = 0
    foreach ($record in $records) {
        $parsedId = 0
        if ([int]::TryParse($record.Id, [ref]$parsedId) -and $parsedId -gt $maxId) {
            $maxId = $parsedId
        }
    }
    $archivedDir = $archiveDir
    if (Test-Path -LiteralPath $archivedDir) {
        foreach ($archived in (Get-ChildItem -LiteralPath $archivedDir -File -Filter '*.md')) {
            if ($archived.Name -match '^(\d{4})-') {
                $parsedId = [int]$Matches[1]
                if ($parsedId -gt $maxId) { $maxId = $parsedId }
            }
        }
    }
    # Union with every worktree checkout of this clone: an id committed on an
    # unmerged branch exists only in that worktree's .issues, and its lease may
    # already be released or expired - the local scan alone would hand it out
    # again (the historical double-filing failure).
    $union = Get-IssueIdUsageAcrossRoots -Roots @(Get-IssueIdWorktreeRoots) -IssuesDir $issuesDir -ArchiveDir $archiveDir
    if ($union.MaxId -gt $maxId) { $maxId = $union.MaxId }
    # NEXT_ID must agree with the allocator (issue-new-id.ps1): skip ids that
    # are only reserved (outstanding lease in the shared lease store), and take
    # the union max computed above for ids filed only in sibling worktrees.
    $nextCandidate = $maxId + 1
    $reservedLeases = Get-IssueIdLeases -LeaseDir (Get-IssueIdLeaseDir)
    while ($nextCandidate -le 9999 -and
        $reservedLeases.Active.ContainsKey(('{0:D4}' -f $nextCandidate))) {
        $nextCandidate++
    }
    $nextId = '{0:D4}' -f $nextCandidate
    if ($Brief) {
        $themeCount = @($records | Where-Object { $_.IsThemeRoot }).Count
        "SUMMARY|themes=$themeCount|issues=$(@($records).Count - $themeCount)"
    }
    if ($Changed) {
        "CHANGED|$changedCount"
        if ($changedCount -eq 0 -and $changedLeaves.Count -gt 0) {
            "issue-tree: $($changedLeaves.Count) changed file(s) under $issuesDir matched no active issue row"
        }
    }
    ''
    "NEXT_ID|$nextId"
    exit 0
}

# --- 5. Render the tree ------------------------------------------------------
# Render from the git INDEX, not the working directory: a row whose file is
# untracked is a dangling link in every clone that fetches the commit (a
# 2026-11-28 docs commit shipped rows for 7 untracked issues exactly this way
# - the tree gate regenerated from the working dir and staged the result).
# Untracked files stage in with their own commit; until then the tree stays
# honest and a notice says what was held out. Outside a git repo, when the
# store itself is untracked, or when run from anywhere but the repo root, fall
# back to every working-dir file (the historical behaviour). NOTE the filter
# is render-only: section 1 validation and -Inventory still see every file, so
# NEXT_ID keeps reserving ids that only exist as untracked files.
$trackedNames = $null   # $null = unfiltered; hashtable = index membership
if (Get-Command git -ErrorAction SilentlyContinue) {
    $gitTopRaw = @(git rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -eq 0 -and $gitTopRaw.Count -gt 0) {
        # git prints forward slashes even on Windows; normalize both sides
        # before comparing, or every Windows check silently falls back.
        $norm = { param($s) ([string]$s) -replace '/', '\' }
        $cwdNorm = (& $norm (Get-Location).Path).TrimEnd('\')
        $topNorm = (& $norm $gitTopRaw[0]).TrimEnd('\')
        # Only trust the index when the store sits at the repo root the script
        # documents; a subdir inside some larger repo would list the wrong tree.
        if ([string]::Equals($cwdNorm, $topNorm, [StringComparison]::OrdinalIgnoreCase)) {
            $prefix = (($issuesDir -replace '\\', '/').TrimEnd('/')) + '/'
            $lsOut = @(git ls-files -- $issuesDir 2>$null)
            if ($LASTEXITCODE -eq 0 -and @($lsOut).Count -eq 0 -and @($records).Count -gt 0) {
                # Store exists on disk but nothing in it is in the index: a
                # brand-new local store (or an ignored one) whose tree is a
                # local view. Filtering would render an empty tree - fall back.
                $trackedNames = $null
            }
            elseif ($LASTEXITCODE -eq 0) {
                $trackedNames = @{}
                foreach ($line in $lsOut) {
                    $p = $line -replace '\\', '/'
                    if (-not $p.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
                    $leaf = $p.Substring($prefix.Length)
                    if ($leaf -match '/') { continue }   # nested (archived/): records are top-level only
                    $trackedNames[$leaf] = $true
                }
            }
        }
    }
}
$renderRecords = $records
$heldUntracked = @()
$heldNoTheme = @()
if ($null -ne $trackedNames) {
    $renderRecords = @()
    foreach ($record in $records) {
        if ($trackedNames.ContainsKey($record.File)) { $renderRecords += $record }
        else { $heldUntracked += $record.File }
    }
    # A staged child whose theme root is not staged cannot be placed under a
    # header that will not exist: hold it back too, or SUMMARY would count a
    # row the tree never prints. It reappears the moment its theme stages.
    $renderThemeIds = @{}
    foreach ($record in $renderRecords) { if ($record.IsThemeRoot) { $renderThemeIds[$record.Id] = $true } }
    $placed = @()
    foreach ($record in $renderRecords) {
        if (-not $record.IsThemeRoot -and -not $renderThemeIds.ContainsKey($record.ResolvedTheme)) {
            $heldNoTheme += $record.File
            continue
        }
        $placed += $record
    }
    $renderRecords = $placed
    if ($heldUntracked.Count -gt 0) {
        "issue-tree: $($heldUntracked.Count) untracked issue file(s) kept out of the tree (stage them to include): $($heldUntracked -join ', ')"
    }
    if ($heldNoTheme.Count -gt 0) {
        "issue-tree: $($heldNoTheme.Count) staged issue file(s) held back until their theme root is staged: $($heldNoTheme -join ', ')"
    }
}
$themes = @($renderRecords |
    Where-Object { $_.IsThemeRoot } |
    Sort-Object @{ Expression = { Get-PriorityRank $_.Priority } }, @{ Expression = { $_.Id } })
$children = @($renderRecords | Where-Object { -not $_.IsThemeRoot })
$sortedChildren = @($children |
    Sort-Object @{ Expression = { Get-PriorityRank $_.Priority } },
                 @{ Expression = { $_.Order } },
                 @{ Expression = { $_.Id } })

$pCounts = @{}
foreach ($priority in $validPriority) { $pCounts[$priority] = 0 }
$blocked = 0
foreach ($child in $children) {
    if ($pCounts.ContainsKey($child.Priority)) { $pCounts[$child.Priority]++ }
    if ($child.Status -eq 'blocked') { $blocked++ }
}
$lines = @()
$lines += '# Issue tree'
$lines += ''
$lines += '<!-- Generated by issue-tree.ps1 (issue-tracking skill) - do not edit by hand. -->'
$lines += '<!-- Regenerate: pwsh <skill-folder>/scripts/issue-tree.ps1 | Validate: the same script with -Check -->'
$lines += '<!-- Human view: .issues/tree.html - render: pwsh <skill-folder>/scripts/render-issue-tree.ps1 -->'
$lines += '<!-- Machine grammar (blank and comment lines are not data): -->'
$lines += '<!--   SUMMARY|themes=N|issues=N|P0=N|P1=N|P2=N|P3=N|blocked=N -->'
$lines += '<!--   NEXT|id|theme|priority|status|title          (absent when nothing actionable) -->'
$lines += '<!--   ## THEME|id|priority|status|title -->'
$lines += '<!--   - id|theme|parent|priority|status|title      (indent = nesting, 3 spaces per -->'
$lines += '<!--     level, parent "-" = theme root; title is last and may contain "|") -->'
$lines += ''
$lines += "SUMMARY|themes=$($themes.Count)|issues=$($children.Count)|P0=$($pCounts['P0'])|P1=$($pCounts['P1'])|P2=$($pCounts['P2'])|P3=$($pCounts['P3'])|blocked=$blocked"
$lines += ''

# "What to do next": first actionable child in theme order. Actionable = work
# ready to start or underway (todo/in-progress, plus the legacy alias open);
# draft, backlog, in-review and blocked are deliberately not "next".
$next = $null
foreach ($theme in $themes) {
    foreach ($child in @($sortedChildren | Where-Object { $_.ResolvedTheme -eq $theme.Id })) {
        if ($child.Status -eq 'todo' -or $child.Status -eq 'in-progress' -or $child.Status -eq 'open') {
            $next = $child
            break
        }
    }
    if ($null -ne $next) { break }
}
if ($null -ne $next) {
    $lines += "NEXT|$($next.Id)|$($next.ResolvedTheme)|$($next.Priority)|$($next.Status)|$($next.Title)"
    $lines += ''
}

foreach ($theme in $themes) {
    $lines += "## THEME|$($theme.Id)|$($theme.Priority)|$($theme.Status)|$($theme.Title)"
    $lines += ''
    $themeChildren = @($sortedChildren | Where-Object { $_.ResolvedTheme -eq $theme.Id })
    $memberIds = @{}
    foreach ($member in $themeChildren) { $memberIds[$member.Id] = $true }
    $roots = @($themeChildren | Where-Object {
        [string]::IsNullOrWhiteSpace($_.Parent) -or -not $memberIds.ContainsKey($_.Parent)
    })
    $seen = @{}
    foreach ($root in $roots) {
        $seen[$root.Id] = $true
        $rootParent = '-'
        if (-not [string]::IsNullOrWhiteSpace($root.Parent)) { $rootParent = $root.Parent }
        $lines += "- $($root.Id)|$($root.ResolvedTheme)|$rootParent|$($root.Priority)|$($root.Status)|$($root.Title)"
        $lines += Get-ChildLines -ParentId $root.Id -ThemeChildren $themeChildren -Depth 1 -Seen $seen
    }
    $lines += ''
}

$generated = ($lines -join [Environment]::NewLine) + [Environment]::NewLine
$absTree = Join-Path -Path (Get-Location).Path -ChildPath $treePath

if ($Check) {
    if (-not (Test-Path -LiteralPath $absTree)) {
        "TREE    $treeLabel is missing - run: pwsh $PSCommandPath"
        exit 1
    }
    $existing = [System.IO.File]::ReadAllText($absTree, [System.Text.Encoding]::UTF8)
    $normExisting = ($existing -replace "`r`n", "`n").TrimEnd("`n")
    $normGenerated = ($generated -replace "`r`n", "`n").TrimEnd("`n")
    if ($normExisting -ne $normGenerated) {
        "TREE    $treeLabel is stale - run: pwsh $PSCommandPath"
        exit 1
    }
    "issue-tree: OK ($($themes.Count) themes, $($children.Count) issues, tree.md fresh)"
    exit 0
}

[System.IO.File]::WriteAllText($absTree, $generated, [System.Text.UTF8Encoding]::new($false))
$stageNote = ''
if ($Fix) { $stageNote = Stage-Artifact -Path $treePath -Label 'issue-tree' }
"issue-tree: OK ($($themes.Count) themes, $($children.Count) issues, wrote $treeLabel$stageNote)"
exit 0
