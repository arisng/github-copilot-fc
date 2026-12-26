#Requires -Version 7.0
<#
.SYNOPSIS
    Refuse a commit made from a worktree the session did not create.

.DESCRIPTION
    The guard is opt-in per session: it reads the expected-worktree environment
    variable from the effective conventions manifest (default EXPECTED_WORKTREE)
    and compares it with the current worktree root. Unset means unguarded, so
    ordinary human commits are unaffected. The bypass variable and its accepted
    value also come from the manifest.

.PARAMETER RepoRoot
    Repository root. Defaults to the current directory's git root.

.PARAMETER ManifestPath
    Explicit conventions manifest path.

.EXAMPLE
    $env:EXPECTED_WORKTREE = '<absolute worktree path>'
    git commit -m "feat(x): ..."
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$expectedEnv = [string]$conv.guards.identityEnv
$bypassEnv = [string]$conv.guards.identityBypassEnv
$bypassValue = [string]$conv.guards.identityBypassValue

$expected = [Environment]::GetEnvironmentVariable($expectedEnv)
if ([string]::IsNullOrWhiteSpace($expected)) {
    Write-Host "worktree-identity: $expectedEnv is not set; skipping guard."
    exit 0
}

if ([Environment]::GetEnvironmentVariable($bypassEnv) -eq $bypassValue) {
    Write-Warning "worktree-identity: bypassed with $bypassEnv=$bypassValue (expected '$expected')."
    exit 0
}

$rootResult = Invoke-WorktreeGit -WorkingDirectory (Get-Location).Path -Arguments @('rev-parse', '--show-toplevel') -AllowFailure
if ($rootResult.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($rootResult.Text)) {
    Write-Warning 'worktree-identity: not inside a git work tree; skipping guard.'
    exit 0
}
$root = [IO.Path]::GetFullPath($rootResult.Text.Trim()).TrimEnd('\', '/')

$comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$expectedTrimmed = $expected.Trim().TrimEnd('\', '/')
$expectedFull = if ([IO.Path]::IsPathRooted($expectedTrimmed)) { [IO.Path]::GetFullPath($expectedTrimmed) } else { $expectedTrimmed }
$separator = [IO.Path]::DirectorySeparatorChar

$accepted = $root.Equals([IO.Path]::GetFullPath($expectedTrimmed), $comparison) -or
    $root.EndsWith([IO.Path]::DirectorySeparatorChar + $expectedTrimmed.TrimStart('\', '/'), $comparison) -or
    ($root.EndsWith($expectedTrimmed, $comparison) -and $expectedTrimmed -notmatch '[/\\]' -and
        ($root.Length -eq $expectedTrimmed.Length -or $root[$root.Length - $expectedTrimmed.Length - 1] -in @('\', '/')))

if ($accepted) {
    Write-Host "worktree-identity: OK ($root)"
    exit 0
}

Write-Host ''
Write-Host 'worktree-identity: REJECTED' -ForegroundColor Red
Write-Host "  expected: $expected"
Write-Host "  actual:   $root"
Write-Host '  This session is committing from a worktree it did not create.'
Write-Host "  Create your own: $($conv.guards.creationHint)"
Write-Host "  Deliberate bypass: $bypassEnv=$bypassValue git commit ..."
exit 1
