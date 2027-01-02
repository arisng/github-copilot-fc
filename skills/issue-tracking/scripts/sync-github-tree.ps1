<#
.SYNOPSIS
    Syncs the committed github issue tree (manifest treeFile) from GitHub Issues.

.DESCRIPTION
    Reads .issues/issue-tracker.json (refuses unless tracker: github AND
    treeSource: github), composes the membership query with
    query-composition-lib.ps1 anchored to ONE asOf epoch captured at start,
    fetches issues with gh, maps them to the issue-tree.ps1 grammar and writes
    treeFile. The caller then runs render-issue-tree.ps1.

    Spec: sketch v6 sections 1.1 / 1.4 / 1.5 / 1.6; evidence: critique
    sections F (F.0.2, F.1, F.3, F.4) and G.

    Decisions (spec silent or explicitly delegated to this script):
      - Count policy: the GraphQL ISSUE_ADVANCED issueCount call runs ONLY
        when issueQuery is set (membership was explicitly configured).
        Knob-only syncs skip the network count and keep the honest fetched
        floor (total = fetched rows, banner words it as >=N). A failed count
        call falls back to the floor with a warning (flagged).
      - -FromJson <file>: offline fixture mode used by the tests - no gh, no
        network. fetch = first treeMaxIssues+1 entries of fixture.issues
        (gh --limit semantics); fixture.exactCount and fixture.viewerLogin
        stand in for the count and viewer calls. Fixture format is documented
        in tests/test_sync_github_tree.py.
      - -Check is NOT an offline validator here (nothing here is
        reproducible offline): lint runs issue-tree.ps1 -Check (structural)
        plus render-issue-tree.ps1 -Check (byte-compare), per sketch 1.3.
        The switch only points at those two commands and fails - never a
        false green.
      - Priority field: issues without a priority:P0..P3 label carry the
        literal value "none" - they sort after every labeled row, then by
        number, and are never counted into the P0..P3 SUMMARY buckets.
      - Issue status: precedence is status: label (open issues only - explicit
        intent) > native Issue.status (a supplemental paginated GraphQL search
        over the same membership, because gh issue list --json cannot carry it)
        > the state/stateReason approximation. Offline fixtures may carry a
        per-issue `status` (the PlanningStatus shape); absent = approximation.
        A native token that disagrees with the issue's state is discarded with
        a warning, and unmapped statuses fall back with one coverage warning.
      - Pre-epoch lookback guard: BEFORE any gh call the script refuses a
        treeLookbackDays whose anchor (asOf minus the days) precedes
        1971-01-01 - GitHub's issue search silently returns 0 rows for a
        pre-epoch created:>= anchor (an empty tree that looks valid and exits
        0), so the manifest is fixed first (references/manifest-schema.md).
        issue-tracker-init.ps1 -Apply enforces the same threshold.
      - Section (THEME) header fields come from the theme ISSUE: priority =
        best labeled priority across the theme and its shown members (none when
        nothing is labeled), status = open when any of them is live, else a
        settled token (done, not-planned, duplicate, dropped); title = the
        theme issue's own title. The theme record is the header, never a row.
      - Sanitization: CR/LF/control chars are stripped from titles, label
        names, milestone text and the FILTER payload before anything is
        written (audit C3 - a newline silently truncates a row).
      - Theme relation (references/ADR-0001, 0003): a theme IS an issue, identified
        by the native issue type `theme` (case-insensitive); labels carry no
        grouping meaning. A `theme` or `theme:<slug>` label is a hard error that
        names the migration fix - the retired label model is refused, never
        silently ignored. Membership is the native sub-issue chain. Five
        situations FAIL the run instead of emitting a plausible-looking tree:
        a nested theme, a theme with no children, an issue whose chain never
        reaches a theme, an issue whose parent was excluded by the lookback,
        the query, or the cap, and a child whose type repeats its parent's (any
        taxonomy type - a theme under a theme is the nested-theme case above;
        an untyped side is not a conflict). Section ids are theme issue numbers,
        padded for display and sorted numerically (references/ADR-0002).
      - Issue type: GitHub's native `type` field (fetched as `issueType`) is
        load-bearing - it decides theme roots - and the tree row grammar has no
        slot for it, so the sync does not render it. A value outside the
        manifest's `issueTypes` vocabulary is still only a warning, because a
        repo that has not adopted types yet must still render.

.EXAMPLE
    pwsh <skill-folder>/scripts/sync-github-tree.ps1
.EXAMPLE
    pwsh <skill-folder>/scripts/sync-github-tree.ps1 -Repo owner/name
#>
param(
    [switch]$Check,
    [string]$Repo,
    [string]$FromJson,
    # Preset names to sync (repeatable). `all` means every configured preset;
    # omitted means the default preset only (references/manifest-schema.md).
    [string[]]$Preset
)

$ErrorActionPreference = 'Stop'

if ($Check) {
    # Sketch 1.3: the github tree has no offline regeneration, so there is
    # nothing for this script to re-validate. Fail loud with the real gates
    # rather than pretending to a check of its own.
    "sync-github-tree: -Check is offline-deferred - the github tree is validated by:"
    "sync-github-tree:   pwsh <skill-folder>/scripts/issue-tree.ps1 -Check"
    "sync-github-tree:   pwsh <skill-folder>/scripts/render-issue-tree.ps1 -Check"
    exit 1
}

. (Join-Path -Path $PSScriptRoot -ChildPath 'query-composition-lib.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-template-lib.ps1')

# --- Helpers ----------------------------------------------------------------

function Get-SanitizedText {
    # Strips CR/LF/C0 controls + DEL. Titles, label names, milestone text and
    # the FILTER payload all pass through here before they reach a line.
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return [regex]::Replace($Value, '[\x00-\x1F\x7F]', '')
}

function Get-PriorityRank {
    param([string]$Priority)
    switch ($Priority) {
        'P0' { return 0 }
        'P1' { return 1 }
        'P2' { return 2 }
        'P3' { return 3 }
        default { return 4 }
    }
}

function Get-OrdinalFirst {
    # Ordinal-first string of the set (never first-seen order - sketch 1.5).
    param([string[]]$Values)
    $clean = @($Values | Where-Object { -not [string]::IsNullOrEmpty($_) })
    if ($clean.Count -eq 0) { return $null }
    $arr = [string[]]$clean
    [Array]::Sort($arr, [System.StringComparer]::Ordinal)
    return $arr[0]
}

function ConvertTo-IssueStatusToken {
    # Native Issue.status (PlanningStatus) -> the local canonical token
    # (references/issue-field-contract.md). Tries the display name first
    # ("In Review" -> in-review), then the stable category key
    # ("completed" -> done via the alias table); both normalized to
    # lowercase kebab-case. Returns $null when nothing maps - the caller
    # falls back to the state/stateReason approximation and counts the
    # issue into the coverage warning.
    param($Status)
    if ($null -eq $Status) { return $null }
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($null -ne $Status.PSObject.Properties['name'] -and
        -not [string]::IsNullOrWhiteSpace([string]$Status.name)) {
        $candidates.Add([string]$Status.name)
    }
    if ($null -ne $Status.PSObject.Properties['category'] -and $null -ne $Status.category) {
        $category = $Status.category
        if ($null -ne $category.PSObject.Properties['key'] -and
            -not [string]::IsNullOrWhiteSpace([string]$category.key)) {
            $candidates.Add([string]$category.key)
        }
        if ($null -ne $category.PSObject.Properties['name'] -and
            -not [string]::IsNullOrWhiteSpace([string]$category.name)) {
            $candidates.Add([string]$category.name)
        }
    }
    # GitHub's category keys are stable slugs; a few spell differently from
    # the contract's canonical tokens (observed: key 'completed' vs 'done').
    $alias = @{ 'completed' = 'done' }
    foreach ($candidate in $candidates) {
        $token = ($candidate.Trim().ToLowerInvariant() -replace '[ _]+', '-')
        if ($alias.ContainsKey($token)) { $token = $alias[$token] }
        if ($issueCanonicalStatus -contains $token) { return $token }
    }
    return $null
}

function Sort-GithubRows {
    # Row order (sketch 1.5 step 5c): priority -> order -> number, where
    # order = fetch index (query sort: selection order) and unlabeled rows
    # sort after every labeled row, then by number. Number is unique, so the
    # total order is deterministic without relying on sort stability.
    param([object[]]$Rows)
    $clean = @($Rows | Where-Object { $null -ne $_ })
    if ($clean.Count -le 1) { return @($clean) }
    $keys = @(
        @{ Expression = { if ($null -eq $_.PriorityRank) { 1 } else { 0 } } }
        @{ Expression = { if ($null -eq $_.PriorityRank) { 0 } else { $_.PriorityRank } } }
        @{ Expression = { if ($null -eq $_.PriorityRank) { 0 } else { $_.FetchIndex } } }
        @{ Expression = { $_.Number } }
    )
    return @($clean | Sort-Object -Property $keys)
}

function Add-GithubSubtreeRows {
    # Parent-first, contiguous subtree emission. Children appear only under a
    # root that was reached here, so a cap taken as a prefix of this sequence
    # can never orphan a nested row. $Seen guards shared/cyclic input.
    param($Row, [int]$Depth, $ChildrenMap, $Flat, $Seen)
    if ($Seen.ContainsKey($Row.Id)) { return }
    $Seen[$Row.Id] = $true
    [void]$Flat.Add(@{ Row = $Row; Depth = $Depth })
    if ($ChildrenMap.ContainsKey($Row.Id)) {
        foreach ($kid in $ChildrenMap[$Row.Id]) {
            Add-GithubSubtreeRows -Row $kid -Depth ($Depth + 1) -ChildrenMap $ChildrenMap -Flat $Flat -Seen $Seen
        }
    }
}

# --- 1. Manifest + compound guard (sketch 1.2) ------------------------------

$manifestPath = Join-Path -Path '.issues' -ChildPath 'issue-tracker.json'
if (-not (Test-Path -LiteralPath $manifestPath) -and (Test-Path -LiteralPath (Join-Path -Path '.github' -ChildPath 'issue-tracker.json'))) {
    "sync-github-tree: legacy manifest at .github/issue-tracker.json - migrate it first: New-Item -ItemType Directory -Force .issues; git mv .github/issue-tracker.json .issues/issue-tracker.json (issue-tracking skill, references/migration.md)"
    exit 1
}
if (-not (Test-Path -LiteralPath $manifestPath)) {
    "sync-github-tree: .issues/issue-tracker.json not found - create it with issue-tracker-init.ps1 (tracker: github)"
    exit 1
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$names = @($manifest.PSObject.Properties.Name)
$tracker = 'local-markdown'
if ($names -contains 'tracker' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.tracker)) {
    $tracker = [string]$manifest.tracker
}
$treeSource = 'local-markdown'
if ($names -contains 'treeSource' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.treeSource)) {
    $treeSource = [string]$manifest.treeSource
}
if ($tracker -ne 'github') {
    "sync-github-tree: tracker '$tracker' is not github - this script syncs the github issue tree (issue-tracking skill, step 0)"
    exit 1
}
if ($treeSource -ne 'github') {
    "sync-github-tree: treeSource is '$treeSource' - set treeSource: 'github' in .issues/issue-tracker.json to sync the github tree"
    exit 1
}

# issueQuery is the default preset's query for backward compatibility
$issueQuery = ''
if ($names -contains 'issueQuery' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.issueQuery)) {
    $issueQuery = [string]$manifest.issueQuery
}

# --- 1b. Preset list (references/manifest-schema.md `githubQueryPresets`) ----
# One snapshot per preset: treeFile for the single/default case, otherwise
# tree.<name>.md beside it. issueQuery stays the default preset's query so an
# old manifest keeps syncing the same view.

$treeFileBase = '.issues/tree.md'
if ($names -contains 'treeFile' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.treeFile)) {
    $treeFileBase = [string]$manifest.treeFile
}
$configuredPresets = [System.Collections.Generic.List[object]]::new()
if ($names -contains 'githubQueryPresets') {
    foreach ($rawPreset in @($manifest.githubQueryPresets)) {
        if ($null -eq $rawPreset -or [string]::IsNullOrWhiteSpace([string]$rawPreset.name)) { continue }
        $isDefault = $false
        if ($null -ne $rawPreset.PSObject.Properties['default']) { $isDefault = [bool]$rawPreset.default }
        $configuredPresets.Add(@{
            Name    = ([string]$rawPreset.name).Trim()
            Query   = ([string]$rawPreset.query).Trim()
            Default = $isDefault
        })
    }
}
if ($configuredPresets.Count -eq 0) {
    $configuredPresets.Add(@{ Name = 'default'; Query = $issueQuery; Default = $true })
}
$defaultPresets = @($configuredPresets | Where-Object { $_.Default })
if ($defaultPresets.Count -gt 1) {
    "sync-github-tree: githubQueryPresets has $($defaultPresets.Count) entries marked default - at most one is allowed (issue-tracker-init.ps1 validates this at -Apply)"
    exit 1
}
$requested = @()
if ($PSBoundParameters.ContainsKey('Preset') -and @($Preset).Count -gt 0) {
    foreach ($entry in $Preset) { foreach ($piece in ([string]$entry).Split(',')) { if (-not [string]::IsNullOrWhiteSpace($piece)) { $requested += $piece.Trim() } } }
}
$presetList = [System.Collections.Generic.List[object]]::new()
if ($requested.Count -eq 0) {
    if ($defaultPresets.Count -eq 1) { $presetList.Add($defaultPresets[0]) }
    elseif ($configuredPresets.Count -eq 1) { $presetList.Add($configuredPresets[0]) }
    else {
        "sync-github-tree: githubQueryPresets has no default entry - pass -Preset <name> (or mark one default with issue-tracker-init.ps1 -DefaultQueryPreset)"
        exit 1
    }
}
elseif ($requested -contains 'all') {
    foreach ($configured in $configuredPresets) { $presetList.Add($configured) }
}
else {
    foreach ($wanted in $requested) {
        $match = $configuredPresets | Where-Object { $_.Name -eq $wanted } | Select-Object -First 1
        if ($null -eq $match) {
            "sync-github-tree: preset '$wanted' is not one of: $(@($configuredPresets | ForEach-Object { $_.Name }) -join ', ') (or all)"
            exit 1
        }
        $presetList.Add($match)
    }
}
function Set-PresetTreePath { param($presetEntry, [string]$Path) if ($presetEntry -is [System.Collections.IDictionary]) { $presetEntry['TreePath'] = $Path } else { $presetEntry | Add-Member -NotePropertyName TreePath -NotePropertyValue $Path -Force } }
$multiPreset = $configuredPresets.Count -gt 1
foreach ($presetEntry in $presetList) {
    if ($multiPreset) {
        Set-PresetTreePath -Preset $presetEntry -Path (($treeFileBase -replace '\.md$', '') + '.' + $presetEntry.Name + '.md')
    }
    else {
        Set-PresetTreePath -Preset $presetEntry -Path ($treeFileBase)
    }
}

# --- 2. Limits, query, repo --------------------------------------------------

$treeMaxIssues = 300
if ($names -contains 'treeMaxIssues' -and $null -ne $manifest.treeMaxIssues) {
    $parsedLimit = 0
    if (-not [int]::TryParse([string]$manifest.treeMaxIssues, [ref]$parsedLimit) -or $parsedLimit -lt 1) {
        "sync-github-tree: treeMaxIssues must be a positive integer (got '$($manifest.treeMaxIssues)')"
        exit 1
    }
    $treeMaxIssues = $parsedLimit
}
$treeLookbackDays = 365
if ($names -contains 'treeLookbackDays' -and $null -ne $manifest.treeLookbackDays) {
    $parsedDays = 0
    if (-not [int]::TryParse([string]$manifest.treeLookbackDays, [ref]$parsedDays) -or $parsedDays -lt 1) {
        "sync-github-tree: treeLookbackDays must be a positive integer (got '$($manifest.treeLookbackDays)')"
        exit 1
    }
    $treeLookbackDays = $parsedDays
}
$treeIncludeClosed = $true
if ($names -contains 'treeIncludeClosed' -and $null -ne $manifest.treeIncludeClosed) {
    $treeIncludeClosed = [bool]$manifest.treeIncludeClosed
}
$treeMinPriority = ''
if ($names -contains 'treeMinPriority' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.treeMinPriority)) {
    $treeMinPriority = ([string]$manifest.treeMinPriority).Trim()
    if ($treeMinPriority -cnotin @('P0', 'P1', 'P2', 'P3')) {
        "sync-github-tree: treeMinPriority must be one of P0, P1, P2, P3 (got '$treeMinPriority')"
        exit 1
    }
}
# Freshness is advisory: it warns when the previous snapshot's asOf is older
# than this many hours, so a stale committed view is noticed before it is
# trusted. It never blocks (the snapshot is a frozen, offline-verifiable
# artifact) and the new snapshot always carries the current asOf.
$treeFreshnessHours = 0
if ($names -contains 'treeFreshnessHours' -and $null -ne $manifest.treeFreshnessHours) {
    $parsedFresh = 0
    if (-not [int]::TryParse([string]$manifest.treeFreshnessHours, [ref]$parsedFresh) -or $parsedFresh -lt 1) {
        "sync-github-tree: treeFreshnessHours must be a positive integer (got '$($manifest.treeFreshnessHours)')"
        exit 1
    }
    $treeFreshnessHours = $parsedFresh
}
$repoName = ''
if (-not [string]::IsNullOrWhiteSpace($Repo)) {
    $repoName = $Repo.Trim()
}
elseif ($names -contains 'repo' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.repo)) {
    $repoName = ([string]$manifest.repo).Trim()
}
if ($repoName -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    "sync-github-tree: repo '$repoName' is not an owner/name GitHub repository (set the manifest 'repo' field or pass -Repo)"
    exit 1
}

# Taxonomy (references/manifest-schema.md): the configured `issueTypes`, used to
# flag fetched issues whose native GitHub type falls outside the vocabulary.
# An absent key means the shipped defaults; a broken list fails the sync loudly
# rather than silently accepting any type.
$taxonomyTypes = @()
$taxonomyOverride = $null
if ($names -contains 'issueTypes') { $taxonomyOverride = $manifest.issueTypes }
$taxonomy = Get-IssueTypeTaxonomy -Overrides $taxonomyOverride
if ($taxonomy.Errors.Count -gt 0) {
    foreach ($err in $taxonomy.Errors) { "sync-github-tree: $err" }
    exit 1
}
$taxonomyTypes = @($taxonomy.Types)

$treePath = '.issues/tree.md'
if ($names -contains 'treeFile' -and -not [string]::IsNullOrWhiteSpace([string]$manifest.treeFile)) {
    $treePath = [string]$manifest.treeFile
}
$treeLabel = $treePath -replace '\\', '/'

# --- 3. asOf anchor (the ONE wall-clock read, sketch 1.4) ---------------------

$asOf = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

# Pre-epoch guard: refuse BEFORE any gh/network call. GitHub's issue search
# silently returns 0 rows when the composed created:>=(asOf - treeLookbackDays)
# anchor precedes the Unix epoch - an empty tree that looks valid and exits 0.
# The threshold lives in query-composition-lib.ps1 ($GithubSearchSafeAnchorEpoch,
# dot-sourced above) with the empirical probe that justifies it; both this script
# and issue-tracker-init.ps1 enforce the same constant.
$safeAnchorEpoch = [int64]$GithubSearchSafeAnchorEpoch
if (($asOf - ([int64]$treeLookbackDays * 86400)) -lt $safeAnchorEpoch) {
    $maxSafeLookbackDays = [int64][math]::Floor(($asOf - $safeAnchorEpoch) / 86400)
    "sync-github-tree: treeLookbackDays in .issues/issue-tracker.json ($treeLookbackDays days) composes a created:>= anchor before 1971-01-01 - GitHub's issue search silently returns 0 rows for a pre-epoch anchor (an empty tree that looks valid, exit 0); fix treeLookbackDays in .issues/issue-tracker.json to <= $maxSafeLookbackDays (or remove it for the 365-day default)"
    exit 1
}

if ($PSBoundParameters.ContainsKey('Preset') -and @($Preset).Count -eq 0) {
    # An explicitly empty list means every preset (the CLI arrives as one comma-joined string).
    $presetList.Clear()
    foreach ($configured in $configuredPresets) { $presetList.Add($configured) }
}
foreach ($presetEntry in $presetList) {
    # Per preset: its own query, fetch, count, rows and tree file. asOf and
    # snapshot to the same moment.
    $treePath = [string]$presetEntry.TreePath
    # The preset's OWN query: issueQuery is only the default preset's (backward
    # compatible), so a second preset must never inherit the first one's view.
    $issueQuery = ([string]$presetEntry.Query).Trim()
    $hasIssueQuery = -not [string]::IsNullOrWhiteSpace($issueQuery)
    $treeLabel = $treePath -replace '\\', '/'
        $presetLabel = "$($presetEntry.Name):"
        $warnings = [System.Collections.Generic.List[string]]::new()
    # --- 4. Query composition (sketch 1.5 step 2, frozen lib contract) ------------

    if ($hasIssueQuery) {
        # Defense in depth: gh exits 0 on garbage, this validator is the real
        # gate (critique a.6). The writer validates at -Apply; re-check here.
        $validation = Test-GithubIssueQuery -Query $issueQuery
        if (-not $validation.IsValid) {
            foreach ($err in @($validation.Errors)) { "sync-github-tree: issueQuery: $err" }
            exit 1
        }
    }
    $composed = ComposedGithubIssueQuery -Query $issueQuery -IncludeClosed $treeIncludeClosed -LookbackAnchorEpoch $asOf -LookbackDays $treeLookbackDays
    $classes = Get-GithubIssueQueryClasses -Query $composed.Query

    # --- 5. Offline fixture (tests) + viewer resolution (@me -> login) -----------

    $fromJsonMode = -not [string]::IsNullOrWhiteSpace($FromJson)
    $fixture = $null
    if ($fromJsonMode) {
        if (-not (Test-Path -LiteralPath $FromJson)) {
            "sync-github-tree: fixture '$FromJson' not found"
            exit 1
        }
        try {
            $fixture = Get-Content -LiteralPath $FromJson -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        catch {
            "sync-github-tree: fixture '$FromJson' is not valid JSON: $($_.Exception.Message)"
            exit 1
        }
    }

    $warnings = [System.Collections.Generic.List[string]]::new()
    # Advisory freshness: the snapshot being replaced states its own asOf, so
    # an old committed view is reported (never blocked) before it is trusted.
    if ($treeFreshnessHours -gt 0 -and (Test-Path -LiteralPath $treePath)) {
        $previousSummary = Select-String -LiteralPath $treePath -Pattern '^SUMMARY\|' -List | Select-Object -First 1
        if ($previousSummary) {
            $prevMatch = [regex]::Match($previousSummary.Line, 'asOfEpoch=(\d+)')
            if ($prevMatch.Success) {
                $prevAsOf = [long]$prevMatch.Groups[1].Value
                $ageHours = [math]::Round(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $prevAsOf) / 3600.0, 1)
                if ($ageHours -gt $treeFreshnessHours) {
                    $warnings.Add("previous snapshot $treeLabel was ${ageHours}h old (threshold ${treeFreshnessHours}h) - view may be stale until this sync lands")
                }
            }
        }
    }
    # A `theme*` label is the retired grouping model (references/ADR-0001): it is a
    # hard error naming the fix, not a warning, so a consumer migrating cannot
    # mistake "ignored" for "still working".
    $themeLabelErrors = [System.Collections.Generic.List[string]]::new()
    $resolvedLogin = ''
    if ($classes.HasViewer) {
        # The marker discloses whose view the snapshot was built for (sketch
        # 1.1/1.6); gh resolves @me itself inside the search query, so the login
        # rides ONLY the FILTER payload, never the gh query.
        if ($fromJsonMode) {
            if ($null -eq $fixture -or [string]::IsNullOrWhiteSpace([string]$fixture.viewerLogin)) {
                "sync-github-tree: viewer login could not be resolved (fixture.viewerLogin is absent)"
                exit 1
            }
            $resolvedLogin = Get-SanitizedText ([string]$fixture.viewerLogin)
        }
        else {
            $viewerOut = $null
            try {
                $viewerOut = & gh api graphql -f 'query={viewer{login}}' --jq '.data.viewer.login' 2>&1
            }
            catch {
                "sync-github-tree: viewer login could not be resolved: $($_.Exception.Message)"
                exit 1
            }
            if ($LASTEXITCODE -ne 0) {
                "sync-github-tree: viewer login could not be resolved (gh api graphql exit $LASTEXITCODE)"
                exit 1
            }
            $resolvedLogin = Get-SanitizedText ((($viewerOut | Out-String).Trim()))
            if ([string]::IsNullOrWhiteSpace($resolvedLogin)) {
                "sync-github-tree: viewer login could not be resolved (empty login)"
                exit 1
            }
        }
    }
    $filterPayload = $composed.Query
    if (-not [string]::IsNullOrWhiteSpace($resolvedLogin)) {
        $filterPayload = "$filterPayload @me→$resolvedLogin"
    }
    $filterPayload = Get-SanitizedText $filterPayload
        # --- 6. Fetch (sketch 1.5 step 2) --------------------------------------------

        $limit = $treeMaxIssues + 1
        $jsonFieldList = 'number,title,state,stateReason,labels,milestone,parent,subIssues,subIssuesSummary,issueType,createdAt,updatedAt,closedAt'
        $issues = @()
        if ($fromJsonMode) {
            $rawIssues = $null
            if ($null -ne $fixture) { $rawIssues = $fixture.issues }
            $allIssues = @()
            if ($null -ne $rawIssues) { $allIssues = @(@($rawIssues) | Where-Object { $null -ne $_ }) }
            # gh --limit semantics: the fixture is sliced exactly like the network
            # fetch, so cap+1 truncation probes behave identically offline.
            $issues = @($allIssues | Select-Object -First $limit)
        }
        else {
            $ghOut = @()
            try {
                $ghOut = & gh issue list --repo $repoName --state all --limit $limit --search $composed.Query --json $jsonFieldList 2>&1
            }
            catch {
                "sync-github-tree: gh could not be run: $($_.Exception.Message)"
                exit 1
            }
            if ($LASTEXITCODE -ne 0) {
                $ghText = Get-SanitizedText ((($ghOut | Out-String).Trim()))
                "sync-github-tree: gh issue list failed (exit $LASTEXITCODE) for query:"
                "sync-github-tree:   $($composed.Query)"
                if (-not [string]::IsNullOrWhiteSpace($ghText)) { "sync-github-tree: gh said: $ghText" }
                exit 1
            }
            try {
                $issues = @((($ghOut | Out-String)) | ConvertFrom-Json)
            }
            catch {
                "sync-github-tree: gh issue list returned unparseable JSON: $($_.Exception.Message)"
                exit 1
            }
        }
        $fetched = $issues.Count

        # --- 6b. Parent closure ---------------------------------------------------------
        # A query-scoped snapshot (a milestone-bound preset, a state filter) can
        # return a child whose native parent it excluded - a theme workstream may
        # live in another milestone. Resolve the ancestor chain by issue number so
        # theme resolution sees it (references/ADR-0003): a closure ancestor is
        # context only (it can supply a section header) and is never emitted as a
        # row, so each tree stays bound to its own query.
        $closureIssues = [System.Collections.Generic.List[object]]::new()
        $closureNumbers = @{}
        $knownNumbers = @{}
        foreach ($it in @($issues)) {
            $kn = 0
            if ($null -ne $it -and [int]::TryParse([string]$it.number, [ref]$kn)) { $knownNumbers[$kn] = $true }
        }
        $fixtureByNumber = @{}
        if ($fromJsonMode) {
            foreach ($it in @($allIssues)) {
                $fn = 0
                if ($null -ne $it -and [int]::TryParse([string]$it.number, [ref]$fn)) { $fixtureByNumber[$fn] = $it }
            }
        }
        $pendingParents = [System.Collections.Generic.List[int]]::new()
        $isPending = @{}
        $enqueueMissingParent = {
            param($item)
            if ($null -eq $item -or $null -eq $item.PSObject.Properties['parent'] -or $null -eq $item.parent) { return }
            if ($null -eq $item.parent.PSObject.Properties['number']) { return }
            $pn = 0
            if (-not [int]::TryParse([string]$item.parent.number, [ref]$pn) -or $pn -lt 1) { return }
            if ($knownNumbers.ContainsKey($pn) -or $closureNumbers.ContainsKey($pn) -or $isPending.ContainsKey($pn)) { return }
            $isPending[$pn] = $true
            [void]$pendingParents.Add($pn)
        }
        foreach ($it in @($issues)) { & $enqueueMissingParent $it }
        $closureDepth = 0
        while ($pendingParents.Count -gt 0 -and $closureDepth -lt 12) {
            $closureDepth++
            $batch = @($pendingParents)
            $pendingParents.Clear()
            foreach ($pn in $batch) {
                $isPending.Remove($pn)
                if ($knownNumbers.ContainsKey($pn) -or $closureNumbers.ContainsKey($pn)) { continue }
                $parentIssue = $null
                if ($fromJsonMode) {
                    if ($fixtureByNumber.ContainsKey($pn)) { $parentIssue = $fixtureByNumber[$pn] }
                }
                else {
                    $viewOut = @()
                    $viewOk = $true
                    try { $viewOut = & gh issue view "$pn" --repo $repoName --json $jsonFieldList 2>&1 }
                    catch { $viewOk = $false; $warnings.Add("ancestor #$pn could not be fetched: $($_.Exception.Message)") }
                    if ($viewOk -and $LASTEXITCODE -ne 0) {
                        $viewOk = $false
                        $warnings.Add("ancestor #$pn could not be fetched: $(Get-SanitizedText ((($viewOut | Out-String).Trim())))")
                    }
                    if ($viewOk) {
                        try { $parentIssue = (($viewOut | Out-String)) | ConvertFrom-Json }
                        catch { $parentIssue = $null }
                    }
                }
                if ($null -eq $parentIssue) { continue }
                $closureNum = 0
                if (-not [int]::TryParse([string]$parentIssue.number, [ref]$closureNum)) { continue }
                $closureNumbers[$closureNum] = $true
                [void]$closureIssues.Add($parentIssue)
                & $enqueueMissingParent $parentIssue
            }
        }

        # --- 7. Exact count (GraphQL ISSUE_ADVANCED, critique c.3) --------------------
        # Only when issueQuery is set - knob-only membership keeps the fetched floor
        # (documented decision in the header); a plain sync stays list + the 7b
        # status search, with no count call.

        $exactCount = $null
        if ($hasIssueQuery) {
            if ($fromJsonMode) {
                if ($null -ne $fixture -and $null -ne $fixture.PSObject.Properties['exactCount'] -and $null -ne $fixture.exactCount) {
                    $parsedCount = 0L
                    if ([long]::TryParse([string]$fixture.exactCount, [ref]$parsedCount)) {
                        $exactCount = $parsedCount
                    }
                    else {
                        $warnings.Add("fixture exactCount '$($fixture.exactCount)' is not a number - using fetched floor")
                    }
                }
                else {
                    $warnings.Add('exact count unavailable (fixture.exactCount absent) - using fetched floor')
                }
            }
            else {
                $countQuery = "( $($composed.Query) ) repo:$repoName type:issue"
                $gqDoc = 'query($q:String!){search(query:$q,type:ISSUE_ADVANCED){issueCount}}'
                $countOut = @()
                $countRan = $true
                try {
                    $countOut = & gh api graphql -f "query=$gqDoc" -f "q=$countQuery" --jq '.data.search.issueCount' 2>&1
                }
                catch {
                    $countRan = $false
                    $countOut = @($_.Exception.Message)
                }
                $parsedCount = 0L
                if ($countRan -and $LASTEXITCODE -eq 0 -and [long]::TryParse((($countOut | Out-String).Trim()), [ref]$parsedCount)) {
                    $exactCount = $parsedCount
                }
                else {
                    $detail = Get-SanitizedText ((($countOut | Out-String).Trim()))
                    $warnings.Add("exact count call failed - using fetched floor ($detail)")
                }
            }
        }

        # --- 7b. Native status (Issue.status via a supplemental GraphQL search) ------
        # The shared contract's canonical source (references/issue-field-contract.md).
        # `gh issue list --json` cannot carry Issue.status, so a paginated search
        # over the SAME membership (same wrap as the count query) supplies it,
        # keyed by issue number. Offline fixtures may carry it per issue (the
        # PlanningStatus shape); absence there is normal - the state/label
        # approximation below applies. Any network failure warns and falls back,
        # so a partial map degrades to the documented approximation, never to a
        # false green or a hard stop.

        $nativeStatusByNumber = @{}
        if ($fromJsonMode) {
            foreach ($issue in $issues) {
                if ($null -eq $issue) { continue }
                if ($null -eq $issue.PSObject.Properties['status'] -or $null -eq $issue.status) { continue }
                $statusNumber = 0
                if (-not [int]::TryParse([string]$issue.number, [ref]$statusNumber)) { continue }
                $nativeToken = ConvertTo-IssueStatusToken -Status $issue.status
                if ($null -ne $nativeToken) { $nativeStatusByNumber[$statusNumber] = $nativeToken }
            }
        }
        elseif ($issues.Count -gt 0) {
            $statusQuery = "( $($composed.Query) ) repo:$repoName type:issue"
            $statusGq = 'query($q:String!,$c:String){search(query:$q,type:ISSUE_ADVANCED,first:100,after:$c){pageInfo{hasNextPage endCursor}nodes{... on Issue{number status{name category{key name state stateReason}}}}}}'
            $wantedNumbers = @{}
            foreach ($issue in $issues) {
                if ($null -eq $issue) { continue }
                $statusNumber = 0
                if ([int]::TryParse([string]$issue.number, [ref]$statusNumber)) { $wantedNumbers[$statusNumber] = $true }
            }
            $cursor = ''
            $statusPages = 0
            $statusFetchOk = $true
            $statusFetchDetail = ''
            while ($statusFetchOk -and $statusPages -lt 10) {
                $statusPages++
                $statusOut = @()
                try {
                    if ([string]::IsNullOrWhiteSpace($cursor)) {
                        $statusOut = & gh api graphql -f "query=$statusGq" -f "q=$statusQuery" --jq '.data.search' 2>&1
                    }
                    else {
                        $statusOut = & gh api graphql -f "query=$statusGq" -f "q=$statusQuery" -f "c=$cursor" --jq '.data.search' 2>&1
                    }
                }
                catch {
                    $statusFetchOk = $false
                    $statusFetchDetail = $_.Exception.Message
                }
                if ($statusFetchOk -and $LASTEXITCODE -ne 0) {
                    $statusFetchOk = $false
                    $statusFetchDetail = Get-SanitizedText ((($statusOut | Out-String).Trim()))
                }
                if (-not $statusFetchOk) { break }
                $statusPage = $null
                try {
                    $statusPage = ConvertFrom-Json -InputObject (($statusOut | Out-String))
                }
                catch {
                    $statusFetchOk = $false
                    $statusFetchDetail = $_.Exception.Message
                    break
                }
                if ($null -ne $statusPage -and $null -ne $statusPage.nodes) {
                    foreach ($node in @($statusPage.nodes)) {
                        if ($null -eq $node) { continue }
                        $statusNumber = 0
                        if (-not [int]::TryParse([string]$node.number, [ref]$statusNumber)) { continue }
                        if ($null -eq $node.status) { continue }
                        $nativeToken = ConvertTo-IssueStatusToken -Status $node.status
                        if ($null -ne $nativeToken) { $nativeStatusByNumber[$statusNumber] = $nativeToken }
                    }
                }
                # Stop as soon as every fetched issue has a mapped status -
                # ordering differs between the list and the search, so coverage
                # (not page count) is the loop's exit.
                $haveAll = $true
                foreach ($wanted in $wantedNumbers.Keys) {
                    if (-not $nativeStatusByNumber.ContainsKey($wanted)) { $haveAll = $false; break }
                }
                if ($haveAll) { break }
                $hasNext = $false
                if ($null -ne $statusPage -and $null -ne $statusPage.pageInfo -and
                    $null -ne $statusPage.pageInfo.PSObject.Properties['hasNextPage']) {
                    $hasNext = [bool]$statusPage.pageInfo.hasNextPage
                    if ($hasNext -and $null -ne $statusPage.pageInfo.endCursor) {
                        $cursor = [string]$statusPage.pageInfo.endCursor
                    }
                }
                if (-not $hasNext -or [string]::IsNullOrWhiteSpace($cursor)) { break }
            }
            if (-not $statusFetchOk) {
                $warnings.Add("native status fetch failed - approximating statuses from state/labels ($statusFetchDetail)")
            }
        }
        # Coverage: fetched issues with no mappable native status (an unmapped
        # name, a missing node, a short fetch window) fall back below - reported
        # once, never per row. Fixture mode stays silent by design: absence is
        # the documented offline default, not a gap.
        $unmappedCount = 0
        foreach ($issue in $issues) {
            if ($null -eq $issue) { continue }
            $statusNumber = 0
            if (-not [int]::TryParse([string]$issue.number, [ref]$statusNumber)) { continue }
            if (-not $nativeStatusByNumber.ContainsKey($statusNumber)) { $unmappedCount++ }
        }
        if ($unmappedCount -gt 0 -and -not $fromJsonMode) {
            $warnings.Add("$unmappedCount of $fetched fetched issue(s) had no mappable native status - approximated from state/labels")
        }

        # --- 8. Map rows (sketch 1.5 steps 3-4) --------------------------------------

        $mappedRows = [System.Collections.Generic.List[object]]::new()
        $childCounts = @{}
        $fetchIndex = -1
        foreach ($issue in (@($issues) + @($closureIssues))) {
            $fetchIndex++
            if ($null -eq $issue) { continue }
            $number = 0
            if (-not [int]::TryParse([string]$issue.number, [ref]$number) -or $number -lt 1) {
                $warnings.Add('a fetched issue without a usable number was skipped')
                continue
            }
            $isClosureRow = $closureNumbers.ContainsKey($number)
            $id = '{0:D4}' -f $number
            $title = Get-SanitizedText ([string]$issue.title)

            # Labels: sanitized names; prefixes matched case-insensitively (labels
            # are data, not gh search qualifiers).
            $hasRetiredThemeLabel = $false
            $labelNames = [System.Collections.Generic.List[string]]::new()
            if ($null -ne $issue.labels) {
                foreach ($label in @($issue.labels)) {
                    $labelText = $null
                    if ($label -is [string]) { $labelText = $label }
                    elseif ($null -ne $label -and $null -ne $label.PSObject.Properties['name']) { $labelText = [string]$label.name }
                    if (-not [string]::IsNullOrEmpty($labelText)) { [void]$labelNames.Add((Get-SanitizedText $labelText)) }
                }
            }
            foreach ($lname in $labelNames) {
                if ($lname -like 'parent:*') {
                    $warnings.Add("issue #${id}: label '$lname' is unsupported (native gh sub-issues only) - ignored")
                }
                elseif ($lname -like 'theme' -or $lname -like 'theme:*') {
                    $hasRetiredThemeLabel = $true
                    $themeLabelErrors.Add("issue #${id}: label '$lname' is the retired grouping model - a theme is the 'theme' ISSUE TYPE on an issue whose children are native sub-issues (references/ADR-0001); remove the label and set the type")
                }
            }

            # Status (shared contract, references/issue-field-contract.md):
            # precedence = status: label (open issues only - explicit intent) >
            # native Issue.status (canonical source, fetched in 7b) >
            # state/stateReason approximation (completed/unknown -> done,
            # not_planned -> not-planned, duplicate -> duplicate; open defaults
            # to todo). A native token must agree with the issue's state (open
            # -> live, closed -> settled) or it is discarded with a warning.
            $state = ([string]$issue.state)
            $status = $null
            $nativeStatus = $null
            if ($nativeStatusByNumber.ContainsKey($number)) { $nativeStatus = $nativeStatusByNumber[$number] }
            if ($state -ieq 'OPEN') {
                $status = 'todo'
                $labelStatus = $null
                $statusLabels = @($labelNames | Where-Object { $_ -like 'status:*' })
                if ($statusLabels.Count -gt 0) {
                    $sortedStatus = [string[]]$statusLabels
                    [Array]::Sort($sortedStatus, [System.StringComparer]::Ordinal)
                    $firstStatus = $sortedStatus[0]
                    $statusValue = ($firstStatus.Substring($firstStatus.IndexOf(':') + 1)).ToLowerInvariant()
                    if ($issueValidStatus -contains $statusValue) {
                        $labelStatus = $statusValue
                    }
                    else {
                        $warnings.Add("issue #${id}: status label '$firstStatus' is not one of $($issueValidStatus -join '/') - ignored")
                    }
                }
                if ($null -ne $labelStatus) {
                    $status = $labelStatus
                }
                elseif ($null -ne $nativeStatus) {
                    if ($issueLiveStatus -contains $nativeStatus) {
                        $status = $nativeStatus
                    }
                    else {
                        $warnings.Add("issue #${id}: native status '$nativeStatus' disagrees with state OPEN - approximated from state")
                    }
                }
            }
            elseif ($state -ieq 'CLOSED') {
                if ($null -ne $nativeStatus -and $issueSettledStatus -contains $nativeStatus) {
                    $status = $nativeStatus
                }
                else {
                    if ($null -ne $nativeStatus) {
                        $warnings.Add("issue #${id}: native status '$nativeStatus' disagrees with state CLOSED - approximated from stateReason")
                    }
                    $stateReason = ''
                    if ($null -ne $issue.PSObject.Properties['stateReason'] -and $null -ne $issue.stateReason) {
                        $stateReason = ([string]$issue.stateReason).ToLowerInvariant()
                    }
                    if ($stateReason -eq 'not_planned') { $status = 'not-planned' }
                    elseif ($stateReason -eq 'duplicate') { $status = 'duplicate' }
                    else { $status = 'done' }
                }
            }
            else {
                $warnings.Add("issue #${id}: unknown state '$state' - treated as todo")
                $status = 'todo'
            }

            # Priority labels priority:P0..P3 (ordinal-first among matches), else none.
            $priority = 'none'
            $priorityRank = $null
            $priorityLabels = @($labelNames | Where-Object { $_ -like 'priority:*' })
            if ($priorityLabels.Count -gt 0) {
                $sortedPriority = [string[]]$priorityLabels
                [Array]::Sort($sortedPriority, [System.StringComparer]::Ordinal)
                $firstPriority = $sortedPriority[0]
                $priorityValue = ($firstPriority.Substring($firstPriority.IndexOf(':') + 1)).ToUpperInvariant()
                if ($priorityValue -in @('P0', 'P1', 'P2', 'P3')) {
                    $priority = $priorityValue
                    $priorityRank = Get-PriorityRank -Priority $priority
                }
                else {
                    $warnings.Add("issue #${id}: priority label '$firstPriority' is not P0..P3 - treated as unlabeled")
                }
            }

            # Issue type (GitHub's native single-select field, NOT a label). A theme IS
            # an issue (references/ADR-0001), so this is now load-bearing rather than advisory:
            # it decides theme roots, and a value outside the configured vocabulary is
            # still only a warning because the tree must render a repo that has not
            # adopted a type yet.
            $nativeType = ''
            if ($null -ne $issue.PSObject.Properties['issueType'] -and $null -ne $issue.issueType) {
                $typeName = ''
                if ($null -ne $issue.issueType.PSObject.Properties['name']) { $typeName = [string]$issue.issueType.name }
                elseif ($issue.issueType -is [string]) { $typeName = [string]$issue.issueType }
                if (-not [string]::IsNullOrWhiteSpace($typeName)) {
                    $nativeType = (Get-SanitizedText $typeName).ToLowerInvariant()
                    if ($nativeType -notmatch '^[a-z0-9][a-z0-9-]{0,31}$') {
                        $warnings.Add("issue #${id}: issue type '$typeName' is not a kebab-case name - ignored")
                        $nativeType = ''
                    }
                }
            }
            if ($nativeType -ne '' -and $taxonomyTypes.Count -gt 0 -and $taxonomyTypes -notcontains $nativeType) {
                $warnings.Add("issue #${id}: issue type '$nativeType' is outside the configured issueTypes ($($taxonomyTypes -join ', ')) - add it to .issues/issue-tracker.json or retype the issue")
            }

            # Hierarchy: native gh sub-issues ONLY (decision 3). parent:<NNNN> labels
            # warn above and are ignored here.
            $parentNumber = $null
            if ($null -ne $issue.parent -and $null -ne $issue.parent.PSObject.Properties['number']) {
                $pn = 0
                if ([int]::TryParse([string]$issue.parent.number, [ref]$pn) -and $pn -ge 1) {
                    if ($pn -eq $number) {
                        $warnings.Add("issue #${id}: native parent points at itself - ignored")
                    }
                    else {
                        $parentNumber = $pn
                    }
                }
            }
            $parentHint = '-'
            if ($null -ne $parentNumber) { $parentHint = '{0:D4}' -f $parentNumber }

            # subIssues shape guard (F.0.2: serialized shape was unverified) + the
            # summary total kept for the shortfall cross-check below.
            $subTotal = $null
            if ($null -ne $issue.subIssuesSummary -and $null -ne $issue.subIssuesSummary.PSObject.Properties['total']) {
                $st = 0
                if ([int]::TryParse([string]$issue.subIssuesSummary.total, [ref]$st)) { $subTotal = $st }
            }
            $subNodes = $null
            if ($null -ne $issue.subIssues) {
                if ($issue.subIssues -is [System.Array]) { $subNodes = @($issue.subIssues) }
                elseif ($null -ne $issue.subIssues.PSObject.Properties['nodes'] -and $null -ne $issue.subIssues.nodes) {
                    $subNodes = @($issue.subIssues.nodes)
                }
            }
            if ($null -ne $subNodes -and $subNodes.Count -gt 0) {
                $badNodes = @($subNodes | Where-Object { $null -eq $_ -or $null -eq $_.PSObject.Properties['number'] })
                if ($badNodes.Count -gt 0) {
                    $warnings.Add("issue #${id}: sub-issue node without a 'number' field (gh shape drift) - child link ignored")
                }
            }

            if ($null -ne $parentNumber) {
                if (-not $childCounts.ContainsKey($parentNumber)) { $childCounts[$parentNumber] = 0 }
                $childCounts[$parentNumber]++
            }

            $milestoneTitle = ''
            if ($null -ne $issue.milestone -and $null -ne $issue.milestone.PSObject.Properties['title'] -and
                -not [string]::IsNullOrWhiteSpace([string]$issue.milestone.title)) {
                $milestoneTitle = (Get-SanitizedText -Value ([string]$issue.milestone.title)).Trim()
            }

            $row = [PSCustomObject]@{
                Number         = $number
                Id             = $id
                FetchIndex     = $fetchIndex
                Title          = $title
                NativeType     = $nativeType
                Milestone      = $milestoneTitle
                RetiredThemeLabel = $hasRetiredThemeLabel
                Status         = $status
                Priority       = $priority
                PriorityRank   = $priorityRank
                ThemeId        = ''
                ThemeTitle     = ''
                ParentNumber   = $parentNumber
                ParentHint     = $parentHint
                SubIssueTotal  = $subTotal
                IsClosedStatus = ($issueSettledStatus -contains $status)
                IsClosure      = $isClosureRow
                IsRoot         = $true
                NestParentId   = $null
            }
            [void]$mappedRows.Add($row)
        }

        # Sub-issue shortfall cross-check (F.0.2): declared total vs the children we
        # actually fetched - pagination or the fetch cap can drop some. Closure
        # ancestors are context, not members of this snapshot - never counted.
        foreach ($row in $mappedRows) {
            if ($row.IsClosure) { continue }
            if ($null -ne $row.SubIssueTotal -and $row.SubIssueTotal -gt 0) {
                $have = 0
                if ($childCounts.ContainsKey($row.Number)) { $have = $childCounts[$row.Number] }
                if ($row.SubIssueTotal -gt $have) {
                    $warnings.Add("issue #$($row.Id): subIssuesSummary.total=$($row.SubIssueTotal) but only $have child issue(s) in the fetched set (sub-issue pagination or fetch cap)")
                }
            }
        }

        # --- 9. Theme resolution (references/ADR-0001, 0002, 0003) -------------------------
        #
        # A theme IS an issue, so membership is resolved from the native sub-issue
        # chain: walk a row's ancestors until one has the theme type. Three outcomes
        # are refusals, not guesses (ADR 0003):
        #   - a theme issue with no theme ancestor is a section root;
        #   - a theme whose parent chain contains another theme is nested -> FAIL;
        #   - a non-theme row whose chain never reaches a theme is an orphan -> FAIL;
        #   - a row whose parent was not fetched (lookback/query/cap) -> FAIL, naming
        #     the missing parent, because a silently relocated workstream is worse than
        #     no tree.
        # The section id is the theme issue's number (ADR 0002), zero-padded for
        # display only; ordering sorts numerically so a five-digit id cannot sort
        # before a four-digit one.
        $byNumber = @{}
        foreach ($r in $mappedRows) { $byNumber[$r.Number] = $r }
        $themeRows = @($mappedRows | Where-Object { Test-IssueThemeType -Type $_.NativeType })

        function Get-ThemeAncestor {
            param($Row, [hashtable]$Index, [System.Collections.Generic.List[string]]$Path)
            $seen = @{}
            $cursor = $Row
            while ($null -ne $cursor) {
                if ($seen.ContainsKey($cursor.Number)) {
                    [void]$Path.Add('cycle')
                    return $null
                }
                $seen[$cursor.Number] = $true
                if ($null -eq $cursor.ParentNumber) { return $null }
                if (-not $Index.ContainsKey($cursor.ParentNumber)) {
                    [void]$Path.Add("$($cursor.ParentNumber)")
                    return $null
                }
                $parent = $Index[$cursor.ParentNumber]
                if ($parent -ne $Row -and (Test-IssueThemeType -Type $parent.NativeType)) { return $parent }
                $cursor = $parent
            }
            return $null
        }

        # Issues that belong to no workstream (a legacy root issue, or a child of
        # an untyped grouping) are NOT guessed into a real theme and no longer fail
        # the snapshot: they collect in this explicit, clearly-labelled section so
        # a snapshot scoped to one milestone (or to older work that predates the
        # Theme model) still renders every issue it fetched.
        $unthemedSectionId = 'no-theme'
        $unthemedSectionTitle = 'Issues without a theme'
        $unthemedCount = 0

        $themeFailures = [System.Collections.Generic.List[string]]::new()
        foreach ($r in $mappedRows) {
            $path = [System.Collections.Generic.List[string]]::new()
            $theme = Get-ThemeAncestor -Row $r -Index $byNumber -Path $path
            if (Test-IssueThemeType -Type $r.NativeType) {
                if ($null -ne $theme) {
                    $themeFailures.Add("issue #$($r.Id) is a theme nested under theme #$($theme.Id) - hierarchy is one level (references/ADR-0003)")
                    continue
                }
                $r.ThemeId = $r.Id
                $r.ThemeTitle = $r.Title
                continue
            }
            if ($null -ne $theme) {
                $r.ThemeId = $theme.Id
                $r.ThemeTitle = $theme.Title
                continue
            }
            if ($path.Count -gt 0) {
                $missing = $path[0]
                if ($missing -eq 'cycle') {
                    $themeFailures.Add("issue #$($r.Id): parent chain contains a cycle - no theme resolved")
                }
                else {
                    $themeFailures.Add("issue #$($r.Id): parent #$missing was not fetched (lookback, issueQuery, or the cap excluded it) - widen the window or name the parent (references/ADR-0003)")
                }
                continue
            }
            $r.ThemeId = $unthemedSectionId
            $r.ThemeTitle = $unthemedSectionTitle
            if (-not $r.IsClosure) { $unthemedCount++ }
        }
        if ($unthemedCount -gt 0) {
            $warnings.Add("$unthemedCount fetched issue(s) resolve to no theme - collected in the '$unthemedSectionId' section")
        }
        if ($themeLabelErrors.Count -gt 0 -or $themeFailures.Count -gt 0) {
            # The label errors print first: they name the migration fix, while the
            # relation errors below are the symptom of the same cause.
            foreach ($failure in $themeLabelErrors) { "sync-github-tree: $failure" }
            foreach ($failure in $themeFailures) { "sync-github-tree: $failure" }
            $errorCount = $themeLabelErrors.Count + $themeFailures.Count
            "sync-github-tree: FAILED - $errorCount theme error(s); no tree written"
            exit 1
        }

        # --- 11. treeMinPriority floor (post-fetch client filter) ---------------------

        # Closure ancestors are context (a theme header, an ancestor link), never
        # rows of this snapshot: each tree stays bound to its own query.
        $rows = @($mappedRows | Where-Object { -not $_.IsClosure })
        if (-not [string]::IsNullOrWhiteSpace($treeMinPriority)) {
            $floorRank = Get-PriorityRank -Priority $treeMinPriority
            $rows = @($rows | Where-Object { $null -ne $_.PriorityRank -and $_.PriorityRank -le $floorRank })
            $droppedByFloor = @($mappedRows | Where-Object { -not $_.IsClosure }).Count - $rows.Count
            if ($droppedByFloor -gt 0) {
                $warnings.Add("treeMinPriority $treeMinPriority dropped $droppedByFloor fetched issue(s)")
            }
        }

        # --- 12. Sections (native parent chain; references/ADR-0001) --------------------

        $emittedRowNumbers = @{}
        foreach ($r in $rows) { $emittedRowNumbers[$r.Number] = $true }
        $childGroups = @{}
        $parentTypeErrors = [System.Collections.Generic.List[string]]::new()
        foreach ($r in $rows) {
            $r.IsRoot = $true
            $r.NestParentId = $null
            $parentRow = $null
            if ($null -ne $r.ParentNumber -and $emittedRowNumbers.ContainsKey($r.ParentNumber)) {
                $parentRow = $byNumber[$r.ParentNumber]
            }
            if ($null -ne $parentRow) {
                # A child may not repeat its parent's type (references/issue-field-contract.md):
                # type-agnostic, an untyped side exempt. Collected here and refused below,
                # before any tree file is written - a theme-under-theme is already refused,
                # more specifically, by theme resolution.
                if (Test-IssueChildParentTypeConflict -ChildType $r.NativeType -ParentType $parentRow.NativeType) {
                    $parentTypeErrors.Add("issue #$($r.Id) (type '$($r.NativeType)') is a child of #$($parentRow.Id) (same type) - $issueParentTypeError")
                }
                # Open children of closed ancestors become roots so they land in the
                # section's open region and survive the cap (F.4.1). Cross-theme
                # children can no longer occur: theme resolution already failed the run
                # on any parent chain that crosses themes (references/ADR-0003).
                $stateConflict = ((-not $r.IsClosedStatus) -and $parentRow.IsClosedStatus)
                if ($stateConflict) {
                    $warnings.Add("issue #$($r.Id) is open under closed parent #$($parentRow.Id) - promoted to its section's open region")
                    continue
                }
                # A theme is the section header, not a row: its direct children are the
                # section's root rows, in the same shape local markdown emits.
                if (Test-IssueThemeType -Type $parentRow.NativeType) { continue }
                $r.IsRoot = $false
                $r.NestParentId = $parentRow.Id
            }
        }
        foreach ($r in $rows) {
            if (-not $r.IsRoot) {
                if (-not $childGroups.ContainsKey($r.NestParentId)) {
                    $childGroups[$r.NestParentId] = [System.Collections.Generic.List[object]]::new()
                }
                [void]$childGroups[$r.NestParentId].Add($r)
            }
        }
        $sectionMap = @{}
        foreach ($r in $rows) {
            # The theme issue is the section header, not a row (same split as local
            # markdown): a theme's own record supplies the header, and only its
            # descendants become the members that render as rows.
            if (Test-IssueThemeType -Type $r.NativeType) { continue }
            if (-not $sectionMap.ContainsKey($r.ThemeId)) {
                $sectionMap[$r.ThemeId] = [System.Collections.Generic.List[object]]::new()
            }
            [void]$sectionMap[$r.ThemeId].Add($r)
        }
        $themeBySection = @{}
        foreach ($t in $themeRows) { $themeBySection[$t.Id] = $t }

        # A child repeating its parent's type is refused before anything is written
        # (references/issue-field-contract.md): every conflicting pair was collected
        # in the section loop above, and each names both issues and the shared type.
        if ($parentTypeErrors.Count -gt 0) {
            foreach ($parentTypeError in $parentTypeErrors) { "sync-github-tree: $parentTypeError" }
            "sync-github-tree: FAILED - $($parentTypeErrors.Count) parent/child type error(s); no tree written"
            exit 1
        }

        # A theme must carry work, or it is clutter to archive (same rule as local
        # markdown). Checked against the fetched set, so an empty section can never
        # be emitted silently.
        $childlessThemes = @($themeRows | Where-Object { -not $sectionMap.ContainsKey($_.Id) })
        if ($childlessThemes.Count -gt 0) {
            foreach ($t in $childlessThemes) {
                "sync-github-tree: theme #$($t.Id) has no child issue in the fetched set - a theme must group work (archive it, or it is excluded by the query/cap)"
            }
            "sync-github-tree: FAILED - $($childlessThemes.Count) theme(s) without children; no tree written"
            exit 1
        }

        # --- 13. Ordering + cap (sketch 1.5 step 5c) ---------------------------------

        # Section ids are issue numbers (references/ADR-0002), so sort numerically when
        # every id is all digits: sorting the padded text would put 10000 before 9999.
        $sectionIds = [string[]]@($sectionMap.Keys)
        if ($sectionIds.Count -gt 1) {
            $allNumeric = -not ($sectionIds | Where-Object { $_ -notmatch '^\d+$' })
            if ($allNumeric) {
                $sectionIds = [string[]]@($sectionIds | Sort-Object { [long]$_ })
            }
            else {
                [Array]::Sort($sectionIds, [System.StringComparer]::Ordinal)
            }
        }
        $remaining = $treeMaxIssues
        $emittedSections = [System.Collections.Generic.List[object]]::new()
        $shownRows = [System.Collections.Generic.List[object]]::new()
        foreach ($sid in $sectionIds) {
            if ($remaining -le 0) { break }
            $members = $sectionMap[$sid]
            $openRoots = @(Sort-GithubRows -Rows @($members | Where-Object { $_.IsRoot -and -not $_.IsClosedStatus }))
            $closedRoots = @(Sort-GithubRows -Rows @($members | Where-Object { $_.IsRoot -and $_.IsClosedStatus }))
            $flat = [System.Collections.Generic.List[object]]::new()
            $seen = @{}
            foreach ($root in $openRoots) { Add-GithubSubtreeRows -Row $root -Depth 0 -ChildrenMap $childGroups -Flat $flat -Seen $seen }
            foreach ($root in $closedRoots) { Add-GithubSubtreeRows -Row $root -Depth 0 -ChildrenMap $childGroups -Flat $flat -Seen $seen }
            if ($flat.Count -lt $members.Count) {
                $warnings.Add("section '$sid': $($members.Count - $flat.Count) row(s) unreachable via the native parent chain (cycle) - dropped")
            }
            if ($flat.Count -eq 0) { continue }
            $take = $flat.Count
            if ($take -gt $remaining) { $take = $remaining }

            # Section header fields come from the theme issue itself (it IS the
            # workstream record); status/title fall back to the members only when the
            # header is absent, which can happen when the cap excluded the theme.
            $header = $null
            if ($themeBySection.ContainsKey($sid)) { $header = $themeBySection[$sid] }
            $bestRank = $null
            foreach ($m in @($members + @($header) | Where-Object { $null -ne $_ })) {
                if ($null -ne $m.PriorityRank -and ($null -eq $bestRank -or $m.PriorityRank -lt $bestRank)) { $bestRank = $m.PriorityRank }
            }
            $secPriority = 'none'
            if ($null -ne $bestRank) { $secPriority = "P$bestRank" }
            $secStatus = 'dropped'
            if (@(@($members) + @($header) | Where-Object { $null -ne $_ -and -not $_.IsClosedStatus }).Count -gt 0) { $secStatus = 'open' }
            elseif (@(@($members) + @($header) | Where-Object { $null -ne $_ -and $_.Status -eq 'done' }).Count -gt 0) { $secStatus = 'done' }
            else {
                # All closed without completing: name the settled token actually
                # present (deterministic order), defaulting to the coarse
                # 'dropped' the grammar has always used here.
                foreach ($settledToken in @('not-planned', 'duplicate')) {
                    if (@(@($members) + @($header) | Where-Object { $null -ne $_ -and $_.Status -eq $settledToken }).Count -gt 0) {
                        $secStatus = $settledToken
                        break
                    }
                }
            }
            $secTitle = ''
            if ($null -ne $header) { $secTitle = $header.Title }
            if ([string]::IsNullOrEmpty($secTitle)) {
                $secTitle = Get-OrdinalFirst -Values @($members | ForEach-Object { $_.ThemeTitle })
            }
            if ([string]::IsNullOrEmpty($secTitle)) { $secTitle = $sid }

            $secLines = [System.Collections.Generic.List[string]]::new()
            [void]$secLines.Add("## THEME|$sid|$secPriority|$secStatus|$secTitle")
            $secRows = [System.Collections.Generic.List[object]]::new()
            for ($i = 0; $i -lt $take; $i++) {
                $entry = $flat[$i]
                $row = $entry.Row
                $parentField = $row.ParentHint
                if (-not $row.IsRoot) { $parentField = $row.NestParentId }
                $indent = ' ' * (3 * [int]$entry.Depth)
                [void]$secLines.Add("$indent- $($row.Id)|$($row.ThemeId)|$parentField|$($row.Priority)|$($row.Status)|$($row.Title)")
                [void]$secRows.Add($row)
                [void]$shownRows.Add($row)
                $remaining--
            }
            [void]$emittedSections.Add(@{ Id = $sid; Lines = $secLines; Rows = $secRows })
        }
        if ($sectionMap.Count -eq 0) {
            # Renderer hard-requires >= 1 THEME section: an empty fetch still emits
            # the single fallback bucket with zero rows so the artifact stays valid.
            $fbId = "$repoName issues"
            $secLines = [System.Collections.Generic.List[string]]::new()
            [void]$secLines.Add("## THEME|$fbId|none|open|$fbId")
            [void]$emittedSections.Add(@{ Id = $fbId; Lines = $secLines; Rows = ([System.Collections.Generic.List[object]]::new()) })
        }
        $shownCount = $shownRows.Count

        # --- 12. NEXT (highest-priority actionable shown row) ------------------------

        $candidates = [System.Collections.Generic.List[object]]::new()
        for ($si = 0; $si -lt $emittedSections.Count; $si++) {
            foreach ($row in $emittedSections[$si].Rows) {
                # Actionable = ready to start or underway (todo/in-progress, plus
                # the legacy alias open) - mirrors issue-tree.ps1's NEXT rule.
                if (@('todo', 'in-progress', 'open') -notcontains $row.Status) { continue }
                $flag = 0
                $rank = 4
                if ($null -ne $row.PriorityRank) { $rank = $row.PriorityRank } else { $flag = 1 }
                [void]$candidates.Add([PSCustomObject]@{ Row = $row; Flag = $flag; Rank = $rank; SecIdx = $si })
            }
        }
        $nextRow = $null
        if ($candidates.Count -gt 0) {
            $nextKeys = @(
                @{ Expression = { $_.Flag } }
                @{ Expression = { $_.Rank } }
                @{ Expression = { $_.SecIdx } }
                @{ Expression = { $_.Row.Number } }
            )
            $best = @($candidates | Sort-Object -Property $nextKeys)[0]
            $nextRow = $best.Row
        }

        # --- 13. SUMMARY totals ------------------------------------------------------

        $pCounts = @{ 'P0' = 0; 'P1' = 0; 'P2' = 0; 'P3' = 0 }
        $blocked = 0
        foreach ($row in $shownRows) {
            if ($pCounts.ContainsKey($row.Priority)) { $pCounts[$row.Priority]++ }
            if ($row.Status -eq 'blocked') { $blocked++ }
        }
        $total = $fetched
        $countNote = 'floor'
        if ($null -ne $exactCount) {
            if ($exactCount -ge $shownCount) {
                $total = $exactCount
                $countNote = 'exact'
            }
            else {
                $warnings.Add("exact count $exactCount is below the shown row count $shownCount - using the fetched floor")
            }
        }
        # Post-filter truncation rule (F.1.3): the cap bound AND the fetch probe hit
        # its limit - a client-side filter dropping rows alone is not truncation.
        $truncated = ($shownCount -eq $treeMaxIssues -and $fetched -eq ($treeMaxIssues + 1))

        # --- 14. Emit tree.md (grammar per issue-tree.ps1 -Inventory) ----------------

        $lines = [System.Collections.Generic.List[string]]::new()
        # FILTER first (before summaries): single-line payload, grammar-optional -
        # render-issue-tree.ps1 maps it to dataJson.filter; absent -> "".
        [void]$lines.Add("FILTER|$filterPayload")
        # cap is always known; lookback rides the SUMMARY only when the knob
        # actually applied - a temporal qualifier in issueQuery (created:/updated:/
        # closed:) suppresses the append, and the lib records it in SkippedKnobs.
        # Both keys stay digits-only (grammar unchanged, additive).
        $summaryLine = "SUMMARY|themes=$($emittedSections.Count)|issues=$shownCount|total=$total|asOfEpoch=$asOf|P0=$($pCounts['P0'])|P1=$($pCounts['P1'])|P2=$($pCounts['P2'])|P3=$($pCounts['P3'])|blocked=$blocked|cap=$treeMaxIssues"
        $lookbackApplied = $true
        foreach ($knob in @($composed.SkippedKnobs)) {
            if ($knob -like 'created:>=*') { $lookbackApplied = $false }
        }
        if ($lookbackApplied) { $summaryLine = "$summaryLine|lookback=$treeLookbackDays" }
        [void]$lines.Add($summaryLine)
        # Optional metadata lines (after SUMMARY so line indexes 0=FILTER, 1=SUMMARY stay intact):
        # stable ordinal key order keeps snapshots byte-deterministic.
        $milestoneMap = [ordered]@{}
        $typeMap = [ordered]@{}
        $metaRows = [System.Collections.Generic.List[object]]::new()
        foreach ($r in @($themeRows)) { [void]$metaRows.Add($r) }
        foreach ($r in @($shownRows)) { [void]$metaRows.Add($r) }
        foreach ($mr in ($metaRows | Sort-Object -Property @{ Expression = { $_.Id } } -Unique)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$mr.Milestone)) {
                $milestoneMap[$mr.Id] = [string]$mr.Milestone
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$mr.NativeType)) {
                $typeMap[$mr.Id] = [string]$mr.NativeType
            }
        }
        if ($milestoneMap.Count -gt 0) {
            [void]$lines.Add('MILESTONES|' + ($milestoneMap | ConvertTo-Json -Compress))
        }
        if ($typeMap.Count -gt 0) {
            [void]$lines.Add('TYPES|' + ($typeMap | ConvertTo-Json -Compress))
        }
        [void]$lines.Add('')
        if ($null -ne $nextRow) {
            [void]$lines.Add("NEXT|$($nextRow.Id)|$($nextRow.ThemeId)|$($nextRow.Priority)|$($nextRow.Status)|$($nextRow.Title)")
            [void]$lines.Add('')
        }
        foreach ($sec in $emittedSections) {
            foreach ($secLine in $sec.Lines) { [void]$lines.Add($secLine) }
            [void]$lines.Add('')
    }
    $treeText = ($lines -join "`n") + "`n"

    $absTree = Join-Path -Path (Get-Location).Path -ChildPath $treePath
    $treeDir = Split-Path -Parent $absTree
    if (-not [string]::IsNullOrEmpty($treeDir) -and -not (Test-Path -LiteralPath $treeDir)) {
        New-Item -ItemType Directory -Path $treeDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($absTree, $treeText, [System.Text.UTF8Encoding]::new($false))



    "sync-github-tree: query: $($composed.Query)"
    if (@($composed.SkippedKnobs).Count -gt 0) {
            "sync-github-tree: skipped knobs: $(@($composed.SkippedKnobs) -join ', ')"
    }
    "sync-github-tree: fetched=$fetched shown=$shownCount truncated=$($truncated.ToString().ToLowerInvariant()) total=$total ($countNote) asOf=$asOf"
    foreach ($w in $warnings) { "sync-github-tree: warning: $w" }
    "sync-github-tree: OK ($($emittedSections.Count) themes, $shownCount issues, wrote $treeLabel)"
}
exit 0
