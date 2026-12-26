#Requires -Version 7.0
<#
.SYNOPSIS
    Resolve directory locks blocking worktree removal on Windows.

.PARAMETER Path
    Directory whose locking processes are diagnosed.

.PARAMETER StopProcess
    Stop only the processes reported as locking the path.

.PARAMETER RemovePath
    Remove the directory tree after resolving locks.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string]$Path,

    [switch]$StopProcess,

    [switch]$RemovePath,
    [string]$RepoRoot,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')
$null = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath

$target = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
if (-not $IsWindows) {
    throw 'Directory lock resolution via Sysinternals Handle is only implemented on Windows.'
}

$handleCandidates = @(
    (Get-Command handle64 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
    (Get-Command handle -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
    (Join-Path $HOME 'AppData/Local/Microsoft/WinGet/Packages/Microsoft.Sysinternals.Handle_Microsoft.Winget.Source_8wekyb3d8bbwe/handle64.exe')
) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
$handlePath = $handleCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $handlePath) {
    throw 'Sysinternals Handle was not found. Install it with: winget install --id Microsoft.Sysinternals.Handle -e --accept-package-agreements --accept-source-agreements'
}

$output = & $handlePath -accepteula $target 2>&1
if ($LASTEXITCODE -ne 0 -and -not ($output -match 'No matching handles found')) {
    throw (($output | Out-String).Trim())
}

$lockers = @()
$pattern = '^(?<name>.+?)\s+pid:\s+(?<pid>\d+)\s+type:\s+(?<type>\S+)\s+\S+:\s+(?<path>.+)$'
foreach ($line in $output) {
    $text = "$line"
    if ($text -match $pattern) {
        $lockers += [pscustomobject]@{
            ProcessName = $Matches['name'].Trim()
            ProcessId = [int]$Matches['pid']
            HandleType = $Matches['type']
            LockedPath = $Matches['path'].Trim()
        }
    }
}

if ($lockers.Count -eq 0) {
    Write-Output "No locking processes found for '$target'."
}
else {
    Write-Output "Lockers for '$target':"
    $lockers | ForEach-Object { Write-Output ("  {0} pid={1} type={2} path={3}" -f $_.ProcessName, $_.ProcessId, $_.HandleType, $_.LockedPath) }
}

if ($StopProcess) {
    foreach ($locker in ($lockers | Select-Object -ExpandProperty ProcessId -Unique)) {
        if ($locker -eq $PID) { continue }
        if ($PSCmdlet.ShouldProcess($target, "Stop locking process $locker")) {
            Stop-Process -Id $locker -Force -ErrorAction SilentlyContinue
        }
    }
}

if ($RemovePath) {
    if ($PSCmdlet.ShouldProcess($target, 'Remove directory tree')) {
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
