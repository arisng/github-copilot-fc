#Requires -Version 7.0
<#
.SYNOPSIS
    Create or report the repo's worktree conventions manifest without overwriting an existing file.

.PARAMETER RepoRoot
    Repository root. Defaults to the current directory's git root.

.PARAMETER ManifestPath
    Manifest destination. Defaults to .worktree-conventions.json at the repo root.

.PARAMETER PrintOnly
    Print the template without writing it.

.PARAMETER Force
    Overwrite an existing manifest.

.EXAMPLE
    pwsh ~/.agents/skills/git-worktree/scripts/New-WorktreeConventionsManifest.ps1 -PrintOnly
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$RepoRoot,
    [string]$ManifestPath,
    [switch]$PrintOnly,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$destination = $loaded.ManifestPath
$templatePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'assets/worktree-conventions.template.json'
if (-not (Test-Path -LiteralPath $templatePath)) { throw "Template not found: $templatePath" }
$template = Get-Content -LiteralPath $templatePath -Raw -Encoding utf8

if ($PrintOnly) {
    Write-Output $template
    return
}
if ((Test-Path -LiteralPath $destination) -and -not $Force) {
    throw "Manifest already exists at '$destination'. Re-run with -Force to overwrite it."
}
if ($PSCmdlet.ShouldProcess($destination, 'Write worktree conventions manifest')) {
    $parent = Split-Path $destination -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($destination, $template, [Text.UTF8Encoding]::new($false))
    Write-Output "Wrote $destination"
}
