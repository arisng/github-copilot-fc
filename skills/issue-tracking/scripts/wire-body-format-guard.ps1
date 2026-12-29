<#
.SYNOPSIS
    Deterministically wires the issue-tracking issue-body format guard into a consumer repo's hooks.
.DESCRIPTION
    The shared issue-body line-structure rule (references/issue-templates.md)
    is enforced at the tool edge by a preToolUse hook: an issue body keeps its
    markdown line structure. This script installs a managed, byte-identical
    copy of issue-body-format-guard.ps1 at
    .github/hooks/issue-body-format-guard.ps1 and registers it in
    .github/hooks/hooks.json for the powershell tool (matcher ^powershell$,
    timeoutSec 30). Existing hooks and their registrations are preserved;
    re-running is idempotent.

    It is called by issue-tracker-init.ps1 -Apply on first use and is the
    upgrade path for a repo bootstrapped before the rule landed or whose
    skill copy was just refreshed: -Check reports STALE when the wired copy
    differs from this skill's script (or the registration is stale), and -Apply
    refreshes it.

    Scope: tracker github only. Exit codes: 0 wired/ok/skipped, 1 missing or
    stale, 2 unreadable input.
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-body-format-guard.ps1 -Apply
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/wire-body-format-guard.ps1 -Check
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Check,
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'
if ($Apply -and $Check) { 'wire-body-format-guard: pass either -Apply or -Check'; exit 2 }
if (-not $Apply -and -not $Check) { 'wire-body-format-guard: pass -Apply or -Check'; exit 2 }

$root = if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    (Get-Location).Path
}
elseif ([System.IO.Path]::IsPathRooted($RepoRoot)) { $RepoRoot }
else { Join-Path (Get-Location).Path $RepoRoot }

$manifestRel = '.issues/issue-tracker.json'
$manifestPath = Join-Path -Path $root -ChildPath $manifestRel
if (-not (Test-Path -LiteralPath $manifestPath)) {
    "wire-body-format-guard: ERROR manifest missing at $manifestRel - run issue-tracker-init.ps1 -Apply first"
    exit 2
}
try { $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { "wire-body-format-guard: ERROR $manifestRel is not valid JSON"; exit 2 }
if (([string]$manifest.tracker) -ine 'github') {
    "wire-body-format-guard: SKIP (tracker=$([string]$manifest.tracker); github tracker required)"
    exit 0
}

$hookRel = '.github/hooks/issue-body-format-guard.ps1'
$hookPath = Join-Path -Path $root -ChildPath $hookRel
$hooksJsonRel = '.github/hooks/hooks.json'
$hooksJsonPath = Join-Path -Path $root -ChildPath $hooksJsonRel
$hookCommand = 'pwsh -NoProfile -File .github/hooks/issue-body-format-guard.ps1'

$sourceGuard = Join-Path -Path $PSScriptRoot -ChildPath 'issue-body-format-guard.ps1'
if (-not (Test-Path -LiteralPath $sourceGuard)) {
    'wire-body-format-guard: ERROR bundled issue-body-format-guard.ps1 missing beside this script'
    exit 2
}
$guardSourceText = [System.IO.File]::ReadAllText($sourceGuard)

function ConvertTo-LfText {
    param([string]$Text)
    return ($Text -replace "`r`n", "`n")
}

function Test-IsOurEntry {
    param($Entry)
    if ($Entry -isnot [System.Collections.IDictionary]) { return $false }
    return ([string]$Entry['powershell'] -match 'issue-body-format-guard\.ps1')
}

function Test-CanonicalEntry {
    param($Entry)
    if ($Entry -isnot [System.Collections.IDictionary]) { return $false }
    if ([string]$Entry['type'] -cne 'command') { return $false }
    if ([string]$Entry['powershell'] -cne $hookCommand) { return $false }
    if ([string]$Entry['matcher'] -cne '^powershell$') { return $false }
    if ($null -eq $Entry['timeoutSec']) { return $false }
    return ([int]$Entry['timeoutSec'] -eq 30)
}

$hadHooksFile = Test-Path -LiteralPath $hooksJsonPath
$document = $null
if ($hadHooksFile) {
    try {
        $hooksText = Get-Content -LiteralPath $hooksJsonPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($hooksText)) { throw 'empty hooks.json' }
        $document = $hooksText | ConvertFrom-Json -AsHashtable
    }
    catch { "wire-body-format-guard: ERROR $hooksJsonRel is not valid JSON"; exit 2 }
    if ($document -isnot [System.Collections.IDictionary]) {
        "wire-body-format-guard: ERROR $hooksJsonRel must contain a JSON object"
        exit 2
    }
}

function Get-PreToolUseEntries {
    param($Document)
    if ($Document -isnot [System.Collections.IDictionary]) { return @() }
    if (-not $Document.Contains('hooks') -or $Document['hooks'] -isnot [System.Collections.IDictionary]) { return @() }
    $hooks = $Document['hooks']
    if (-not $hooks.Contains('preToolUse')) { return @() }
    $pre = $hooks['preToolUse']
    if ($null -eq $pre) { return @() }
    return @($pre)
}

if ($Check) {
    $problems = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-Path -LiteralPath $hookPath)) {
        $problems.Add("MISSING $hookRel (run wire-body-format-guard.ps1 -Apply)")
    }
    else {
        $wiredText = [System.IO.File]::ReadAllText($hookPath)
        if ((ConvertTo-LfText -Text $wiredText) -cne (ConvertTo-LfText -Text $guardSourceText)) {
            $problems.Add("STALE $hookRel (wired copy differs from this skill's issue-body-format-guard.ps1 - run wire-body-format-guard.ps1 -Apply)")
        }
    }
    if (-not $hadHooksFile) {
        $problems.Add("MISSING registration in $hooksJsonRel (run wire-body-format-guard.ps1 -Apply)")
    }
    else {
        $entries = @(Get-PreToolUseEntries -Document $document)
        $ours = @($entries | Where-Object { Test-IsOurEntry -Entry $_ })
        if ($ours.Count -eq 0) {
            $problems.Add("MISSING registration in $hooksJsonRel (run wire-body-format-guard.ps1 -Apply)")
        }
        elseif ($ours.Count -ne 1 -or -not (Test-CanonicalEntry -Entry $ours[0])) {
            $problems.Add("STALE registration in $hooksJsonRel (run wire-body-format-guard.ps1 -Apply)")
        }
    }
    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) { "wire-body-format-guard: $problem" }
        exit 1
    }
    "wire-body-format-guard: OK $hookRel and its registration in $hooksJsonRel"
    exit 0
}

$wroteGuard = $false
$hookDir = Split-Path -Parent $hookPath
if (-not (Test-Path -LiteralPath $hookDir)) { New-Item -ItemType Directory -Path $hookDir -Force | Out-Null }
if (-not (Test-Path -LiteralPath $hookPath)) {
    $wroteGuard = $true
}
else {
    $wiredText = [System.IO.File]::ReadAllText($hookPath)
    if ((ConvertTo-LfText -Text $wiredText) -cne (ConvertTo-LfText -Text $guardSourceText)) { $wroteGuard = $true }
}
if ($wroteGuard) {
    [System.IO.File]::WriteAllText($hookPath, $guardSourceText, [System.Text.UTF8Encoding]::new($false))
}

$wroteHooksJson = $false
if ($null -eq $document) {
    $document = [ordered]@{ version = 1; hooks = [ordered]@{ preToolUse = @() } }
    $wroteHooksJson = $true
}
if (-not $document.Contains('hooks') -or $document['hooks'] -isnot [System.Collections.IDictionary]) {
    $document['hooks'] = [ordered]@{ preToolUse = @() }
    $wroteHooksJson = $true
}
$hooks = $document['hooks']
$entries = @(Get-PreToolUseEntries -Document $document)
$ours = @($entries | Where-Object { Test-IsOurEntry -Entry $_ })
if (-not ($ours.Count -eq 1 -and (Test-CanonicalEntry -Entry $ours[0]))) {
    $kept = @($entries | Where-Object { -not (Test-IsOurEntry -Entry $_) })
    $canonicalEntry = [ordered]@{
        type       = 'command'
        powershell = $hookCommand
        matcher    = '^powershell$'
        timeoutSec = 30
    }
    $hooks['preToolUse'] = @($kept + $canonicalEntry)
    $wroteHooksJson = $true
}
if ($wroteHooksJson) {
    $jsonText = ($document | ConvertTo-Json -Depth 10) + [Environment]::NewLine
    $hooksJsonDir = Split-Path -Parent $hooksJsonPath
    if (-not (Test-Path -LiteralPath $hooksJsonDir)) { New-Item -ItemType Directory -Path $hooksJsonDir -Force | Out-Null }
    [System.IO.File]::WriteAllText($hooksJsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
}

if ($wroteGuard) { "wire-body-format-guard: INSTALLED $hookRel" } else { "wire-body-format-guard: OK $hookRel" }
if ($wroteHooksJson) { "wire-body-format-guard: INSTALLED registration in $hooksJsonRel" } else { "wire-body-format-guard: OK registration in $hooksJsonRel" }
exit 0
