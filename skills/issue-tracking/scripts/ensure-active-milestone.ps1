<#
.SYNOPSIS
    Creates the repo's active milestone on GitHub when the monthly template rolls past it.
.DESCRIPTION
    The manifest's activeMilestone may be a date-token template (for example
    `Milestone {yyMM}`) that names a new milestone every month
    (references/filing-contract.md). GitHub never creates that milestone itself,
    so the first filing of a month would name a milestone `gh issue create`
    cannot attach. This script resolves the active milestone for the filing
    date and creates it (state open) when the repo does not carry it yet; it is
    idempotent.

    Scope: the github tracker with a manifest `activeMilestone` and `repo`.
    Anything else SKIPs.

    Exit codes: 0 exists/created/skipped, 1 -Check reports the milestone
    missing, 2 unreadable manifest or a gh failure.

.PARAMETER Check
    Report only; exit 1 when the active milestone does not exist. Never creates.
.PARAMETER AsOf
    yyyy-MM-dd filing date used for token expansion (default:
    ISSUE_TRACKING_ASOF, then today).
.PARAMETER RepoRoot
    Repository root holding .issues/issue-tracker.json (default: current
    directory).
.PARAMETER GhCmd
    gh executable to call (default: ISSUE_TRACKING_GH_CMD, then gh).

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/ensure-active-milestone.ps1
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/ensure-active-milestone.ps1 -Check
#>
[CmdletBinding()]
param(
    [switch]$Check,
    [string]$AsOf,
    [string]$RepoRoot,
    [string]$GhCmd
)

$ErrorActionPreference = 'Stop'

# Same expansion as issue-filing-guard.ps1: the guard expands the template for
# its own check, so both must agree on the milestone name for a filing date.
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

$root = if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    (Get-Location).Path
}
elseif ([System.IO.Path]::IsPathRooted($RepoRoot)) { $RepoRoot }
else { Join-Path (Get-Location).Path $RepoRoot }

$manifestRel = '.issues/issue-tracker.json'
$manifestPath = Join-Path -Path $root -ChildPath $manifestRel
if (-not (Test-Path -LiteralPath $manifestPath)) {
    "ensure-active-milestone: ERROR manifest missing at $manifestRel - run issue-tracker-init.ps1 -Apply first"
    exit 2
}
try { $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { "ensure-active-milestone: ERROR $manifestRel is not valid JSON"; exit 2 }
if (([string]$manifest.tracker) -ine 'github') {
    "ensure-active-milestone: SKIP (tracker=$([string]$manifest.tracker); github tracker required)"
    exit 0
}

$templateProperty = $manifest.PSObject.Properties['activeMilestone']
if ($null -eq $templateProperty -or [string]::IsNullOrWhiteSpace([string]$templateProperty.Value)) {
    'ensure-active-milestone: SKIP (manifest declares no activeMilestone)'
    exit 0
}
$repoProperty = $manifest.PSObject.Properties['repo']
$repo = if ($null -ne $repoProperty) { ([string]$repoProperty.Value).Trim() } else { '' }
if ([string]::IsNullOrWhiteSpace($repo)) {
    'ensure-active-milestone: SKIP (manifest declares no repo)'
    exit 0
}

$title = Resolve-ActiveMilestoneName -Template ([string]$templateProperty.Value).Trim() -Date (Get-FilingDate -AsOfValue $AsOf)
if ([string]::IsNullOrWhiteSpace($GhCmd)) {
    $GhCmd = if ([string]::IsNullOrWhiteSpace($env:ISSUE_TRACKING_GH_CMD)) { 'gh' } else { $env:ISSUE_TRACKING_GH_CMD }
}

$existing = & $GhCmd api "repos/$repo/milestones?state=all&per_page=100" --paginate --jq '.[].title' 2>$null
if ($LASTEXITCODE -ne 0) {
    "ensure-active-milestone: ERROR gh api milestones failed for $repo - check gh auth and network"
    exit 2
}
$titles = @($existing | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
if (@($titles | Where-Object { $_ -ieq $title }).Count -gt 0) {
    "ensure-active-milestone: OK `"$title`" already exists in $repo"
    exit 0
}

if ($Check) {
    "ensure-active-milestone: MISSING `"$title`" in $repo - run without -Check to create it"
    exit 1
}

$number = & $GhCmd api "repos/$repo/milestones" -f "title=$title" -f state=open --jq '.number' 2>$null
if ($LASTEXITCODE -ne 0) {
    "ensure-active-milestone: ERROR gh api could not create milestone `"$title`" in $repo"
    exit 2
}
"ensure-active-milestone: CREATED `"$title`" in $repo (#$(($number | ForEach-Object { "$_".Trim() }) -join ' '))"
exit 0
