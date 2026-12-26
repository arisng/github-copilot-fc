#Requires -Version 7.0
<#
.SYNOPSIS
    Print the effective worktree conventions: repo manifest merged over skill defaults.

.PARAMETER RepoRoot
    Repository root to inspect. Defaults to the git root of the current directory.

.PARAMETER ManifestPath
    Explicit manifest path. Overrides WORKTREE_CONVENTIONS_MANIFEST and the default
    .worktree-conventions.json at the repository root.

.EXAMPLE
    pwsh ~/.agents/skills/git-worktree/scripts/Get-WorktreeConventions.ps1
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$loaded.Conventions | ConvertTo-Json -Depth 20
