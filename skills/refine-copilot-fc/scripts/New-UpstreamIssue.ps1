<#
.SYNOPSIS
    Compose, validate, and (optionally) file a convention-compliant upstream
    issue against the github-copilot-fc repository.

.DESCRIPTION
    Step 2 of the refine-copilot-fc skill, consumer mode. The upstream repo
    tracks work with the issue-tracking skill in `tracker: github` mode, so a
    free-form issue arrives unusable: it must carry a native issue TYPE (not a
    label), a priority label from priority:P0..P3, membership in a theme through
    a native sub-issue parent, and written acceptance criteria.

    This script enforces each of those before it ever calls gh:
      - dedupe: an open or closed issue whose normalized title matches is
        reported as DUPLICATE and nothing is created
      - type: verified against the owner account's issue types (gh api
        .../issue-types); the requested type is mapped to its real casing
      - priority: the label is created when the repo does not have it yet
        (gh issue create --label fails on an unknown label)
      - theme: a non-theme issue requires -Theme unless -AllowUnparented is
        passed; the parent is verified to carry the Theme issue type
      - acceptance: at least one item that is not a placeholder, or the run is
        refused (the upstream triage gate would reject the issue anyway)

    -DryRun prints the composed body path and the exact gh command without
    touching GitHub; that is the review surface.

    Output rows on stdout:
        BODY|<path>                     composed markdown body
        COMMAND|gh issue create ...     the exact command (DryRun or live)
        ISSUE|<url>|<number>            created issue
        DUPLICATE|<number>|<title>      an existing issue matches
        WARN|<message>                  non-fatal
        ERROR|<message>                 exit 1

    Exit codes: 0 filed or dry-run, 1 refused/failed.

.PARAMETER Skill
    The skill the issue is about. Required (it also scopes the dedupe search).

.PARAMETER Type
    bug | feature | task | theme. Required.

.PARAMETER Title
    Issue title. Required. The script prefixes it with "[<skill>] " when absent.

.PARAMETER Summary
    One or two sentences: observed vs expected, and impact. Required.

.PARAMETER Acceptance
    One or more observable acceptance criteria. A comma-joined single argument
    (how pwsh -File hands an array over) is split. Required.

.PARAMETER Command
    The exact command that failed, for the evidence block.

.PARAMETER Observed
    The exact observed output/behavior.

.PARAMETER Expected
    What the skill should have done.

.PARAMETER Theme
    The parent theme issue number for a non-theme issue.

.PARAMETER Priority
    P0 | P1 | P2 | P3. Default P2.

.PARAMETER Repo
    Target repository. Default arisng/github-copilot-fc.

.PARAMETER AllowUnparented
    File a non-theme issue without a theme parent (an explicit, warned choice).

.PARAMETER DryRun
    Compose and validate only; print BODY and COMMAND, create nothing.

.EXAMPLE
    pwsh ~/.agents/skills/refine-copilot-fc/scripts/New-UpstreamIssue.ps1 `
        -Skill d2 -Type bug -Title "build_html.py fails on a path with spaces" `
        -Summary "The script splits on whitespace." `
        -Acceptance "build_html.py accepts a path containing spaces" `
        -Theme 4 -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Skill,

    [Parameter(Mandatory = $true)]
    [ValidateSet('bug', 'feature', 'task', 'theme')]
    [string]$Type,

    [Parameter(Mandatory = $true)]
    [string]$Title,

    [Parameter(Mandatory = $true)]
    [string]$Summary,

    [Parameter(Mandatory = $true)]
    [string[]]$Acceptance,

    [string]$Command,
    [string]$Observed,
    [string]$Expected,
    [int]$Theme = 0,
    [ValidateSet('P0', 'P1', 'P2', 'P3')]
    [string]$Priority = 'P2',
    [string]$Repo = 'arisng/github-copilot-fc',
    [switch]$AllowUnparented,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$placeholders = @('tbd', 'todo', '...', '<outcome>', 'n/a', 'none', 'fix it', 'make it work')

function Split-Criteria {
    # pwsh -File hands a [string[]] over as ONE comma-joined scalar, so the
    # comma is a separator here (repo convention). Prefer repeating -Acceptance
    # or newline-separating when a criterion's own text contains a comma.
    param([string[]]$Values)
    $items = [System.Collections.Generic.List[string]]::new()
    foreach ($value in $Values) {
        if ($null -eq $value) { continue }
        foreach ($part in ($value -split '\r?\n')) {
            foreach ($piece in ($part -split ',')) {
                $trimmed = $piece.Trim()
                if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
                if (-not $items.Contains($trimmed)) { $items.Add($trimmed) }
            }
        }
    }
    return $items
}

function Test-WrittenCriterion {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $clean = ($Text -replace '^[-*]\s*\[[ xX]\]\s*', '').Trim()
    if ($clean.Length -lt 8) { return $false }
    foreach ($placeholder in $placeholders) {
        if ([string]::Equals($clean.TrimEnd('.').ToLowerInvariant(), $placeholder)) { return $false }
    }
    if ($clean -match '^(<[^>]+>|\{[^}]+\})$') { return $false }
    return $true
}

function ConvertTo-NormalizedTitle {
    param([string]$Value)
    $lowered = $Value.ToLowerInvariant()
    $lowered = $lowered -replace '^\[[^\]]+\]\s*', ''
    return ($lowered -replace '[^a-z0-9]+', ' ').Trim()
}

function Invoke-Gh {
    # One place for the external call so -DryRun can short-circuit everything.
    param([string[]]$Arguments)
    $output = @(& gh @Arguments 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Code = $code; Output = $output }
}

$criteria = Split-Criteria -Values $Acceptance
$written = @($criteria | Where-Object { Test-WrittenCriterion -Text $_ })
if ($written.Count -eq 0) {
    Write-Output 'ERROR|no written acceptance criterion - each item must be an observable outcome (placeholders like TBD/<outcome> are refused)'
    exit 1
}

$normalizedTarget = ConvertTo-NormalizedTitle -Value $Title
if ([string]::IsNullOrWhiteSpace($normalizedTarget)) {
    Write-Output 'ERROR|-Title has no comparable text'
    exit 1
}

# --- Theme parent: the local refusal comes before any network call ------------
# Kept above the gh lookups (and the gh presence check) so an offline or
# unauthenticated run is refused for the reason the author can fix locally,
# not for a credential error.
$parentNumber = 0
if ($Type -ne 'theme' -and $Theme -le 0 -and -not $AllowUnparented) {
    Write-Output 'ERROR|a non-theme issue needs a theme parent (-Theme <n>) - every upstream issue must resolve to a theme; pass -AllowUnparented only if you intend a warned exception'
    Write-Output "HINT|find the theme with: gh issue list --repo $Repo --state open --json number,title,issueType"
    exit 1
}

# --- Type vocabulary: verify against the owner account, map to real casing ----
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Write-Output 'ERROR|gh CLI not found on PATH - install the GitHub CLI and run gh auth login'
    exit 1
}

$typeResult = Invoke-Gh -Arguments @('api', "repos/$Repo/issue-types")
if ($typeResult.Code -ne 0) {
    Write-Output "ERROR|cannot read issue types for $Repo (gh api): $($typeResult.Output -join ' ')"
    exit 1
}
$typeRows = @()
try {
    $typeRows = @(($typeResult.Output -join "`n") | ConvertFrom-Json)
}
catch {
    Write-Output "ERROR|issue-type response for $Repo is not JSON: $($typeResult.Output -join ' ')"
    exit 1
}
$typeNames = @($typeRows | ForEach-Object { [string]$_.name })
$typeDisplay = @($typeNames | Where-Object { $_.ToLowerInvariant() -eq $Type } | Select-Object -First 1)
if ($typeDisplay.Count -eq 0) {
    Write-Output "ERROR|issue type '$Type' does not exist on the $Repo owner account (available: $($typeNames -join ', ')) - provision it with the issue-tracking skill's -Apply"
    exit 1
}
$typeDisplayName = $typeDisplay[0]

# --- Dedupe before anything is created ---------------------------------------
$listResult = Invoke-Gh -Arguments @('issue', 'list', '--repo', $Repo, '--state', 'all', '--limit', '300', '--json', 'number,title,state,issueType')
if ($listResult.Code -eq 0) {
    $existing = @()
    try { $existing = @(($listResult.Output -join "`n") | ConvertFrom-Json) } catch { $existing = @() }
    foreach ($issue in $existing) {
        if ($null -eq $issue) { continue }
        $candidate = ConvertTo-NormalizedTitle -Value ([string]$issue.title)
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $sameTitle = $candidate -eq $normalizedTarget
        # Near-duplicate: one title contains the other and they are close in
        # length. A loose "starts with [skill]" rule would suppress every
        # unrelated defect in the busiest skill.
        $shorter = [Math]::Min($candidate.Length, $normalizedTarget.Length)
        $longer = [Math]::Max($candidate.Length, $normalizedTarget.Length)
        $contained = $shorter -gt 10 -and ($candidate.Contains($normalizedTarget) -or $normalizedTarget.Contains($candidate))
        if ($sameTitle -or ($contained -and ($shorter / $longer) -ge 0.75)) {
            Write-Output "DUPLICATE|$($issue.number)|$($issue.title)"
            Write-Output 'ERROR|a matching issue already exists - comment on it instead of filing a duplicate (rephrase the title if this is a different defect)'
            exit 1
        }
    }
}
else {
    Write-Output "WARN|dedupe lookup failed (gh issue list): $($listResult.Output -join ' ')"
}

# --- Theme parent: verify the parent carries the Theme type -------------------
if ($Type -ne 'theme') {
    if ($Theme -gt 0) {
        $parentView = Invoke-Gh -Arguments @('issue', 'view', "$Theme", '--repo', $Repo, '--json', 'number,title,issueType')
        if ($parentView.Code -ne 0) {
            Write-Output "ERROR|theme #$Theme not found in $Repo"
            exit 1
        }
        $parent = $null
        try { $parent = ($parentView.Output -join "`n") | ConvertFrom-Json } catch { $parent = $null }
        $parentType = ''
        if ($null -ne $parent -and $null -ne $parent.issueType -and $null -ne $parent.issueType.name) {
            $parentType = [string]$parent.issueType.name
        }
        if ($parentType.ToLowerInvariant() -ne 'theme') {
            Write-Output "ERROR|#$Theme is not a theme issue (type='$parentType') - parent it to an issue with the Theme type"
            exit 1
        }
        $parentNumber = $Theme
    }
    else {
        Write-Output 'WARN|filing without a theme parent (-AllowUnparented) - the upstream tree will refuse to place this issue until one is set'
    }
}

# --- Compose the body --------------------------------------------------------
$titleText = $Title.Trim()
if (-not $titleText.StartsWith("[$Skill]")) { $titleText = "[$Skill] $titleText" }

$body = [System.Text.StringBuilder]::new()
[void]$body.AppendLine('## Summary')
[void]$body.AppendLine()
[void]$body.AppendLine(($Summary.Trim()))
[void]$body.AppendLine()
[void]$body.AppendLine('## Acceptance Criteria')
[void]$body.AppendLine()
foreach ($item in $written) {
    $line = $item.Trim()
    if ($line -notmatch '^[-*]\s*\[[ xX]\]') { $line = "- [ ] $line" }
    [void]$body.AppendLine($line)
}
[void]$body.AppendLine()
[void]$body.AppendLine('## Notes')
[void]$body.AppendLine()
[void]$body.AppendLine('Evidence:')
if (-not [string]::IsNullOrWhiteSpace($Command)) { [void]$body.AppendLine("- command: ``$($Command.Trim())``") }
if (-not [string]::IsNullOrWhiteSpace($Observed)) { [void]$body.AppendLine("- observed: $($Observed.Trim())") }
if (-not [string]::IsNullOrWhiteSpace($Expected)) { [void]$body.AppendLine("- expected: $($Expected.Trim())") }
[void]$body.AppendLine("- skill: ``$Skill``")
[void]$body.AppendLine("- reported via: refine-copilot-fc (consumer mode)")

$bodyFile = Join-Path ([System.IO.Path]::GetTempPath()) ("refine-fc-$Skill-" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.md')
[System.IO.File]::WriteAllText($bodyFile, $body.ToString().Replace("`r`n", "`n"))
Write-Output "BODY|$bodyFile"

$createArgs = @('issue', 'create', '--repo', $Repo, '--title', $titleText, '--body-file', $bodyFile, '--type', $typeDisplayName, '--label', "priority:$Priority")
if ($parentNumber -gt 0) { $createArgs += @('--parent', "$parentNumber") }

if ($DryRun) {
    $rendered = @($createArgs | ForEach-Object { if ($_ -match '\s') { "'$_'" } else { $_ } })
    $preview = 'gh ' + ($rendered -join ' ')
    Write-Output "COMMAND|$preview"
    Write-Output 'DRY-RUN|nothing created; re-run without -DryRun to file'
    exit 0
}

# --- Priority label must exist before create ---------------------------------
$labelList = Invoke-Gh -Arguments @('label', 'list', '--repo', $Repo, '--limit', '200', '--json', 'name')
$labelNames = @()
if ($labelList.Code -eq 0) {
    try { $labelNames = @((($labelList.Output -join "`n") | ConvertFrom-Json) | ForEach-Object { [string]$_.name }) } catch { $labelNames = @() }
}
$priorityLabel = "priority:$Priority"
if (-not ($labelNames -contains $priorityLabel)) {
    $colors = @{ P0 = 'b60205'; P1 = 'd93f0b'; P2 = 'fbca04'; P3 = '0e8a16' }
    $createLabel = Invoke-Gh -Arguments @('label', 'create', $priorityLabel, '--repo', $Repo, '--color', $colors[$Priority], '--description', "Priority $Priority (upstream issue tree sort key)")
    if ($createLabel.Code -ne 0) {
        Write-Output "WARN|could not create label '$priorityLabel': $($createLabel.Output -join ' ')"
    }
}

$created = Invoke-Gh -Arguments $createArgs
if ($created.Code -ne 0) {
    Write-Output "ERROR|gh issue create failed: $($created.Output -join ' ')"
    exit 1
}
$url = @($created.Output | Where-Object { $_ -match '^https?://' } | Select-Object -First 1)
if ($url.Count -eq 0) {
    Write-Output "ERROR|gh issue create returned no URL: $($created.Output -join ' ')"
    exit 1
}
$number = 0
if ($url[0] -match '/(\d+)$') { $number = [int]$Matches[1] }
Write-Output "ISSUE|$($url[0])|$number"
Write-Output "BODYFILE|$bodyFile"
exit 0
