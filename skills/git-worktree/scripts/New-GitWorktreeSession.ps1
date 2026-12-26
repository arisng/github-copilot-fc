#Requires -Version 7.0
<#
.SYNOPSIS
    Create a new git worktree session using the effective repo conventions.

.DESCRIPTION
    Resolves conventions from the repo manifest (.worktree-conventions.json) merged
    over the skill defaults, derives the branch and sibling worktree folder, fetches
    and cuts a detached worktree from the integration base, mirrors gitignored
    artifacts listed in the include file, optionally bootstraps the worktree, then
    creates the task branch inside it.

.PARAMETER Slug
    Short kebab-case topic used in branch and folder names.

.PARAMETER Mode
    Generic mode (feature, fix, experiment, release, hotfix, bug, task, theme, branch)
    when no GitHub issue type is involved.

.PARAMETER Issue
    Existing GitHub issue whose native type names the branch.

.PARAMETER WorktreeIssue
    Shared-typed issue whose id names a shared worktree folder.

.PARAMETER IssueType
    Fallback type when no issue exists; the id slot uses naming.dateFormat.

.PARAMETER BaseRef
    Integration branch name without remote prefix. Defaults to integrationBranch.

.PARAMETER Branch
    Explicit branch name; overrides branch template resolution.

.PARAMETER WorktreeName
    Explicit folder name below the configured worktree root.

.PARAMETER SessionId
    Optional token appended to the slug for multi-session branches.

.PARAMETER RepoRoot
    Repo root. Defaults to the current directory's git root.

.PARAMETER ManifestPath
    Explicit conventions manifest path.

.PARAMETER GhCmd
    Command used to read native issue types. Overridden by tests.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-z0-9]+(-[a-z0-9]+)*$')]
    [string]$Slug,

    [ValidateSet('feature', 'fix', 'experiment', 'release', 'hotfix', 'bug', 'task', 'theme', 'branch')]
    [string]$Mode,

    [int]$Issue,

    [int]$WorktreeIssue,

    [ValidateSet('feature', 'bug', 'task', 'theme')]
    [string]$IssueType,

    [string]$BaseRef,

    [string]$Branch,

    [string]$WorktreeName,

    [string]$SessionId,

    [string]$RepoRoot,

    [string]$ManifestPath,

    [string]$GhCmd = 'gh',

    [switch]$VerifyBaseline,

    [switch]$RefuseAheadBaseline,

    [switch]$SkipRestore,

    [switch]$SkipBuild,

    [switch]$SkipFetch,

    [switch]$SkipBootstrap
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WorktreeConventions.ps1')

function Get-IssueNativeTypeSlug {
    param(
        [Parameter(Mandatory)][int]$Number,
        [Parameter(Mandatory)][string]$Gh,
        [Parameter(Mandatory)][System.Collections.IDictionary]$IssueTypes
    )

    $raw = & $Gh issue view $Number --json 'issueType,state' 2>&1
    if ($LASTEXITCODE -ne 0) {
        $text = ($raw | ForEach-Object { "$_" }) -join "`n"
        throw "Could not read issue #${Number} from GitHub with '$Gh': $text"
    }
    $text = ($raw | ForEach-Object { "$_" }) -join "`n"
    try { $data = $text | ConvertFrom-Json -AsHashtable }
    catch { throw "Could not parse the GitHub response for issue #${Number}: $text" }

    $typeName = $null
    if ($null -ne $data['issueType'] -and $null -ne $data['issueType']['name']) {
        $typeName = [string]$data['issueType']['name']
    }
    if ([string]::IsNullOrWhiteSpace($typeName)) {
        throw "Issue #$Number has no native issue type. Set one before creating its worktree."
    }
    if (-not $IssueTypes.Contains($typeName)) {
        throw "Issue #$Number has unknown native issue type '$typeName'. Add it to naming.issueTypes in the worktree conventions manifest."
    }
    return ([string]$IssueTypes[$typeName]).ToLowerInvariant()
}

function Get-BaselineWorktreePath {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$Baseline
    )
    $records = Get-WorktreeRecords -RepoRoot $RepositoryRoot
    $match = $records | Where-Object { $_.Branch -eq $Baseline } | Select-Object -First 1
    if ($null -eq $match) { return $null }
    return $match.Path
}

function Assert-BaselineReady {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$Baseline,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Conventions,
        [switch]$RefuseAhead
    )

    if (-not (Test-WorktreeGitRef -RepoRoot $RepositoryRoot -RefName "refs/heads/$Baseline")) {
        throw "Baseline branch '$Baseline' does not exist locally."
    }
    $remote = [string]$Conventions.remote
    if (-not [string]::IsNullOrWhiteSpace($remote)) {
        if (-not (Test-WorktreeGitRef -RepoRoot $RepositoryRoot -RefName "refs/remotes/$remote/$Baseline")) {
            throw "Baseline branch '$Baseline' has no published '$remote/$Baseline'. Push the baseline first."
        }
    }

    if ($Conventions.safety.requireCleanBaselineWorktree -or $VerifyBaseline.IsPresent) {
        $baselineWorktree = Get-BaselineWorktreePath -RepositoryRoot $RepositoryRoot -Baseline $Baseline
        if ($baselineWorktree -and (Test-Path -LiteralPath $baselineWorktree)) {
            $status = Invoke-WorktreeGit -WorkingDirectory $baselineWorktree -Arguments @('status', '--porcelain')
            if (-not [string]::IsNullOrWhiteSpace($status.Text)) {
                Write-Information 'The baseline worktree has uncommitted changes:' -InformationAction Continue
                $status.Lines | ForEach-Object { Write-Information "  $_" -InformationAction Continue }
                throw 'Refusing to cut a worktree from a dirty baseline: the new session would start owning changes it did not make. Commit or revert them first.'
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($remote)) { return }
    $upstream = "$remote/$Baseline"
    $aheadResult = Invoke-WorktreeGit -WorkingDirectory $RepositoryRoot -Arguments @('rev-list', '--count', "$upstream..$Baseline") -AllowFailure
    if ($aheadResult.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($aheadResult.Text)) { return }
    $ahead = [int]$aheadResult.Text
    if ($ahead -le 0) { return }

    $aheadCommits = (Invoke-WorktreeGit -WorkingDirectory $RepositoryRoot -Arguments @('log', '--oneline', "$upstream..$Baseline")).Lines
    if ($RefuseAhead.IsPresent -or $Conventions.safety.refuseAheadBaseline) {
        Write-Information "The baseline carries $ahead commit(s) its upstream does not:" -InformationAction Continue
        $aheadCommits | ForEach-Object { Write-Information "  $_" -InformationAction Continue }
        throw "Refusing to cut a worktree from a baseline ahead of '$upstream'. Push them deliberately, or drop the refusal."
    }
    Write-Information "WARNING: $Baseline is $ahead commit(s) ahead of $upstream. Those commits become part of the new worktree's base." -InformationAction Continue
    $aheadCommits | ForEach-Object { Write-Information "  $_" -InformationAction Continue }
}

function Copy-IncludeArtifacts {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Conventions
    )

    $includeName = [string]$Conventions.includeFile
    if ([string]::IsNullOrWhiteSpace($includeName)) { return }
    $includeFile = Join-Path $RepositoryRoot $includeName
    if (-not (Test-Path -LiteralPath $includeFile)) {
        Write-Verbose "Include file '$includeName' not found at repo root; no gitignored artifacts copied."
        return
    }

    Write-Information "Copying gitignored artifacts listed in $includeName..." -InformationAction Continue
    $copied = 0
    foreach ($line in Get-Content -LiteralPath $includeFile) {
        $entry = $line.Trim()
        if ([string]::IsNullOrEmpty($entry) -or $entry.StartsWith('#')) { continue }
        $isDirectory = $entry.StartsWith('dir:', [StringComparison]::OrdinalIgnoreCase)
        $relative = if ($isDirectory) { $entry.Substring(4).Trim() } else { $entry }
        if ([string]::IsNullOrWhiteSpace($relative) -or [IO.Path]::IsPathRooted($relative) -or $relative -match '(^|[/\\])\.\.([/\\]|$)') {
            throw "Invalid include path '$entry' in '$includeName': paths must be relative to the repo root and must not contain '..'."
        }
        $relativeNormalized = $relative.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $source = Join-Path $RepositoryRoot $relativeNormalized
        $destination = Join-Path $TargetPath $relativeNormalized
        if (-not (Test-Path -LiteralPath $source)) {
            if (-not $PSCmdlet.ShouldProcess($source, 'Check gitignored include source (missing)')) { continue }
            Write-Warning "Gitignored source not found, skipping: $source"
            continue
        }
        if ($isDirectory) {
            if ($PSCmdlet.ShouldProcess($destination, "Mirror gitignored directory '$relative'")) {
                $null = New-Item -ItemType Directory -Path $destination -Force
                Copy-Item -Path (Join-Path $source '*') -Destination $destination -Recurse -Force
                $count = @(Get-ChildItem -Path $destination -Recurse -File).Count
                Write-Information "  Mirrored: $relative ($count file(s))" -InformationAction Continue
                $copied++
            }
        }
        else {
            if ($PSCmdlet.ShouldProcess($destination, "Copy gitignored file '$relative'")) {
                $parent = Split-Path $destination -Parent
                if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
                Copy-Item -LiteralPath $source -Destination $destination -Force
                Write-Information "  Copied : $relative" -InformationAction Continue
                $copied++
            }
        }
    }
    if ($copied -eq 0) { Write-Verbose 'No gitignored artifacts were copied.' }
}

function Invoke-BootstrapStep {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$CommandText,
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$LogPath
    )

    if ([string]::IsNullOrWhiteSpace($CommandText)) { return $false }
    if (-not $PSCmdlet.ShouldProcess($TargetPath, $Label)) { return $false }
    Write-Information "Running $Label (log: $LogPath)..." -InformationAction Continue
    $logDirectory = Split-Path $LogPath -Parent
    if ($logDirectory -and -not (Test-Path -LiteralPath $logDirectory)) { $null = New-Item -ItemType Directory -Path $logDirectory -Force }
    Push-Location $TargetPath
    try {
        $global:LASTEXITCODE = 0
        & pwsh -NoProfile -NonInteractive -Command $CommandText *> $LogPath
        $code = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($code -ne 0) {
        if (Test-Path -LiteralPath $LogPath) { Get-Content -LiteralPath $LogPath -Tail 30 | Write-Information -InformationAction Continue }
        throw "$Label failed (exit $code; full log: $LogPath)."
    }
    return $true
}

$loaded = Get-WorktreeConventions -RepoRoot $RepoRoot -ManifestPath $ManifestPath
$conv = $loaded.Conventions
$repo = $loaded.RepoRoot
$naming = $conv.naming

$hasIssue = $PSBoundParameters.ContainsKey('Issue')
$hasWorktreeIssue = $PSBoundParameters.ContainsKey('WorktreeIssue')
$hasIssueType = $PSBoundParameters.ContainsKey('IssueType')
$hasBranch = $PSBoundParameters.ContainsKey('Branch') -and -not [string]::IsNullOrWhiteSpace($Branch)
$hasMode = $PSBoundParameters.ContainsKey('Mode') -and -not [string]::IsNullOrWhiteSpace($Mode)
$hasBaseRef = $PSBoundParameters.ContainsKey('BaseRef') -and -not [string]::IsNullOrWhiteSpace($BaseRef)

if ($hasIssue -and $Issue -lt 1) { throw '-Issue must be a positive integer.' }
if ($hasWorktreeIssue -and $WorktreeIssue -lt 1) { throw '-WorktreeIssue must be a positive integer.' }
if ($hasIssue -and $hasIssueType) { throw 'Pass either -Issue (the type is read from the issue) or -IssueType, not both.' }
if ($hasWorktreeIssue -and $hasIssueType) { throw 'Pass -WorktreeIssue with -Issue, or alone; it cannot be combined with -IssueType.' }
if ($hasMode -and ($hasIssue -or $hasIssueType -or $hasWorktreeIssue)) { throw '-Mode is for work without an issue type; pass -Issue, -WorktreeIssue, or -IssueType instead.' }
if (-not ($hasIssue -or $hasWorktreeIssue -or $hasIssueType -or $hasBranch -or $hasMode)) {
    throw 'Pass -Issue <n>, -WorktreeIssue <n>, -IssueType <type>, -Mode <mode>, or -Branch <branch>.'
}
if ($Mode -eq 'branch' -and -not $hasBranch) { throw 'Specify -Branch when using -Mode branch.' }

$slugToken = $Slug
$sessionToken = if ([string]::IsNullOrWhiteSpace($SessionId)) { $null } else { ConvertTo-WorktreeToken -Value $SessionId }
if ($sessionToken) { $slugToken = "$slugToken-$sessionToken" }
$today = Get-Date -Format ([string]$naming.dateFormat)

$branchType = $null
$branchId = $null
$sharedType = [string]$naming.sharedType
$worktreeFolder = $null

if ($hasWorktreeIssue) {
    $wiType = Get-IssueNativeTypeSlug -Number $WorktreeIssue -Gh $GhCmd -IssueTypes $naming.issueTypes
    if ($wiType -ne $sharedType) {
        throw "Issue #$WorktreeIssue is '$wiType', not the configured shared type '$sharedType'. -WorktreeIssue must name a shared-type issue."
    }
    $folderValues = @{ type = $sharedType; id = "$WorktreeIssue"; date = $today; slug = $slugToken }
    $worktreeFolder = Format-WorktreeTemplate -Template ([string]$naming.sharedFolderTemplate) -Values $folderValues
    if (-not $worktreeFolder) {
        throw "naming.sharedFolderTemplate '$($naming.sharedFolderTemplate)' did not resolve for issue #$WorktreeIssue."
    }
}

if ($hasIssue) {
    $resolvedIssueType = Get-IssueNativeTypeSlug -Number $Issue -Gh $GhCmd -IssueTypes $naming.issueTypes
    if ($resolvedIssueType -eq $sharedType) {
        throw "Issue #$Issue is a '$sharedType' issue. Bind it as the shared worktree with -WorktreeIssue; a single-session branch is never named from it."
    }
    $branchType = $resolvedIssueType
    $branchId = "$Issue"
}
elseif ($hasIssueType) {
    $branchType = "$IssueType".ToLowerInvariant()
    $branchId = $today
}
elseif ($hasWorktreeIssue) {
    $branchType = $sharedType
    $branchId = "$WorktreeIssue"
}

$resolvedMode = if ($hasMode) { "$Mode".ToLowerInvariant() } else { [string]$naming.defaultType }
$resolvedBaseRef = if ($hasBaseRef) { $BaseRef } else { [string]$conv.integrationBranch }
$remote = [string]$conv.remote
if (-not [string]::IsNullOrWhiteSpace($remote) -and ($resolvedBaseRef -match "^$([regex]::Escape($remote))/" -or $resolvedBaseRef -match '^refs/')) {
    throw "BaseRef '$resolvedBaseRef' is already remote-qualified; pass the branch name alone, for example '$($conv.integrationBranch)'."
}

$templateValues = @{ type = $branchType; id = $branchId; date = $today; slug = $slugToken }
$resolvedBranch = if ($hasBranch) {
    $Branch
} elseif ($branchType) {
    $branchTemplate = if ($hasIssue -or $hasWorktreeIssue) { [string]$naming.issueBranchTemplate } else { [string]$naming.dateBranchTemplate }
    $formatted = Format-WorktreeTemplate -Template $branchTemplate -Values $templateValues
    if (-not $formatted) { throw "Branch template '$branchTemplate' did not resolve." }
    $formatted
} else {
    $modeTemplate = $null
    if ($naming.modeTemplates -is [System.Collections.IDictionary] -and $naming.modeTemplates.Contains($resolvedMode)) {
        $modeTemplate = [string]$naming.modeTemplates[$resolvedMode]
    }
    if ([string]::IsNullOrWhiteSpace($modeTemplate)) { $modeTemplate = [string]$naming.dateBranchTemplate }
    $modeValues = @{ type = $resolvedMode; id = $today; date = $today; slug = $slugToken }
    $formatted = Format-WorktreeTemplate -Template $modeTemplate -Values $modeValues
    if (-not $formatted) { throw "Branch template '$modeTemplate' did not resolve for mode '$resolvedMode'." }
    $formatted
}

$branchDashed = ($resolvedBranch -replace '[\\/]+', '-').Trim('-')
if ([string]::IsNullOrWhiteSpace($branchDashed)) { throw "Branch '$resolvedBranch' does not produce a valid folder name." }

if (-not $worktreeFolder) {
    $folderValues = @{ type = $branchType; id = $branchId; date = $today; slug = $slugToken; branch = $resolvedBranch; 'branch-dashed' = $branchDashed }
    $folderTemplate = [string]$naming.folderTemplate
    $formatted = if ([string]::IsNullOrWhiteSpace($folderTemplate)) { $null } else { Format-WorktreeTemplate -Template $folderTemplate -Values $folderValues }
    $worktreeFolder = if ($formatted) { $formatted } else { $branchDashed }
}
if ($PSBoundParameters.ContainsKey('WorktreeName') -and -not [string]::IsNullOrWhiteSpace($WorktreeName)) { $worktreeFolder = $WorktreeName }
if ([string]::IsNullOrWhiteSpace($worktreeFolder) -or [IO.Path]::IsPathRooted($worktreeFolder) -or $worktreeFolder -match '(^|[/\\])\.\.([/\\]|$)' -or $worktreeFolder -match '[/\\]') {
    throw "Worktree folder '$worktreeFolder' must be a single safe name without path separators."
}

$worktreeRootPath = Expand-WorktreeRoot -RepoRoot $repo -WorktreeRoot ([string]$conv.worktreeRoot)
$worktreePath = [IO.Path]::GetFullPath((Join-Path $worktreeRootPath $worktreeFolder))
if ($conv.safety.requireOutsideRepo -and (Test-WorktreePathInsideRepo -Path $worktreePath -RepoRoot $repo)) {
    throw @"
BLOCKED: Worktree path resolves INSIDE the repo root.
  Repo root  : $repo
  Worktree   : $worktreePath

Worktrees must be placed outside the repo root. Adjust worktreeRoot in .worktree-conventions.json.
Nested worktrees cause build restore stalls and Windows directory locks.
"@
}

$branchList = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('branch', '--list', $resolvedBranch)
if (-not [string]::IsNullOrWhiteSpace($branchList.Text)) {
    throw "Branch '$resolvedBranch' already exists. One session per branch; pick another slug or remove the stale branch deliberately."
}
if (Test-Path -LiteralPath $worktreePath) {
    throw "Directory '$worktreePath' already exists. A second session in one worktree is the collision this script exists to prevent."
}

Write-Information '' -InformationAction Continue
Write-Information 'Git Worktree Session' -InformationAction Continue
Write-Information "  Branch   : $resolvedBranch" -InformationAction Continue
Write-Information "  BaseRef  : $resolvedBaseRef" -InformationAction Continue
Write-Information "  Path     : $worktreePath" -InformationAction Continue
Write-Information '' -InformationAction Continue

if (-not [string]::IsNullOrWhiteSpace($remote) -and -not $SkipFetch.IsPresent) {
    Write-Information "Fetching from $remote..." -InformationAction Continue
    $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('fetch', $remote)
}

$startPoint = $null
if (-not [string]::IsNullOrWhiteSpace($remote)) {
    if (-not (Test-WorktreeGitRef -RepoRoot $repo -RefName "refs/remotes/$remote/$resolvedBaseRef")) {
        throw "Base ref '$remote/$resolvedBaseRef' does not exist after fetching '$remote'."
    }
    $startPoint = "$remote/$resolvedBaseRef"
}
else {
    $verifyBase = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('rev-parse', '--verify', '--quiet', $resolvedBaseRef) -AllowFailure
    if ($verifyBase.ExitCode -ne 0) { throw "Base ref '$resolvedBaseRef' does not exist locally and no remote is configured." }
    $startPoint = $resolvedBaseRef
}

if ($VerifyBaseline.IsPresent -or $RefuseAheadBaseline.IsPresent -or $conv.safety.verifyBasePublished) {
    Assert-BaselineReady -RepositoryRoot $repo -Baseline $resolvedBaseRef -Conventions $conv -RefuseAhead:($RefuseAheadBaseline.IsPresent)
}

if ($PSCmdlet.ShouldProcess($worktreeRootPath, 'Create sibling worktree root directory')) {
    if (-not (Test-Path -LiteralPath $worktreeRootPath)) { $null = New-Item -ItemType Directory -Path $worktreeRootPath -Force }
}
if ($PSCmdlet.ShouldProcess($worktreePath, "Create detached worktree from '$startPoint'")) {
    $null = Invoke-WorktreeGit -WorkingDirectory $repo -Arguments @('worktree', 'add', '--detach', $worktreePath, $startPoint)
    Write-Information 'Worktree created.' -InformationAction Continue
}
if ($PSCmdlet.ShouldProcess($resolvedBranch, 'Create task branch inside worktree')) {
    $null = Invoke-WorktreeGit -WorkingDirectory $worktreePath -Arguments @('checkout', '-b', $resolvedBranch)
    Write-Information "Branch '$resolvedBranch' created." -InformationAction Continue
}

Copy-IncludeArtifacts -RepositoryRoot $repo -TargetPath $worktreePath -Conventions $conv

$bootstrapped = $false
if (-not $SkipBootstrap.IsPresent -and (Test-Path -LiteralPath $worktreePath)) {
    $buildLogPath = Join-Path $worktreePath 'tmp/worktree-build.log'
    if (-not $SkipRestore.IsPresent) {
        $bootstrapped = (Invoke-BootstrapStep -Label ([string]$conv.bootstrap.restoreCommand) -CommandText ([string]$conv.bootstrap.restoreCommand) -TargetPath $worktreePath -LogPath $buildLogPath) -or $bootstrapped
    }
    if (-not $SkipBuild.IsPresent) {
        $bootstrapped = (Invoke-BootstrapStep -Label ([string]$conv.bootstrap.buildCommand) -CommandText ([string]$conv.bootstrap.buildCommand) -TargetPath $worktreePath -LogPath $buildLogPath) -or $bootstrapped
    }
    foreach ($bootstrapCommand in @($conv.bootstrap.commands)) {
        $text = [string]$bootstrapCommand
        $bootstrapped = (Invoke-BootstrapStep -Label "Bootstrap command '$text'" -CommandText $text -TargetPath $worktreePath -LogPath $buildLogPath) -or $bootstrapped
    }
}

if ($conv.guards.hooksPathWarning) {
    $hookProbePath = if (Test-Path -LiteralPath $worktreePath) { $worktreePath } else { $repo }
    $hookProbe = Invoke-WorktreeGit -WorkingDirectory $hookProbePath -Arguments @('config', '--get', 'core.hooksPath') -AllowFailure
    if ([string]::IsNullOrWhiteSpace($hookProbe.Text)) {
        Write-Information '' -InformationAction Continue
        Write-Information 'WARNING: git hooks are not active in this worktree (core.hooksPath is unset).' -InformationAction Continue
        if (-not [string]::IsNullOrWhiteSpace([string]$conv.guards.hooksInstallHint)) {
            Write-Information "         Run: $($conv.guards.hooksInstallHint)" -InformationAction Continue
        }
    }
}
$global:LASTEXITCODE = 0

Write-Information '' -InformationAction Continue
Write-Information 'Session ready. Navigate to:' -InformationAction Continue
Write-Information "  cd $worktreePath" -InformationAction Continue
Write-Information '' -InformationAction Continue

[pscustomobject]@{
    BaseBranch = $resolvedBaseRef
    Branch = $resolvedBranch
    WorktreePath = $worktreePath
    StartPoint = $startPoint
    CreationMode = 'worktree-first'
    Bootstrapped = $bootstrapped
    ManifestPath = $loaded.ManifestPath
}
