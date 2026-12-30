<#
.SYNOPSIS
    Compare an installed skill against the factory clone's authored copy.

.DESCRIPTION
    Step 1 of the refine-copilot-fc skill. A stale install is not a factory
    defect, so drift must be measured before either patching or filing. The
    comparison hashes every file in both folders after folding CRLF to LF, so
    a line-ending-only difference (a Windows install's CRLF against the clone's
    LF) is not drift, and mtimes are ignored (a checkout resets them).

    Output rows on stdout:
        SKILL|<name>|installed=<version>|factory=<version>
        DRIFT|M|<relative path>    present in both, different content
        DRIFT|A|<relative path>    only in the installed copy
        DRIFT|D|<relative path>    only in the factory copy
        SUMMARY|<n>|<reason>       n = DRIFT row count
                                    0 -> identical (after version normalization)
                                    n -> n file(s) differ
        ERROR|<message>            exit 1

    Exit codes: 0 identical, 1 drift or error, 2 usage/environment error.

.PARAMETER Skill
    Skill folder name (the directory under skills/). Required.

.PARAMETER FactoryPath
    The factory clone root. Default: resolved by Resolve-FactoryClone.ps1.

.PARAMETER InstalledPath
    The installed skill folder. Default: ~/.agents/skills/<Skill>.

.EXAMPLE
    pwsh ~/.agents/skills/refine-copilot-fc/scripts/Get-SkillDrift.ps1 -Skill d2
.EXAMPLE
    pwsh scripts/Get-SkillDrift.ps1 -Skill d2 -FactoryPath C:\Workplace\Agents\github-copilot-fc
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Skill,

    [string]$FactoryPath,

    [string]$InstalledPath
)

$ErrorActionPreference = 'Stop'

function Get-MetadataVersion {
    # Reads metadata.version from the frontmatter without a YAML dependency.
    param([string]$SkillFile)
    if (-not (Test-Path -LiteralPath $SkillFile)) { return '<missing>' }
    $text = [System.IO.File]::ReadAllText($SkillFile)
    if ($text -notmatch '(?ms)^---\s*\r?\n(.*?)\r?\n---') { return '<no frontmatter>' }
    $front = $Matches[1]
    if ($front -notmatch '(?ms)^metadata:\s*\r?\n((?:[ \t]+.*\r?\n?)+)') { return '<unversioned>' }
    $meta = $Matches[1]
    if ($meta -match '(?m)^[ \t]+version:\s*[''"]?([^''"\r\n]+?)[''"]?\s*$') { return $Matches[1].Trim() }
    return '<unversioned>'
}

function Get-NormalizedHash {
    # SHA256 of the file bytes with CR LF pairs folded to LF, so an installed
    # copy written with CRLF line endings matches the clone's LF blob.
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $stream = [System.IO.MemoryStream]::new($bytes.Length)
    try {
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -eq 13 -and ($i + 1) -lt $bytes.Length -and $bytes[$i + 1] -eq 10) {
                continue
            }
            $stream.WriteByte($bytes[$i])
        }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            return [System.Convert]::ToHexString($sha.ComputeHash($stream.ToArray()))
        }
        finally {
            $sha.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
}

function Get-FileHashMap {
    # Relative path -> normalized SHA256, recursively. Hidden files are included:
    # a skill folder ships no .git of its own, but .DS_Store/Thumbs.db must not
    # count as a difference, so OS cruft is filtered by name rather than by
    # dot-prefix.
    param([string]$Root)
    $map = @{}
    if (-not (Test-Path -LiteralPath $Root)) { return $map }
    $rootItem = Get-Item -LiteralPath $Root
    $files = @()
    if ($rootItem.PSIsContainer) {
        $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force -ErrorAction SilentlyContinue)
    }
    else {
        $files = @($rootItem)
    }
    $rootLength = $rootItem.FullName.Length
    foreach ($file in $files) {
        if ($file.Name -in @('.DS_Store', 'Thumbs.db')) { continue }
        if ($file.FullName -match '[/\\](__pycache__|node_modules)[/\\]') { continue }
        if ($file.Name -like '*.pyc') { continue }
        $rel = $file.FullName.Substring($rootLength).TrimStart('\', '/') -replace '\\', '/'
        if ([string]::IsNullOrEmpty($rel)) { continue }
        $map[$rel] = Get-NormalizedHash -Path $file.FullName
    }
    return $map
}

if ([string]::IsNullOrWhiteSpace($FactoryPath)) {
    $resolver = Join-Path $PSScriptRoot 'Resolve-FactoryClone.ps1'
    $rows = @(& $resolver 2>&1 | ForEach-Object { "$_" })
    $factoryRow = @($rows | Where-Object { $_ -like 'FACTORY|*' } | Select-Object -First 1)
    if ($factoryRow.Count -eq 0 -or $factoryRow[0] -like 'FACTORY|none|*') {
        Write-Output "ERROR|no factory clone resolved - pass -FactoryPath (resolver said: $($factoryRow -join ' '))"
        exit 2
    }
    $parts = $factoryRow[0].Split('|')
    $FactoryPath = $parts[1]
}

if ([string]::IsNullOrWhiteSpace($InstalledPath)) {
    $InstalledPath = Join-Path $HOME '.agents' 'skills' $Skill
}

$factorySkill = Join-Path $FactoryPath (Join-Path 'skills' $Skill)
if (-not (Test-Path -LiteralPath $factorySkill)) {
    Write-Output "ERROR|skill '$Skill' not found in the factory clone ($factorySkill)"
    exit 2
}
if (-not (Test-Path -LiteralPath $InstalledPath)) {
    Write-Output "ERROR|installed skill '$Skill' not found ($InstalledPath) - run: npx skills add arisng/github-copilot-fc -g -s $Skill -y"
    exit 2
}

$installedVersion = Get-MetadataVersion -SkillFile (Join-Path $InstalledPath 'SKILL.md')
$factoryVersion = Get-MetadataVersion -SkillFile (Join-Path $factorySkill 'SKILL.md')
Write-Output "SKILL|$Skill|installed=$installedVersion|factory=$factoryVersion"

$installed = Get-FileHashMap -Root $InstalledPath
$factory = Get-FileHashMap -Root $factorySkill

$driftRows = [System.Collections.Generic.List[string]]::new()
foreach ($rel in ($factory.Keys | Sort-Object)) {
    if (-not $installed.ContainsKey($rel)) {
        $driftRows.Add("DRIFT|D|$rel")
    }
    elseif ($installed[$rel] -ne $factory[$rel]) {
        $driftRows.Add("DRIFT|M|$rel")
    }
}
foreach ($rel in ($installed.Keys | Sort-Object)) {
    if (-not $factory.ContainsKey($rel)) {
        $driftRows.Add("DRIFT|A|$rel")
    }
}

foreach ($row in $driftRows) { Write-Output $row }

$count = $driftRows.Count
if ($count -eq 0) {
    if ($installedVersion -ne $factoryVersion) {
        # Byte-identical content but a different parsed version is a parser
        # disagreement, not drift; surface it instead of claiming identical.
        Write-Output "SUMMARY|0|files identical; versions read installed=$installedVersion factory=$factoryVersion"
        exit 0
    }
    Write-Output 'SUMMARY|0|identical'
    exit 0
}
Write-Output "SUMMARY|$count|$count file(s) differ - reinstall before judging the factory"
exit 1
