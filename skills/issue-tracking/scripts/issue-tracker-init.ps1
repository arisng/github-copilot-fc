<#
.SYNOPSIS
    Bootstraps .issues/issue-tracker.json - the manifest schema owned by the
    issue-tracking skill (schema: ../references/manifest-schema.md).

.DESCRIPTION
    Modes (pass exactly one):
      -Probe   scan the repo from the current directory (run from the repo root)
               and print evidence rows:
                 MANIFEST|present|<path>        (or MANIFEST|absent|<path>)
                 STORE|<dir>|<count>            repo-root dir holding NNNN-*.md files
                 REMOTE|<host>|<url>            (REMOTE|none|- when git/origin is absent)
                 PARSE|repo|owner/name|         github-style parse of the remote
                 PARSE|org|<org>|               azure-style parse of the remote
                 PARSE|project|<project>|
               Remote URLs are sanitized (userinfo such as user@ or user:token@ is
               stripped) before printing - credentials never reach the manifest.
      -Apply   validate the supplied fields against the schema and write
               .issues/issue-tracker.json; refuses to overwrite an existing
               manifest unless -Force is given (a legacy
               .github/issue-tracker.json is refused with migration
               instructions - references/migration.md). The github-only tree fields
               (treeSource, limits, issueQuery) are checked per
               references/manifest-schema.md; issueQuery runs through
               scripts/query-composition-lib.ps1 (the reject list). The
               template registry (-IssueTemplatesDir, -IssueTemplateOverride
               type=file) registers consumer issue templates that override
               the skill defaults per issue type
               (references/issue-templates.md); every registration is
               validated (the file must exist and its template must declare
               the registered type), and a -Force rewrite carries the
               persisted registration over, merging new entries into it.
               -IssueTypes <type,...> sets the issue `type` taxonomy, replacing
               the shipped defaults (task, bug, feature, theme) wholesale; a
               -Force rewrite carries a persisted list over. It must include
               `theme`: a theme IS an issue (references/ADR-0001), so a taxonomy
               without it cannot express the model, and the writer refuses such
               a list rather than injecting the value. Names are validated as
               kebab-case, unique, and at most 25 (GitHub's per-owner ceiling).
               Every configured type must resolve to a template (shipped
               default or registered override).
               -ChecklistStatuses <status,...> sets the acceptance-criteria
               scope, replacing the shipped default (every live status: draft,
               backlog, todo, in-progress, in-review, blocked, plus the legacy
               alias open); a -Force rewrite carries a persisted list over.
               Closed statuses (done, not-planned, duplicate, dropped) are
               exempt by default so a
               legacy store needs no backfill of finished work, and an entry
               that is not a known status fails rather than silently
               narrowing the rule.
               For tracker github, -Apply also verifies the owner's `Theme`
               issue type and creates (or re-enables) it when missing: issue
               types are owner-scoped, so one call serves every repo that owner
               holds, and the mutation needs a token with the admin:org or user
               scope. -IssueTypeOwner names the owner explicitly when -Repo does
               not imply it; -DryRun reports what provisioning would do without
               touching the account.

               -ActiveMilestone <name|template> declares the repo's single active
               milestone for new issues (references/filing-contract.md): a literal
               name or a date-token template ({yyyy}, {yyMM}, {yy}, {MM}, {M}) such
               as 'Milestone {yyMM}'. github only; a -Force rewrite carries the
               persisted value over. For tracker github, -Apply also wires the
               github guards via wire-guards.ps1 -Apply (filing, PR-body and
               body-format) into the repo's .github/hooks/.

    Schema ownership and the bootstrap flow (interactive vs autopilot inference)
    live in this skill's SKILL.md step 0 and references/manifest-schema.md.

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Probe
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Apply -Tracker local-markdown
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Apply -Tracker github -Repo owner/name -Force
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Apply -Tracker github -Repo owner/name -TreeFile .issues/tree.md -IssueQuery 'label:area/*' -Force
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Apply -Tracker github -Repo owner/name -ActiveMilestone 'Milestone {yyMM}'
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-tracker-init.ps1 -Apply -Tracker local-markdown -Force -IssueTemplateOverride bug=bug-report.md
#>
param(
    [switch]$Probe,
    [switch]$Apply,
    [string]$Tracker,
    [string]$IssuesDir,
    [string]$ArchiveDir,
    [string]$TreeFile,
    [string]$TreeScript,
    [string]$LintTask,
    [string]$IssueTemplatesDir,
    [string[]]$IssueTemplateOverride,
    [string[]]$IssueTypes,
    # Acceptance-criteria scope: which issue statuses must carry a written
    # criterion. Omit to keep the shipped default (every live status - see
    # $issueChecklistStatuses); a closed status may be added back in.
    [string[]]$ChecklistStatuses,
    [string]$Repo,
    [string]$Org,
    [string]$Project,
    [string]$TreeSource,
    [switch]$NoTree,
    [int]$TreeMaxIssues,
    [int]$TreeLookbackDays,
    [bool]$TreeIncludeClosed = $true,
    [string]$TreeMinPriority,
    [int]$TreeFreshnessHours,
    [string]$IssueQuery,
    # Named membership presets for the github tree view: repeat
    # name=query (references/manifest-schema.md). -DefaultQueryPreset picks
    # the preset a plain sync follows when more than one is registered.
    [string[]]$GithubQueryPreset,
    [string]$DefaultQueryPreset,
    # Single active milestone new issues are filed into (references/filing-contract.md):
    # a literal name or a date-token template ({yyyy}, {yyMM}, {yy}, {MM}, {M}),
    # e.g. 'Milestone {yyMM}'. github only; carried over on a -Force rewrite.
    [string]$ActiveMilestone,
    # Owner whose issue-type vocabulary the `theme` type is provisioned into.
    # Defaults to the owner in -Repo; issue types are owner-scoped in GitHub,
    # so one call serves every repo that owner holds.
    [string]$IssueTypeOwner,
    # Report what provisioning would do without mutating the account.
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-template-lib.ps1')
# The pre-epoch guard needs $GithubSearchSafeAnchorEpoch even when no query is
# supplied - the same library the issueQuery reject list lives in (no side
# effects on load, so eager dot-sourcing is safe).
. (Join-Path -Path $PSScriptRoot -ChildPath 'query-composition-lib.ps1')

$validTrackers = @('local-markdown', 'github', 'azure-devops')
$manifestRel = '.issues/issue-tracker.json'
$legacyManifestRel = '.github/issue-tracker.json'
$defaultTreeScript = '~/.agents/skills/issue-tracking/scripts/issue-tree.ps1'
# treeFile is no longer local-markdown-only: github accepts it too
# (manifest-schema.md); issuesDir/archiveDir stay store-only.
$storeKeys = @('issuesDir', 'archiveDir', 'issueTemplatesDir')
$repoRelativeKeys = @('issuesDir', 'archiveDir', 'treeFile', 'issueTemplatesDir')
$validTreeSources = @('local-markdown', 'github')
$githubParams = [ordered]@{
    TreeSource         = 'treeSource'
    NoTree             = '-NoTree'
    TreeMaxIssues      = 'treeMaxIssues'
    TreeLookbackDays   = 'treeLookbackDays'
    TreeIncludeClosed  = 'treeIncludeClosed'
    TreeMinPriority    = 'treeMinPriority'
    TreeFreshnessHours = 'treeFreshnessHours'
    IssueQuery         = 'issueQuery'
    ActiveMilestone    = '-ActiveMilestone'
    GithubQueryPreset  = '-GithubQueryPreset'
    DefaultQueryPreset = '-DefaultQueryPreset'
}

if ($Probe -eq $Apply) {
    "issue-tracker-init: pass exactly one of -Probe or -Apply (schema: references/manifest-schema.md in this skill)"
    exit 1
}

function Get-SanitizedUrl {
    # Strip userinfo (user@, user:token@) so credentials never reach stdout/manifest.
    param([string]$Url)
    return ($Url -replace '^(https?://)[^/@]+@', '$1')
}

# --- Issue-type provisioning (references/ADR-0001) ---------------------------------
# GitHub creates issue types through GraphQL only - the repo-scoped REST
# endpoint advertises POST but answers 404 for it (probed 2026-11-30). Types are
# owner-scoped, so the owner's node id is the input, not a repo id.

function Get-IssueTypeOwner {
    param([string]$Repo, [string]$Owner)
    if (-not [string]::IsNullOrWhiteSpace($Owner)) { return $Owner.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($Repo) -and $Repo.Contains('/')) {
        return ($Repo -split '/')[0].Trim()
    }
    return $null
}

function Invoke-GhJson {
    # Runs one gh call and returns @{ Ok; Data; Detail }. Never throws: the
    # caller decides whether a failure is fatal, so a missing CLI cannot crash
    # a locally-valid bootstrap.
    param([string[]]$GhArgs)
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        return @{ Ok = $false; Data = $null; Detail = 'gh CLI not found on PATH' }
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = @(& gh @GhArgs 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    $text = ($raw | ForEach-Object { "$_" }) -join "`n"
    if ($code -ne 0) {
        return @{ Ok = $false; Data = $null; Detail = $text.Trim() }
    }
    try { $data = $text | ConvertFrom-Json }
    catch { return @{ Ok = $false; Data = $null; Detail = "unreadable JSON: $text" } }
    return @{ Ok = $true; Data = $data; Detail = '' }
}

function Get-GithubThemeTypeState {
    # Verifies the theme issue type on the owner. Returns
    # @{ Mode = 'present'|'provision'|'unknown'; Action = 'create'|'enable';
    #    Owner; OwnerNodeId; IssueTypeId; Detail; Errors }.
    #
    # The read goes through the REPO endpoint even though types are
    # owner-scoped: `users/{owner}/issue-types` answers 404 for a personal
    # account (probed 2026-11-30) while the repo path returns the shared owner
    # list, and every repo of one owner sees the same ids. The org path remains
    # the fallback for an organisation owner.
    param([string]$Owner, [string]$Repo, [switch]$Skip)

    $state = @{ Mode = 'unknown'; Action = ''; Owner = $Owner; OwnerNodeId = ''; IssueTypeId = ''; Detail = ''; Errors = @() }
    if ([string]::IsNullOrWhiteSpace($Owner)) {
        $state.Errors = @('cannot resolve the issue-type owner - pass -Repo <owner/name> or -IssueTypeOwner <owner>')
        return $state
    }
    if ($Skip) {
        $state.Detail = 'dry run - GitHub was not queried'
        return $state
    }

    $typeResult = @{ Ok = $false; Data = $null; Detail = 'no endpoint tried' }
    if (-not [string]::IsNullOrWhiteSpace($Repo) -and $Repo.Contains('/')) {
        $typeResult = Invoke-GhJson -GhArgs @('api', "repos/$Repo/issue-types")
    }
    if (-not $typeResult.Ok) {
        $typeResult = Invoke-GhJson -GhArgs @('api', "orgs/$Owner/issue-types")
    }
    if (-not $typeResult.Ok) {
        $state.Detail = $typeResult.Detail
        return $state
    }

    $match = @($typeResult.Data | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.name) -and ([string]$_.name).Trim() -ieq $issueThemeType }) | Select-Object -First 1
    if ($null -eq $match) {
        $state.Mode = 'provision'
        $state.Action = 'create'
    }
    elseif ($match.PSObject.Properties['is_enabled'] -and -not [bool]$match.is_enabled) {
        $state.Mode = 'provision'
        $state.Action = 'enable'
        $state.IssueTypeId = [string]$match.node_id
    }
    else {
        $state.Mode = 'present'
        $state.IssueTypeId = [string]$match.node_id
    }

    if ($state.Mode -eq 'provision') {
        $ownerResult = Invoke-GhJson -GhArgs @('api', "users/$Owner")
        if (-not $ownerResult.Ok) { $ownerResult = Invoke-GhJson -GhArgs @('api', "orgs/$Owner") }
        if ($ownerResult.Ok -and $null -ne $ownerResult.Data.PSObject.Properties['node_id']) {
            $state.OwnerNodeId = [string]$ownerResult.Data.node_id
        }
        else {
            $state.Mode = 'unknown'
            $state.Detail = "resolved the owner but could not read its node id: $($ownerResult.Detail)"
        }
    }
    return $state
}

function New-GithubThemeIssueType {
    # One GraphQL mutation. Returns @{ Ok; Detail }; the caller prints the
    # literal mutation on failure so a human can run it by hand.
    param([string]$OwnerNodeId)
    $mutation = 'mutation($ownerId:ID!,$name:String!,$description:String,$color:IssueTypeColor){createIssueType(input:{ownerId:$ownerId,name:$name,isEnabled:true,description:$description,color:$color}){issueType{id,name,isEnabled}}}'
    $color = 'PURPLE'
    $result = Invoke-GhJson -GhArgs @(
        'api', 'graphql', '-f', "query=$mutation",
        '-f', "ownerId=$OwnerNodeId", '-f', "name=Theme",
        '-f', 'description=A workstream grouping child issues', '-f', "color=$color"
    )
    if (-not $result.Ok) { return @{ Ok = $false; Detail = $result.Detail } }
    $type = $result.Data.data.createIssueType.issueType
    return @{ Ok = $true; Detail = "$($type.name) $($type.id)" }
}

function Enable-GithubThemeIssueType {
    # Re-enables a disabled type rather than creating a duplicate (GitHub
    # rejects a second type with the same name).
    param([string]$IssueTypeId)
    if ([string]::IsNullOrWhiteSpace($IssueTypeId)) {
        return @{ Ok = $false; Detail = 'the existing issue type has no node id' }
    }
    $mutation = 'mutation($id:ID!){updateIssueType(input:{issueTypeId:$id,isEnabled:true}){issueType{id,name,isEnabled}}}'
    $result = Invoke-GhJson -GhArgs @('api', 'graphql', '-f', "query=$mutation", '-f', "id=$IssueTypeId")
    if (-not $result.Ok) { return @{ Ok = $false; Detail = $result.Detail } }
    return @{ Ok = $true; Detail = $IssueTypeId }
}

function Get-GitRemoteUrl {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $null }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $url = & git remote get-url origin 2>$null
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($url -join ''))) { $url = $null }
    }
    catch {
        $url = $null
    }
    finally {
        $ErrorActionPreference = $prev
    }
    if ($null -eq $url) { return $null }
    return (Get-SanitizedUrl ($url -join '').Trim())
}

function Get-RemoteParse {
    # Parse a remote URL into host / repo / org / project (absent keys = unknown).
    param([string]$Url)
    $r = @{}
    if ([string]::IsNullOrWhiteSpace($Url)) { return $r }
    if ($Url -match '^git@([^:]+):(.+)$') {
        $hostName = $Matches[1]
        $path = $Matches[2]
    }
    elseif ($Url -match '^[a-z]+://([^/]+)/(.+)$') {
        $hostName = $Matches[1]
        $path = $Matches[2]
    }
    else {
        return $r
    }
    $r['host'] = $hostName
    $path = $path -replace '\.git$', ''
    if ($hostName -eq 'github.com' -or $hostName -eq 'ssh.github.com') {
        if ($path -match '^[^/\s]+/[^/\s]+$') { $r['repo'] = $path }
    }
    elseif ($hostName -match 'dev\.azure\.com$' -or $hostName -like '*.visualstudio.com') {
        if ($path -match '^v3/([^/]+)/([^/]+)/(.+)$') {
            $r['org'] = $Matches[1]
            $r['project'] = $Matches[2]
            $r['repo'] = $Matches[3]
        }
        elseif ($path -match '^([^/]+)/([^/]+)/_git/([^/]+)$') {
            $r['org'] = $Matches[1]
            $r['project'] = $Matches[2]
            $r['repo'] = $Matches[3]
        }
        elseif ($hostName -like '*.visualstudio.com') {
            $r['org'] = $hostName.Split('.')[0]
        }
    }
    return $r
}

function Get-TrackerHostHint {
    param([string]$HostName)
    if ([string]::IsNullOrWhiteSpace($HostName)) { return $null }
    if ($HostName -eq 'github.com' -or $HostName -eq 'ssh.github.com') { return 'github' }
    if ($HostName -match 'dev\.azure\.com$' -or $HostName -like '*.visualstudio.com') { return 'azure-devops' }
    return $HostName
}

function Test-RepoRelative {
    # Delegates to the template library so the repo-relative rule has exactly
    # one implementation (same pattern as query-composition-lib.ps1).
    param([string]$Value)
    return Test-IssueRepoRelativePath -Value $Value
}

# --- -Probe: evidence rows for the skill's bootstrap decision -----------------
if ($Probe) {
    if (Test-Path -LiteralPath $manifestRel) {
        "MANIFEST|present|$manifestRel"
    }
    else {
        "MANIFEST|absent|$manifestRel"
        if (Test-Path -LiteralPath $legacyManifestRel) {
            "MANIFEST|legacy|$legacyManifestRel"
            "MIGRATE|git mv $legacyManifestRel $manifestRel"
        }
    }
    $skipDirs = @('.git', 'node_modules', 'bin', 'obj')
    foreach ($dir in (Get-ChildItem -LiteralPath . -Directory -Force | Where-Object { $skipDirs -notcontains $_.Name })) {
        $count = @(Get-ChildItem -LiteralPath $dir.FullName -File -Filter '*.md' |
            Where-Object { $_.Name -match '^\d{4}-.+\.md$' }).Count
        if ($count -gt 0) { "STORE|$($dir.Name)|$count" }
    }
    $url = Get-GitRemoteUrl
    if ($null -eq $url) {
        'REMOTE|none|-'
    }
    else {
        $parsed = Get-RemoteParse -Url $url
        $hostName = ''
        if ($parsed.ContainsKey('host')) { $hostName = $parsed['host'] }
        "REMOTE|$hostName|$url"
        if ($parsed.ContainsKey('repo')) { "PARSE|repo|$($parsed['repo'])|" }
        if ($parsed.ContainsKey('org')) { "PARSE|org|$($parsed['org'])|" }
        if ($parsed.ContainsKey('project')) { "PARSE|project|$($parsed['project'])|" }
    }
    exit 0
}

# --- -Apply: validate against the schema, then write ---------------------------
$errors = @()

if ([string]::IsNullOrWhiteSpace($Tracker)) {
    $errors += 'tracker is required (-Tracker local-markdown|github|azure-devops)'
}
elseif ($validTrackers -notcontains $Tracker) {
    $errors += "tracker '$Tracker' is not one of: $($validTrackers -join ', ')"
}

if ($Tracker -eq 'github') {
    if ([string]::IsNullOrWhiteSpace($Repo)) {
        $errors += 'github requires -Repo owner/name'
    }
    elseif ($Repo -notmatch '^[^/\s]+/[^/\s]+$') {
        $errors += "repo '$Repo' must look like owner/name"
    }
}
if ($Tracker -eq 'azure-devops') {
    if ([string]::IsNullOrWhiteSpace($Org)) { $errors += 'azure-devops requires -Org' }
    if ([string]::IsNullOrWhiteSpace($Project)) { $errors += 'azure-devops requires -Project' }
}

# GitHub tree fields (references/manifest-schema.md): github-only, additive to
# schema v1. The issueQuery reject list lives in query-composition-lib.ps1 -
# dot-sourced below, never reimplemented here.
if ($Tracker -eq 'github') {
    if ($PSBoundParameters.ContainsKey('TreeSource')) {
        if ($validTreeSources -notcontains $TreeSource) {
            $errors += "treeSource '$TreeSource' is not one of: $($validTreeSources -join ', ')"
        }
        if ($NoTree) {
            $errors += 'pass either -NoTree or -TreeSource, not both'
        }
    }
    foreach ($name in @('TreeMaxIssues', 'TreeLookbackDays', 'TreeFreshnessHours')) {
        if ($PSBoundParameters.ContainsKey($name) -and (Get-Variable -Name $name -ValueOnly) -le 0) {
            $errors += "$($githubParams[$name]) must be a positive integer"
        }
    }
    # Pre-epoch guard (references/manifest-schema.md): GitHub's issue search
    # silently returns 0 rows when the composed created:>=(now - days) anchor
    # precedes the Unix epoch - an empty tree that looks valid. The threshold is
    # $GithubSearchSafeAnchorEpoch in query-composition-lib.ps1 (dot-sourced
    # above), shared with sync-github-tree.ps1.
    if ($PSBoundParameters.ContainsKey('TreeLookbackDays') -and $TreeLookbackDays -gt 0) {
        $safeAnchorDate = [DateTimeOffset]::FromUnixTimeSeconds([long]$GithubSearchSafeAnchorEpoch)
        if ([DateTimeOffset]::UtcNow.AddDays(-[double]$TreeLookbackDays) -lt $safeAnchorDate) {
            $maxSafeLookbackDays = [int][math]::Floor(([DateTimeOffset]::UtcNow - $safeAnchorDate).TotalDays)
            $errors += "-TreeLookbackDays $TreeLookbackDays reaches back before 1971-01-01 - GitHub's issue search silently returns 0 rows for a pre-epoch created:>= anchor (an empty tree that looks valid); use -TreeLookbackDays <= $maxSafeLookbackDays"
        }
    }
    if ($PSBoundParameters.ContainsKey('IssueQuery')) {
        $libPath = Join-Path -Path $PSScriptRoot -ChildPath 'query-composition-lib.ps1'
        if (-not (Test-Path -LiteralPath $libPath)) {
            $errors += "issueQuery validation library not found: $libPath"
        }
        else {
            . $libPath
            $queryCheck = Test-GithubIssueQuery -Query $IssueQuery
            if (-not $queryCheck.IsValid) {
                foreach ($queryError in $queryCheck.Errors) { $errors += $queryError }
            }
        }
    }
}
elseif (-not [string]::IsNullOrWhiteSpace($Tracker)) {
    foreach ($name in $githubParams.Keys) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $errors += "$($githubParams[$name]) only applies to tracker github"
        }
    }
}

if ($Tracker -ne 'local-markdown' -and -not [string]::IsNullOrWhiteSpace($Tracker)) {
    foreach ($key in $storeKeys) {
        $value = Get-Variable -Name $key -ValueOnly -ErrorAction SilentlyContinue
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $errors += "$key only applies to tracker local-markdown"
        }
    }
    if ($PSBoundParameters.ContainsKey('IssueTemplateOverride')) {
        $errors += 'issueTemplateOverrides only applies to tracker local-markdown'
    }
}
if ($Tracker -eq 'azure-devops' -and $PSBoundParameters.ContainsKey('IssueTypes')) {
    # Azure Boards has no issue-type field; only the GitHub-shaped trackers do.
    $errors += 'issueTypes only applies to tracker local-markdown or github'
}
if ($Tracker -eq 'azure-devops' -and $PSBoundParameters.ContainsKey('TreeFile')) {
    $errors += 'treeFile only applies to tracker local-markdown or github'
}
foreach ($key in $repoRelativeKeys) {
    $value = Get-Variable -Name $key -ValueOnly -ErrorAction SilentlyContinue
    if (-not [string]::IsNullOrWhiteSpace($value) -and -not (Test-RepoRelative -Value $value)) {
        $errors += "$key '$value' must be repo-relative (no root, no ..)"
    }
}

# --- Template registry (references/issue-templates.md) -----------------------
# Parse the CLI entries, then merge them over the registration persisted in an
# existing manifest: a -Force rewrite carries the registry over and new
# entries overwrite per type (removal stays a direct manifest edit). Every
# entry must resolve - the registered file has to exist and its template has
# to declare the registered type - so a manifest never carries a dead
# registration.
$registry = [ordered]@{}
$carriedTemplatesDir = $null
$carriedIssueTypes = $null
$carriedChecklistStatuses = $null
$carriedPresets = @()
$carriedActiveMilestone = $null
$carriedLifecycle = $null
$hasLifecycle = $false
if ($Tracker -ne 'azure-devops' -and -not [string]::IsNullOrWhiteSpace($Tracker)) {
    $existingManifest = $null
    if ((Test-Path -LiteralPath $manifestRel) -and $Force) {
        try {
            $existingManifest = Get-Content -LiteralPath $manifestRel -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        catch {
            $errors += "$manifestRel is not valid JSON - fix or delete it, then re-run"
        }
    }
    if ($null -ne $existingManifest) {
        $existingNames = @($existingManifest.PSObject.Properties.Name)
        if ($existingNames -contains 'issueTemplatesDir' -and
            -not [string]::IsNullOrWhiteSpace([string]$existingManifest.issueTemplatesDir)) {
            $carriedTemplatesDir = [string]$existingManifest.issueTemplatesDir
        }
        if ($existingNames -contains 'issueTypes') {
            $carriedIssueTypes = @($existingManifest.issueTypes)
        }
        if ($existingNames -contains 'checklistStatuses') {
            $carriedChecklistStatuses = @($existingManifest.checklistStatuses)
        }
        if ($existingNames -contains 'activeMilestone' -and
            -not [string]::IsNullOrWhiteSpace([string]$existingManifest.activeMilestone)) {
            $carriedActiveMilestone = ([string]$existingManifest.activeMilestone).Trim()
        }
        if ($existingNames -contains 'githubQueryPresets') {
            foreach ($carriedPreset in @($existingManifest.githubQueryPresets)) {
                if ($null -eq $carriedPreset -or [string]::IsNullOrWhiteSpace([string]$carriedPreset.name)) { continue }
                $carriedDefault = $false
                if ($null -ne $carriedPreset.PSObject.Properties['default']) { $carriedDefault = [bool]$carriedPreset.default }
                $carriedPresets += @{ Name = ([string]$carriedPreset.name).Trim(); Query = [string]$carriedPreset.query; Default = $carriedDefault }
            }
        }
        if ($existingNames -contains 'issueTemplateOverrides') {
            foreach ($prop in $existingManifest.issueTemplateOverrides.PSObject.Properties) {
                $registry[[string]$prop.Name] = [string]$prop.Value
            }
        }
        if ($existingNames -contains 'lifecycle' -and $null -ne $existingManifest.lifecycle) {
            $carriedLifecycle = $existingManifest.lifecycle
        }
    }
    # Taxonomy: -IssueTypes replaces the shipped defaults wholesale; otherwise a
    # -Force rewrite carries the persisted list over (critique A5: never strip).
    $taxonomyValues = $carriedIssueTypes
    if ($PSBoundParameters.ContainsKey('IssueTypes')) { $taxonomyValues = @($IssueTypes) }
    $taxonomy = Get-IssueTypeTaxonomy -Overrides $taxonomyValues
    foreach ($taxonomyError in $taxonomy.Errors) { $errors += $taxonomyError }
    $effectiveTypes = @($taxonomy.Types)
    # Acceptance-criteria scope: -ChecklistStatuses replaces the default;
    # otherwise a -Force rewrite carries the persisted list over.
    $checklistValues = $carriedChecklistStatuses
    if ($PSBoundParameters.ContainsKey('ChecklistStatuses')) { $checklistValues = @($ChecklistStatuses) }
    $checklistScope = Get-IssueChecklistStatuses -Overrides $checklistValues
    foreach ($scopeError in $checklistScope.Errors) { $errors += $scopeError }
    $effectiveChecklistStatuses = @($checklistScope.Statuses)
    # Lifecycle block (optional, QA acceptance contract): carried over on a
    # -Force rewrite and validated so a typo fails closed instead of silently
    # resolving every issue type to not-required.
    $effectiveLifecycleDefault = $null
    $effectiveLifecycleByType = [ordered]@{}
    if ($null -ne $carriedLifecycle) {
        $lifecycleNames = @($carriedLifecycle.PSObject.Properties.Name)
        if ($lifecycleNames -notcontains 'qaVerification' -or $null -eq $carriedLifecycle.qaVerification) {
            $errors += 'lifecycle must reference a qaVerification object'
        }
        else {
            $qa = $carriedLifecycle.qaVerification
            $qaNames = @($qa.PSObject.Properties.Name)
            $allowed = @('required', 'not-required', 'inherit')
            if ($qaNames -contains 'default' -and $null -ne $qa.default) {
                $effectiveLifecycleDefault = ([string]$qa.default).Trim()
                if (@('required', 'not-required') -notcontains $effectiveLifecycleDefault) {
                    $errors += "lifecycle.qaVerification.default '$effectiveLifecycleDefault' must be required or not-required"
                }
            }
            if ($qaNames -contains 'byIssueType' -and $null -ne $qa.byIssueType) {
                foreach ($prop in $qa.byIssueType.PSObject.Properties) {
                    $typeName = [string]$prop.Name
                    $value = ([string]$prop.Value).Trim()
                    if (@($effectiveTypes) -notcontains $typeName) {
                        $errors += "lifecycle.qaVerification.byIssueType names unknown issue type '$typeName'"
                    }
                    elseif ($allowed -notcontains $value) {
                        $errors += "lifecycle.qaVerification.byIssueType.$typeName '$value' must be required, not-required, or inherit"
                    }
                    else { $effectiveLifecycleByType[$typeName] = $value }
                }
            }
        }
    }
    $hasLifecycle = ($null -ne $effectiveLifecycleDefault) -or ($effectiveLifecycleByType.Count -gt 0)
}
    # Presets: merge CLI entries over the persisted list by name, validate the
    # combined set, and keep issueQuery coherent with the default preset.
    $presetByName = [ordered]@{}
    foreach ($carried in $carriedPresets) { $presetByName[$carried.Name] = $carried }
    if ($PSBoundParameters.ContainsKey('GithubQueryPreset')) {
        # One argument can carry several entries ("a=x,b=y"): split before a
        # comma that starts a new name= token, so commas inside a query survive.
        $presetEntries = @()
        foreach ($rawEntry in $GithubQueryPreset) {
            $presetEntries += @(([string]$rawEntry) -split ',(?=[A-Za-z0-9-]+=)')
        }
        foreach ($entry in $presetEntries) {
            $parts = $entry -split '=', 2
            if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
                $errors += "githubQueryPreset '$entry' must look like <name>=<query>"
                continue
            }
            $presetName = $parts[0].Trim()
            if ($presetName -notmatch '^[a-z0-9][a-z0-9-]{0,31}$') {
                $errors += "githubQueryPreset name '$presetName' must be lowercase kebab-case (a-z, 0-9, -, max 32 chars)"
                continue
            }
            $presetByName[$presetName] = @{ Name = $presetName; Query = $parts[1].Trim(); Default = $false }
        }
    }
    if ($presetByName.Count -gt 0) {
        $libPath = Join-Path -Path $PSScriptRoot -ChildPath 'query-composition-lib.ps1'
        if (-not (Test-Path -LiteralPath $libPath)) {
            $errors += "githubQueryPresets validation library not found: $libPath"
        }
        else {
            . $libPath
            foreach ($preset in $presetByName.Values) {
                $queryCheck = Test-GithubIssueQuery -Query $preset.Query
                if (-not $queryCheck.IsValid) {
                    foreach ($queryError in $queryCheck.Errors) { $errors += "githubQueryPresets[$($preset.Name)]: $queryError" }
                }
            }
            $defaultCount = @($presetByName.Values | Where-Object { $_.Default }).Count
            if (-not [string]::IsNullOrWhiteSpace($DefaultQueryPreset)) {
                $wanted = $DefaultQueryPreset.Trim()
                if (-not $presetByName.Contains($wanted)) {
                    $errors += "defaultQueryPreset '$wanted' is not one of the configured presets: $($presetByName.Keys -join ', ')"
                }
                else {
                    foreach ($preset in $presetByName.Values) { $preset.Default = ($preset.Name -eq $wanted) }
                    $defaultCount = 1
                }
            }
            if ($defaultCount -gt 1) {
                $errors += 'at most one githubQueryPresets entry may set default: true (or pass -DefaultQueryPreset <name>)'
            }
            elseif ($defaultCount -eq 0 -and $presetByName.Count -eq 1) {
                ($presetByName.Values | Select-Object -First 1).Default = $true
            }
            $defaultPreset = $presetByName.Values | Where-Object { $_.Default } | Select-Object -First 1
            if ($null -ne $defaultPreset -and $PSBoundParameters.ContainsKey('IssueQuery') -and
                $IssueQuery.Trim() -ne $defaultPreset.Query.Trim()) {
                $errors += "issueQuery '$IssueQuery' must equal the default preset's query '$($defaultPreset.Query)' (or omit -IssueQuery)"
            }
        }
    }
    elseif ($PSBoundParameters.ContainsKey('DefaultQueryPreset')) {
        $errors += "-DefaultQueryPreset requires -GithubQueryPreset entries (or a persisted preset list with -Force)"
    }

# Active milestone (references/filing-contract.md): github-only. A literal name
# or a date-token template ({yyyy}, {yyMM}, {yy}, {MM}, {M}); a -Force rewrite
# carries the persisted value over when the flag is omitted.
$activeMilestoneValue = $carriedActiveMilestone
if ($Tracker -eq 'github' -and $PSBoundParameters.ContainsKey('ActiveMilestone')) {
    $activeMilestoneCandidate = ([string]$ActiveMilestone).Trim()
    if ([string]::IsNullOrWhiteSpace($activeMilestoneCandidate)) {
        $errors += '-ActiveMilestone must not be blank'
    }
    else {
        $unknownMilestoneTokens = @([regex]::Matches($activeMilestoneCandidate, '\{(?<t>[^{}]*)\}') |
            ForEach-Object { $_.Groups['t'].Value } |
            Where-Object { $_ -notin @('yyyy', 'yyMM', 'yy', 'MM', 'M') })
        if ($unknownMilestoneTokens.Count -gt 0) {
            $errors += "activeMilestone token '{$($unknownMilestoneTokens[0])}' is not one of the supported date tokens: {yyyy}, {yyMM}, {yy}, {MM}, {M}"
        }
        else {
            $activeMilestoneValue = $activeMilestoneCandidate
        }
    }
}

if ($Tracker -eq 'local-markdown') {
    if ($PSBoundParameters.ContainsKey('IssueTemplateOverride')) {
        $entryOverrides = @{}
        foreach ($entry in $IssueTemplateOverride) {
            $parts = $entry -split '=', 2
            if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
                $errors += "issueTemplateOverride '$entry' must look like <type>=<file.md>"
                continue
            }
            $entryType = $parts[0].Trim()
            $entryFile = $parts[1].Trim()
            if ($effectiveTypes -notcontains $entryType) {
                $errors += "issueTemplateOverride type '$entryType' is not one of the configured types: $($effectiveTypes -join ', ')"
                continue
            }
            if ($entryFile -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.md$') {
                $errors += "issueTemplateOverride file '$entryFile' must be a plain .md filename (no path separators)"
                continue
            }
            if ($entryOverrides.ContainsKey($entryType)) {
                $errors += "issueTemplateOverride type '$entryType' is registered twice"
                continue
            }
            $entryOverrides[$entryType] = $entryFile
        }
        foreach ($entryType in $entryOverrides.Keys) {
            $registry[$entryType] = $entryOverrides[$entryType]
        }
    }

    $effectiveTemplatesDir = '.github/ISSUE_TEMPLATE'
    if (-not [string]::IsNullOrWhiteSpace($IssueTemplatesDir)) {
        $effectiveTemplatesDir = $IssueTemplatesDir
    }
    elseif ($null -ne $carriedTemplatesDir) {
        $effectiveTemplatesDir = $carriedTemplatesDir
    }
    $templatesLabel = $effectiveTemplatesDir -replace '\\', '/'
    if (-not (Test-RepoRelative -Value $effectiveTemplatesDir)) {
        $errors += "issueTemplatesDir '$effectiveTemplatesDir' must be repo-relative (no root, no ..)"
    }
    else {
        foreach ($entryType in @($registry.Keys)) {
            if ($effectiveTypes -notcontains $entryType) {
                $errors += "issueTemplateOverrides registers unknown type '$entryType' (configured types: $($effectiveTypes -join ', '))"
                continue
            }
            $entryFile = $registry[$entryType]
            if ($entryFile -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.md$') {
                $errors += "issueTemplateOverrides entry for '$entryType' is not a plain .md filename: '$entryFile'"
                continue
            }
            $entryPath = Join-Path -Path $effectiveTemplatesDir -ChildPath $entryFile
            $entryLabel = "${templatesLabel}/$entryFile"
            if (-not (Test-Path -LiteralPath $entryPath)) {
                $errors += "$entryLabel`: registered template not found (issueTemplateOverrides points at it)"
                continue
            }
            $parsed = ConvertTo-IssueTemplate -Path $entryPath -Label $entryLabel -ValidTypes $effectiveTypes
            foreach ($err in $parsed.Errors) { $errors += $err }
            if ($null -ne $parsed.Template -and $parsed.Template.Type -ne $entryType) {
                $errors += "$entryLabel`: template declares type '$($parsed.Template.Type)' but is registered for '$entryType'"
            }
        }
    }
}

if ((Test-Path -LiteralPath $manifestRel) -and -not $Force) {
    $errors += "$manifestRel already exists - re-run with -Force to replace it"
}
if (-not (Test-Path -LiteralPath $manifestRel) -and (Test-Path -LiteralPath $legacyManifestRel)) {
    # Fail closed with the migration, never write a second manifest beside a
    # legacy one - two manifests is exactly the split-brain this move prevents.
    $errors += "legacy manifest at $legacyManifestRel - migrate it first: New-Item -ItemType Directory -Force .issues; git mv $legacyManifestRel $manifestRel (issue-tracking skill, references/migration.md)"
}

if ($errors.Count -gt 0) {
    foreach ($e in $errors) { "issue-tracker-init: $e" }
    exit 1
}

# Canonical key order and defaults (references/manifest-schema.md).
$jsonPairs = New-Object System.Collections.Generic.List[string]
function Add-JsonPair {
    param([string]$Key, $Value, [bool]$AsNumber = $false, [bool]$AsBool = $false)
    if ($AsNumber) {
        $script:jsonPairs.Add(('  "{0}": {1}' -f $Key, $Value))
    }
    elseif ($AsBool) {
        $script:jsonPairs.Add(('  "{0}": {1}' -f $Key, $(if ($Value) { 'true' } else { 'false' })))
    }
    else {
        $escaped = ([string]$Value).Replace('\', '\\').Replace('"', '\"')
        $script:jsonPairs.Add(('  "{0}": "{1}"' -f $Key, $escaped))
    }
}

function Add-JsonObjectPair {
    # JSON object value (used for issueTemplateOverrides); keys sorted for a
    # deterministic, byte-stable manifest.
    param([string]$Key, $Map)
    $innerNl = [Environment]::NewLine
    $pairs = foreach ($mapKey in @($Map.Keys | Sort-Object)) {
        $escapedKey = ([string]$mapKey).Replace('\', '\\').Replace('"', '\"')
        $escapedValue = ([string]$Map[$mapKey]).Replace('\', '\\').Replace('"', '\"')
        '    "{0}": "{1}"' -f $escapedKey, $escapedValue
    }
    $script:jsonPairs.Add(('  "{0}": {{{1}{2}{1}  }}' -f $Key, $innerNl, ($pairs -join (',' + $innerNl))))
}

function Add-JsonStringArrayPair {
    # JSON string-array value (used for issueTypes); one entry per line for a
    # deterministic, byte-stable manifest.
    param([string]$Key, [string[]]$Values)
    $innerNl = [Environment]::NewLine
    $entries = foreach ($value in @($Values)) {
        $escaped = ([string]$value).Replace('\', '\\').Replace('"', '\"')
        '    "{0}"' -f $escaped
    }
    $script:jsonPairs.Add(('  "{0}": [{1}{2}{1}  ]' -f $Key, $innerNl, ($entries -join (',' + $innerNl))))
}

function Add-JsonObjectArrayPair {
    # JSON array of preset objects (used for githubQueryPresets); one object
    # per line for a deterministic, byte-stable manifest.
    param([string]$Key, [object[]]$Presets)
    $innerNl = [Environment]::NewLine
    $entries = foreach ($preset in @($Presets)) {
        $escapedName = ([string]$preset.Name).Replace('\', '\\').Replace('"', '\"')
        $escapedQuery = ([string]$preset.Query).Replace('\', '\\').Replace('"', '\"')
        $defaultField = ''
        if ([bool]$preset.Default) { $defaultField = ', "default": true' }
        '    {{ "name": "{0}", "query": "{1}"{2} }}' -f $escapedName, $escapedQuery, $defaultField
    }
    $script:jsonPairs.Add(('  "{0}": [{1}{2}{1}  ]' -f $Key, $innerNl, ($entries -join (',' + $innerNl))))
}

function Add-JsonLifecyclePair {
    # Optional lifecycle block (manifest-schema.md): default plus a sorted
    # byIssueType map, one key per line for a byte-stable manifest.
    param([string]$Key, [string]$DefaultValue, $ByType)
    $innerNl = [Environment]::NewLine
    $entries = @()
    if (-not [string]::IsNullOrWhiteSpace($DefaultValue)) {
        $entries += ('      "default": "{0}"' -f $DefaultValue)
    }
    if ($ByType.Count -gt 0) {
        $typePairs = foreach ($typeName in @($ByType.Keys | Sort-Object)) {
            '        "{0}": "{1}"' -f $typeName, $ByType[$typeName]
        }
        $entries += ('      "byIssueType": {{{0}{1}{0}      }}' -f $innerNl, ($typePairs -join (',' + $innerNl)))
    }
    $script:jsonPairs.Add(('  "{0}": {{{2}    "qaVerification": {{{2}{1}{2}    }}{2}  }}' -f $Key, ($entries -join (',' + $innerNl)), $innerNl))
}

# Version 2 = the theme-as-issue model (references/ADR-0001): the `theme*`
# label grouping was removed, so an older manifest's grouping intent is dead.
# Version 3 adds the optional lifecycle block. Readers must ignore unknown
# keys and accept a lower version - a v1 manifest still routes and syncs; the
# next -Apply upgrades it in place.
$schemaVersionValue = 2
if ($Tracker -ne 'azure-devops' -and $hasLifecycle) { $schemaVersionValue = 3 }
Add-JsonPair -Key 'schemaVersion' -Value $schemaVersionValue -AsNumber $true
Add-JsonPair -Key 'tracker' -Value $Tracker

# Taxonomy (references/manifest-schema.md): written only when it departs from
# the shipped defaults, so a default-taxonomy repo keeps a minimal manifest.
# `issueTypes` describes the vocabulary, not the file store, so it applies to
# every GitHub-shaped tracker; Azure Boards has no issue-type field.
if ($Tracker -ne 'azure-devops' -and $null -ne $effectiveTypes -and $effectiveTypes.Count -gt 0) {
    $taxonomyIsDefault = ($effectiveTypes.Count -eq $issueDefaultTypes.Count)
    if ($taxonomyIsDefault) {
        foreach ($builtIn in $issueDefaultTypes) {
            if ($effectiveTypes -notcontains $builtIn) { $taxonomyIsDefault = $false; break }
        }
    }
    if (-not $taxonomyIsDefault) {
        Add-JsonStringArrayPair -Key 'issueTypes' -Values $effectiveTypes
    }
}
# Acceptance-criteria scope: written only when it departs from the default, so
# a default repo keeps a minimal manifest.
if ($Tracker -eq 'local-markdown' -and $null -ne $effectiveChecklistStatuses -and
    $effectiveChecklistStatuses.Count -gt 0) {
    $scopeIsDefault = ($effectiveChecklistStatuses.Count -eq $issueChecklistStatuses.Count)
    if ($scopeIsDefault) {
        foreach ($builtIn in $issueChecklistStatuses) {
            if ($effectiveChecklistStatuses -notcontains $builtIn) { $scopeIsDefault = $false; break }
        }
    }
    if (-not $scopeIsDefault) {
        Add-JsonStringArrayPair -Key 'checklistStatuses' -Values $effectiveChecklistStatuses
    }
}

if ($Tracker -eq 'local-markdown') {
    if ([string]::IsNullOrWhiteSpace($IssuesDir)) { $IssuesDir = '.issues' }
    if ([string]::IsNullOrWhiteSpace($ArchiveDir)) { $ArchiveDir = "$IssuesDir/archived" }
    if ([string]::IsNullOrWhiteSpace($TreeFile)) { $TreeFile = "$IssuesDir/tree.md" }
    Add-JsonPair -Key 'issuesDir' -Value ($IssuesDir -replace '\\', '/')
    Add-JsonPair -Key 'archiveDir' -Value ($ArchiveDir -replace '\\', '/')
    Add-JsonPair -Key 'treeFile' -Value ($TreeFile -replace '\\', '/')
    # Template registry: dir whenever supplied, carried over, or implied by an
    # override; the overrides object whenever anything is registered.
    if (-not [string]::IsNullOrWhiteSpace($IssueTemplatesDir) -or
        $null -ne $carriedTemplatesDir -or
        $registry.Count -gt 0) {
        Add-JsonPair -Key 'issueTemplatesDir' -Value ($effectiveTemplatesDir -replace '\\', '/')
    }
    if ($registry.Count -gt 0) {
        Add-JsonObjectPair -Key 'issueTemplateOverrides' -Map $registry
    }
}

if ($Tracker -eq 'github') {
    # Sketch 1.1: treeSource defaults to github (-NoTree opts out); treeFile is
    # optional for github and written only when supplied.
    if (-not $NoTree) {
        $treeSourceValue = 'github'
        if ($PSBoundParameters.ContainsKey('TreeSource')) { $treeSourceValue = $TreeSource.ToLowerInvariant() }
        Add-JsonPair -Key 'treeSource' -Value $treeSourceValue
    }
    if (-not [string]::IsNullOrWhiteSpace($TreeFile)) {
        Add-JsonPair -Key 'treeFile' -Value ($TreeFile -replace '\\', '/')
    }

    # A theme IS an issue (references/ADR-0001), so the `Theme` issue type must exist
    # on the owner account before a theme can be filed. Verify, then provision
    # when it is absent or disabled - a manifest that promises the model while
    # the tracker cannot express it is the "dead manifest" trap again.
    #
    # Issue types are OWNER-scoped in GitHub (every repo of one owner shares the
    # same ids), so one mutation covers all of them. Any permission failure is
    # reported with the literal mutation and never falls back to the label
    # model - a silent fallback is how the drift this ADR ends began.
    $typeState = Get-GithubThemeTypeState -Owner (Get-IssueTypeOwner -Repo $Repo -Owner $IssueTypeOwner) -Repo $Repo -Skip:([bool]$DryRun)
    foreach ($typeError in $typeState.Errors) { "issue-tracker-init: $typeError" }
    if ($typeState.Errors.Count -gt 0) { exit 1 }
    if ($typeState.Mode -eq 'present') {
        "issue-tracker-init: '$issueThemeType' issue type already present on '$($typeState.Owner)' - no change"
    }
    elseif ($typeState.Mode -eq 'unknown') {
        "issue-tracker-init: could not verify the '$issueThemeType' issue type on '$($typeState.Owner)' - $($typeState.Detail)"
        "issue-tracker-init: re-run -Apply with network access, or pass -IssueTypeOwner <owner> explicitly"
    }
    elseif ($typeState.Action -eq 'create') {
        $created = New-GithubThemeIssueType -OwnerNodeId $typeState.OwnerNodeId
        if (-not $created.Ok) {
            "issue-tracker-init: could not create the '$issueThemeType' issue type on '$($typeState.Owner)' - $($created.Detail)"
            "issue-tracker-init: creating an issue type needs a token with the 'admin:org' or 'user' scope - this token lacks both."
            "issue-tracker-init: grant it (gh auth refresh -s user), or run this once by hand and re-run -Apply:"
            $manual = "mutation { createIssueType(input:{ownerId:\`"$($typeState.OwnerNodeId)\`", name:\`"Theme\`", isEnabled:true, description:\`"A workstream grouping child issues\`", color:PURPLE}) { issueType { id } } }"
            "issue-tracker-init:   gh api graphql -f query=$manual"
            exit 1
        }
        "issue-tracker-init: created the '$issueThemeType' issue type on '$($typeState.Owner)' ($($created.Detail))"
    }
    else {
        $enabled = Enable-GithubThemeIssueType -IssueTypeId $typeState.IssueTypeId
        if (-not $enabled.Ok) {
            "issue-tracker-init: could not enable the existing '$issueThemeType' issue type on '$($typeState.Owner)' - $($enabled.Detail)"
            exit 1
        }
        "issue-tracker-init: enabled the existing '$issueThemeType' issue type on '$($typeState.Owner)' ($($typeState.IssueTypeId))"
    }
}

if (-not [string]::IsNullOrWhiteSpace($TreeScript)) {
    Add-JsonPair -Key 'treeScript' -Value ($TreeScript -replace '\\', '/')
}
elseif (Test-Path -LiteralPath ($defaultTreeScript -replace '^~', $HOME)) {
    Add-JsonPair -Key 'treeScript' -Value $defaultTreeScript
}

if (-not [string]::IsNullOrWhiteSpace($LintTask)) {
    Add-JsonPair -Key 'lintTask' -Value $LintTask
}

if ($Tracker -ne 'azure-devops' -and $hasLifecycle) {
    Add-JsonLifecyclePair -Key 'lifecycle' -DefaultValue $effectiveLifecycleDefault -ByType $effectiveLifecycleByType
}

if ($Tracker -eq 'github') {
    # Limits always carry their schema defaults; optional knobs only when given.
    # The writer must know every key so -Force cannot strip them (critique A5).
    # Accumulators must not share a name with the params (PS names are
    # case-insensitive - $treeMaxIssues would clobber $TreeMaxIssues).
    $treeMaxIssuesValue = 300
    if ($PSBoundParameters.ContainsKey('TreeMaxIssues')) { $treeMaxIssuesValue = $TreeMaxIssues }
    $treeLookbackDaysValue = 365
    if ($PSBoundParameters.ContainsKey('TreeLookbackDays')) { $treeLookbackDaysValue = $TreeLookbackDays }
    Add-JsonPair -Key 'treeMaxIssues' -Value $treeMaxIssuesValue -AsNumber $true
    Add-JsonPair -Key 'treeLookbackDays' -Value $treeLookbackDaysValue -AsNumber $true
    Add-JsonPair -Key 'treeIncludeClosed' -Value $TreeIncludeClosed -AsBool $true
    if (-not [string]::IsNullOrWhiteSpace($TreeMinPriority)) {
        Add-JsonPair -Key 'treeMinPriority' -Value $TreeMinPriority
    }
    if ($PSBoundParameters.ContainsKey('TreeFreshnessHours')) {
        Add-JsonPair -Key 'treeFreshnessHours' -Value $TreeFreshnessHours -AsNumber $true
    }
    if ($PSBoundParameters.ContainsKey('IssueQuery')) {
        Add-JsonPair -Key 'issueQuery' -Value $IssueQuery
    }
    if ($presetByName.Count -gt 0) {
        Add-JsonObjectArrayPair -Key 'githubQueryPresets' -Presets @($presetByName.Values)
    }
    if (-not [string]::IsNullOrWhiteSpace($activeMilestoneValue)) {
        Add-JsonPair -Key 'activeMilestone' -Value $activeMilestoneValue
    }
}

if ($Tracker -eq 'github') {
    Add-JsonPair -Key 'repo' -Value $Repo
}
elseif ($Tracker -eq 'azure-devops') {
    Add-JsonPair -Key 'org' -Value $Org
    Add-JsonPair -Key 'project' -Value $Project
}

$remoteUrl = Get-GitRemoteUrl
if ($null -ne $remoteUrl) {
    $remoteHost = Get-TrackerHostHint -HostName (Get-RemoteParse -Url $remoteUrl)['host']
    if ($null -ne $remoteHost) { Add-JsonPair -Key 'gitRemoteHost' -Value $remoteHost }
    Add-JsonPair -Key 'gitRemoteUrl' -Value $remoteUrl
}

$nl = [Environment]::NewLine
$json = '{' + $nl + ($jsonPairs -join (',' + $nl)) + $nl + '}' + $nl
$manifestFull = Join-Path -Path (Get-Location).Path -ChildPath $manifestRel
$manifestParent = Split-Path -Parent $manifestFull
if (-not (Test-Path -LiteralPath $manifestParent)) {
    New-Item -ItemType Directory -Path $manifestParent -Force | Out-Null
}
[System.IO.File]::WriteAllText($manifestFull, $json, [System.Text.UTF8Encoding]::new($false))

"issue-tracker-init: wrote $manifestRel (tracker=$Tracker$(if ($Tracker -eq 'local-markdown') { ", store=$IssuesDir" }))"

# First-use contract (github tree source): a remote issue close cannot be seen
# by the offline -Check gates, so wire the pre-push drift guard deterministically
# before the bootstrap is considered done. The guard skips cleanly for other
# trackers, so calling it unconditionally is safe.
$wireScript = Join-Path -Path $PSScriptRoot -ChildPath 'wire-drift-guard.ps1'
if (Test-Path -LiteralPath $wireScript) {
    & pwsh -NoProfile -File $wireScript -Apply
    if ($LASTEXITCODE -ne 0) {
        "issue-tracker-init: drift-guard wiring failed (exit $LASTEXITCODE) - fix the hook before using this tracker"
        exit 1
    }
}

# First-use contract (github tracker): every github preToolUse guard (filing
# contract, PR-body acceptance criteria, issue-body format) is wired with the
# manifest so a newly bootstrapped repo is enforced from its first issue. The
# guards SKIP cleanly for other trackers.
$guardsWireScript = Join-Path -Path $PSScriptRoot -ChildPath 'wire-guards.ps1'
if (Test-Path -LiteralPath $guardsWireScript) {
    & pwsh -NoProfile -File $guardsWireScript -Apply
    if ($LASTEXITCODE -ne 0) {
        "issue-tracker-init: guard wiring failed (exit $LASTEXITCODE) - fix the hook before editing issues"
        exit 1
    }
}
exit 0
