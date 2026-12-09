# Compare the documented manifest keys against the keys the writer emits.
#
# The defect this guards (retro 2026-11-30): a manifest key ships in code but
# never reaches the documented table, or the doc promises a key no script
# writes - the consumer then cannot discover a supported field, or configures
# one that silently does nothing. e3434bb added `themeRealms` to the writer and
# the table but left SKILL.md silent, and no gate compared any of the three.
#
# SKILL.md is deliberately not compared: it delegates the key table by
# reference (step 0 points at manifest-schema.md), so nine documented keys
# legitimately never appear in its prose. The two machine-readable sources are
# the comparable pair.
#
# Output: one [PASS]/[FAIL] line per verdict; exit 1 on any FAIL.
[CmdletBinding()]
param(
    [string]$RepoRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..' '..')).Path
}
$repoRoot = (Resolve-Path $RepoRoot).Path

$manifestDoc = Join-Path $repoRoot 'skills' 'issue-tracking' 'references' 'manifest-schema.md'
$initScript = Join-Path $repoRoot 'skills' 'issue-tracking' 'scripts' 'issue-tracker-init.ps1'

if (-not (Test-Path -LiteralPath $manifestDoc)) {
    "[FAIL] manifest: missing skills/issue-tracking/references/manifest-schema.md"
    exit 1
}
if (-not (Test-Path -LiteralPath $initScript)) {
    "[FAIL] manifest: missing skills/issue-tracking/scripts/issue-tracker-init.ps1"
    exit 1
}

$docText = Get-Content -LiteralPath $manifestDoc -Raw -Encoding utf8
# Scope to `## Fields`: the doc's other tables (tracker routes, bootstrap
# inference) also open rows with a backticked cell, and reading them reported
# tracker values such as `github` as if they were keys.
$fieldsMatch = [regex]::Match($docText, '(?ms)^##\s+Fields\s*$(.*?)(?=^##\s)')
if (-not $fieldsMatch.Success) {
    "[FAIL] manifest: manifest-schema.md has no '## Fields' section to compare against"
    exit 1
}

$docKeys = [System.Collections.Generic.List[string]]::new()
foreach ($m in [regex]::Matches($fieldsMatch.Groups[1].Value, '(?m)^\|\s*`([A-Za-z][A-Za-z0-9]*)`\s*\|')) {
    if (-not $docKeys.Contains($m.Groups[1].Value)) { $docKeys.Add($m.Groups[1].Value) }
}

$codeText = Get-Content -LiteralPath $initScript -Raw -Encoding utf8
$codeKeys = [System.Collections.Generic.List[string]]::new()
foreach ($m in [regex]::Matches($codeText, "Add-Json(?:StringArray|Object|ObjectArray)?Pair\s+-Key\s+'([A-Za-z][A-Za-z0-9]*)'")) {
    if (-not $codeKeys.Contains($m.Groups[1].Value)) { $codeKeys.Add($m.Groups[1].Value) }
}

$fail = $false
foreach ($key in $codeKeys) {
    if ($docKeys -notcontains $key) {
        "[FAIL] manifest: manifest key '$key' is written by issue-tracker-init.ps1 but missing from the manifest-schema.md key table"
        $fail = $true
    }
}
foreach ($key in $docKeys) {
    if ($codeKeys -notcontains $key) {
        "[FAIL] manifest: manifest key '$key' is documented in manifest-schema.md but never written by issue-tracker-init.ps1"
        $fail = $true
    }
}

if ($fail) {
    "[FAIL] manifest: documented keys and writer emissions disagree"
    exit 1
}

"[PASS] manifest: $($docKeys.Count) documented manifest key(s) match the writer's emissions"
exit 0
