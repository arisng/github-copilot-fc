<#
.SYNOPSIS
    Bump metadata.version of a skill in the factory clone (patch | minor | major).

.DESCRIPTION
    Step 2 of the refine-copilot-fc skill, author mode. The factory gate
    (scripts/check_skill_version_bump.py) fails a commit whose changed
    skills/<name>/ carries an unchanged version, so a forgotten bump is caught -
    but only after the edit. This script does the bump deterministically and
    refuses the three ways it goes wrong: no metadata.version, a non-semver
    value, and a downgrade.

    Only the version line is rewritten; the rest of the file is byte-preserved
    (line endings included - the worktree may be CRLF while the blob is LF).

    Output rows on stdout:
        VERSION|<skill>|<old>|<new>
        STATE|<skill>|unchanged|<old>        -Bump patch on a pre-release keeps it
        ERROR|<message>                      exit 1
    Exit codes: 0 written (or no-op), 1 error.

.PARAMETER Skill
    Skill folder name under the clone's skills/. Required.

.PARAMETER FactoryPath
    Factory clone root. Default: resolved by Resolve-FactoryClone.ps1.

.PARAMETER Bump
    patch | minor | major. Default patch.

.PARAMETER Set
    Explicit target version (overrides -Bump). Refuses a value <= current.

.EXAMPLE
    pwsh ~/.agents/skills/refine-copilot-fc/scripts/Set-SkillVersionBump.ps1 -Skill d2
.EXAMPLE
    pwsh scripts/Set-SkillVersionBump.ps1 -Skill d2 -FactoryPath C:\Workplace\Agents\github-copilot-fc -Bump minor
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Skill,

    [string]$FactoryPath,

    [ValidateSet('patch', 'minor', 'major')]
    [string]$Bump = 'patch',

    [string]$Set
)

$ErrorActionPreference = 'Stop'

function ConvertTo-Semver {
    param([string]$Value)
    $m = [regex]::Match($Value, '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?$')
    if (-not $m.Success) { return $null }
    return [pscustomobject]@{
        Major = [int]$m.Groups[1].Value
        Minor = [int]$m.Groups[2].Value
        Patch = [int]$m.Groups[3].Value
        Pre   = if ($m.Groups[4].Success) { $m.Groups[4].Value } else { $null }
    }
}

function Get-BumpedVersion {
    param([pscustomobject]$Current, [string]$Kind)
    if ($null -ne $Current.Pre) {
        # A prerelease moves to its release: 1.2.3-beta -> 1.2.3. That is the
        # correct next step and it is not a downgrade.
        return "$($Current.Major).$($Current.Minor).$($Current.Patch)"
    }
    switch ($Kind) {
        'major' { return "$($Current.Major + 1).0.0" }
        'minor' { return "$($Current.Major).$($Current.Minor + 1).0" }
        default { return "$($Current.Major).$($Current.Minor).$($Current.Patch + 1)" }
    }
}

function Test-VersionOrder {
    # 1 when New > Old, -1 when lower, 0 when equal (prerelease < release).
    param([pscustomobject]$New, [pscustomobject]$Old)
    $a = @($New.Major, $New.Minor, $New.Patch)
    $b = @($Old.Major, $Old.Minor, $Old.Patch)
    for ($i = 0; $i -lt 3; $i++) {
        if ($a[$i] -ne $b[$i]) { return $(if ($a[$i] -gt $b[$i]) { 1 } else { -1 }) }
    }
    if ($null -eq $New.Pre -and $null -eq $Old.Pre) { return 0 }
    if ($null -eq $New.Pre) { return 1 }
    if ($null -eq $Old.Pre) { return -1 }
    if ($New.Pre -eq $Old.Pre) { return 0 }
    return $(if ([string]::CompareOrdinal($New.Pre, $Old.Pre) -gt 0) { 1 } else { -1 })
}

if ([string]::IsNullOrWhiteSpace($FactoryPath)) {
    $resolver = Join-Path $PSScriptRoot 'Resolve-FactoryClone.ps1'
    $rows = @(& $resolver 2>&1 | ForEach-Object { "$_" })
    $factoryRow = @($rows | Where-Object { $_ -like 'FACTORY|*' } | Select-Object -First 1)
    if ($factoryRow.Count -eq 0 -or $factoryRow[0] -like 'FACTORY|none|*') {
        Write-Output "ERROR|no factory clone resolved - pass -FactoryPath (resolver said: $($factoryRow -join ' '))"
        exit 1
    }
    $FactoryPath = $factoryRow[0].Split('|')[1]
}

$skillFile = Join-Path $FactoryPath (Join-Path (Join-Path 'skills' $Skill) 'SKILL.md')
if (-not (Test-Path -LiteralPath $skillFile)) {
    Write-Output "ERROR|skill '$Skill' not found in the factory clone ($skillFile)"
    exit 1
}

# Read/write as raw text: a CRLF worktree must stay CRLF, an LF blob must stay LF.
$text = [System.IO.File]::ReadAllText($skillFile)
$usesCrlf = $text.Contains("`r`n")
$fmMatch = [regex]::Match($text, '(?s)^---[ \t]*\r?\n(.*?)\r?\n---')
if (-not $fmMatch.Success) {
    Write-Output "ERROR|$skillFile has no YAML frontmatter"
    exit 1
}
$frontmatter = $fmMatch.Groups[1]
$metaMatch = [regex]::Match($frontmatter, '(?ms)^metadata:[ \t]*\r?\n((?:[ \t]+.*(?:\r?\n|$))+)')
if (-not $metaMatch.Success) {
    Write-Output "ERROR|$skillFile has no metadata block - add metadata.version first"
    exit 1
}
$metaBlock = $metaMatch.Groups[1].Value

# Match the version line INSIDE the metadata block only: a legacy top-level
# `version:` key must not be rewritten.
$versionMatch = [regex]::Match($metaBlock, '(?m)^([ \t]+)(version:[ \t]*)(["'']?)([^"''\r\n#]+?)(["'']?)[ \t]*(?=\r?$)')
if (-not $versionMatch.Success) {
    Write-Output "ERROR|$skillFile metadata block has no version - add metadata.version (semver) first"
    exit 1
}

$oldVersion = $versionMatch.Groups[4].Value.Trim()
$current = ConvertTo-Semver -Value $oldVersion
if ($null -eq $current) {
    Write-Output "ERROR|$skillFile metadata.version '$oldVersion' is not semver (MAJOR.MINOR.PATCH)"
    exit 1
}

if (-not [string]::IsNullOrWhiteSpace($Set)) {
    $target = ConvertTo-Semver -Value $Set
    if ($null -eq $target) {
        Write-Output "ERROR|-Set value '$Set' is not semver"
        exit 1
    }
    $newVersion = $Set
}
else {
    $newVersion = Get-BumpedVersion -Current $current -Kind $Bump
}

$targetVersion = ConvertTo-Semver -Value $newVersion
$order = Test-VersionOrder -New $targetVersion -Old $current
if ($order -lt 0) {
    Write-Output "ERROR|refusing a downgrade for '$Skill': $oldVersion -> $newVersion"
    exit 1
}
if ($order -eq 0) {
    Write-Output "STATE|$Skill|unchanged|$oldVersion"
    exit 0
}

$newLine = "$($versionMatch.Groups[1].Value)$($versionMatch.Groups[2].Value)$($versionMatch.Groups[3].Value)$newVersion$($versionMatch.Groups[5].Value)"
$metaStart = $fmMatch.Groups[1].Index + $metaMatch.Groups[1].Index
$absoluteIndex = $metaStart + $versionMatch.Index
$newText = $text.Substring(0, $absoluteIndex) + $newLine + $text.Substring($absoluteIndex + $versionMatch.Length)
if ($usesCrlf -and -not $newText.Contains("`r`n")) {
    Write-Output 'ERROR|refusing to write - line endings were converted to LF mid-file'
    exit 1
}
[System.IO.File]::WriteAllText($skillFile, $newText)
Write-Output "VERSION|$Skill|$oldVersion|$newVersion"
exit 0
