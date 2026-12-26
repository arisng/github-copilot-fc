#Requires -Version 7.0
Set-StrictMode -Version 3.0

$script:ConventionsFileName = '.worktree-conventions.json'

function Copy-WorktreeData {
    param($Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($key in $Value.Keys) {
            $copy[$key] = Copy-WorktreeData -Value $Value[$key]
        }
        return $copy
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $items = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) { $items.Add((Copy-WorktreeData -Value $item)) }
        return ,$items.ToArray()
    }
    return $Value
}

function Merge-WorktreeConventions {
    param(
        [Parameter(Mandatory)]$Base,
        [Parameter(Mandatory)]$Override
    )

    if ($Base -is [System.Collections.IDictionary] -and $Override -is [System.Collections.IDictionary]) {
        $merged = Copy-WorktreeData -Value $Base
        foreach ($key in $Override.Keys) {
            if ($merged.Contains($key) -and $merged[$key] -is [System.Collections.IDictionary] -and $Override[$key] -is [System.Collections.IDictionary]) {
                $merged[$key] = Merge-WorktreeConventions -Base $merged[$key] -Override $Override[$key]
            }
            else {
                $merged[$key] = Copy-WorktreeData -Value $Override[$key]
            }
        }
        return $merged
    }
    return Copy-WorktreeData -Value $Override
}

function Assert-WorktreeManifestKeys {
    param(
        [Parameter(Mandatory)]$Value,
        [Parameter(Mandatory)]$Known,
        [string]$Path = ''
    )

    if ($Value -isnot [System.Collections.IDictionary]) { return }
    if ($Known -isnot [System.Collections.IDictionary]) { return }

    foreach ($key in $Value.Keys) {
        $here = if ([string]::IsNullOrEmpty($Path)) { "$key" } else { "$Path.$key" }
        if (-not $Known.Contains($key)) {
            throw "Unknown worktree convention key '$here'. Remove it or extend assets/default-conventions.json."
        }
        if ($Value[$key] -is [System.Collections.IDictionary] -and $Known[$key] -is [System.Collections.IDictionary]) {
            Assert-WorktreeManifestKeys -Value $Value[$key] -Known $Known[$key] -Path $here
        }
    }
}

function Assert-WorktreeConventions {
    param([Parameter(Mandatory)]$Conventions)

    $requiredStrings = @(
        @('remote', $Conventions.remote),
        @('integrationBranch', $Conventions.integrationBranch),
        @('worktreeRoot', $Conventions.worktreeRoot),
        @('naming.dateFormat', $Conventions.naming.dateFormat),
        @('naming.sharedType', $Conventions.naming.sharedType),
        @('naming.defaultType', $Conventions.naming.defaultType),
        @('naming.issueBranchTemplate', $Conventions.naming.issueBranchTemplate),
        @('naming.dateBranchTemplate', $Conventions.naming.dateBranchTemplate),
        @('naming.folderTemplate', $Conventions.naming.folderTemplate),
        @('naming.sharedFolderTemplate', $Conventions.naming.sharedFolderTemplate),
        @('guards.identityEnv', $Conventions.guards.identityEnv),
        @('guards.identityBypassEnv', $Conventions.guards.identityBypassEnv),
        @('guards.identityBypassValue', $Conventions.guards.identityBypassValue),
        @('integration.mergeMode', $Conventions.integration.mergeMode)
    )
    foreach ($entry in $requiredStrings) {
        if ([string]::IsNullOrWhiteSpace([string]$entry[1])) {
            throw "Worktree conventions value '$($entry[0])' must be a non-empty string."
        }
    }

    if ($Conventions.schemaVersion -ne 1) {
        throw "Unsupported worktree conventions schemaVersion '$($Conventions.schemaVersion)'. Expected 1."
    }
    $mergeModes = @('Merge', 'NoFastForward', 'FastForwardOnly')
    if ($mergeModes -notcontains [string]$Conventions.integration.mergeMode) {
        throw "Unsupported integration.mergeMode '$($Conventions.integration.mergeMode)'. Use one of: $($mergeModes -join ', ')."
    }
    if ($Conventions.naming.issueTypes -isnot [System.Collections.IDictionary] -or $Conventions.naming.issueTypes.Count -eq 0) {
        throw 'naming.issueTypes must be a non-empty object mapping issue type names to branch-type tokens.'
    }
    $mappedTypes = @($Conventions.naming.issueTypes.Values | ForEach-Object { [string]$_ })
    if ($mappedTypes -notcontains [string]$Conventions.naming.sharedType) {
        throw "naming.sharedType '$($Conventions.naming.sharedType)' must appear in naming.issueTypes values."
    }
    if ($Conventions.bootstrap.commands -isnot [System.Collections.IEnumerable] -or $Conventions.bootstrap.commands -is [string]) {
        throw 'bootstrap.commands must be an array of command strings.'
    }
}

function Get-WorktreeConventionDefaults {
    $defaultsPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'assets/default-conventions.json'
    if (-not (Test-Path -LiteralPath $defaultsPath)) {
        throw "Default worktree conventions file not found: $defaultsPath"
    }
    return (Get-Content -LiteralPath $defaultsPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable)
}

function Get-WorktreeConventions {
    param(
        [string]$RepoRoot,
        [string]$ManifestPath
    )

    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $rootOutput = git -C (Get-Location).Path rev-parse --show-toplevel 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not resolve repository root from the current directory. Run from inside a git repository or pass -RepoRoot."
        }
        $RepoRoot = (([string]($rootOutput | Select-Object -First 1)).Trim())
    }
    $resolvedRepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path

    $resolvedManifest = $null
    if (-not [string]::IsNullOrWhiteSpace($ManifestPath)) {
        $resolvedManifest = if ([IO.Path]::IsPathRooted($ManifestPath)) { $ManifestPath } else { Join-Path $resolvedRepoRoot $ManifestPath }
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:WORKTREE_CONVENTIONS_MANIFEST)) {
        $envPath = $env:WORKTREE_CONVENTIONS_MANIFEST
        $resolvedManifest = if ([IO.Path]::IsPathRooted($envPath)) { $envPath } else { Join-Path $resolvedRepoRoot $envPath }
    }
    else {
        $resolvedManifest = Join-Path $resolvedRepoRoot $script:ConventionsFileName
    }

    $defaults = Get-WorktreeConventionDefaults
    $hasManifest = Test-Path -LiteralPath $resolvedManifest
    $merged = $defaults
    if ($hasManifest) {
        try {
            $manifest = Get-Content -LiteralPath $resolvedManifest -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        }
        catch {
            throw "Could not parse worktree conventions manifest '$resolvedManifest': $($_.Exception.Message)"
        }
        if ($null -eq $manifest -or $manifest -isnot [System.Collections.IDictionary]) {
            throw "Worktree conventions manifest '$resolvedManifest' must contain a JSON object."
        }
        Assert-WorktreeManifestKeys -Value $manifest -Known $defaults
        $merged = Merge-WorktreeConventions -Base $defaults -Override $manifest
    }

    Assert-WorktreeConventions -Conventions $merged
    return [pscustomobject]@{
        RepoRoot = $resolvedRepoRoot
        ManifestPath = $resolvedManifest
        HasManifest = $hasManifest
        Conventions = $merged
    }
}

function ConvertTo-WorktreeToken {
    param([Parameter(Mandatory)][string]$Value)
    $normalized = ($Value.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($normalized)) {
        throw "Value '$Value' does not produce a valid name token."
    }
    return $normalized
}

function Format-WorktreeTemplate {
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Values
    )

    $result = $Template
    foreach ($key in $Values.Keys) {
        $result = $result.Replace("{$key}", [string]$Values[$key])
    }
    if ($result -match '\{[^}]+\}') {
        return $null
    }
    return $result
}

function Expand-WorktreeRoot {
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$WorktreeRoot
    )

    $repoName = Split-Path $RepoRoot -Leaf
    $expanded = $WorktreeRoot.Replace('{repo}', $repoName)
    if ([IO.Path]::IsPathRooted($expanded)) {
        return [IO.Path]::GetFullPath($expanded)
    }
    return [IO.Path]::GetFullPath((Join-Path $RepoRoot $expanded))
}

function Test-WorktreePathInsideRepo {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$RepoRoot
    )

    $normalizedPath = [IO.Path]::GetFullPath($Path)
    $normalizedRepo = [IO.Path]::GetFullPath($RepoRoot)
    $separator = [IO.Path]::DirectorySeparatorChar
    return ($normalizedPath.Equals($normalizedRepo, [StringComparison]::OrdinalIgnoreCase) -or
        $normalizedPath.StartsWith($normalizedRepo + $separator, [StringComparison]::OrdinalIgnoreCase))
}

function Invoke-WorktreeGit {
    param(
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$AllowFailure
    )

    $output = git -C $WorkingDirectory @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    $lines = @($output | ForEach-Object { "$_" })
    if ($exitCode -ne 0 -and -not $AllowFailure.IsPresent) {
        throw "git $($Arguments -join ' ') failed in '$WorkingDirectory': $($lines -join [Environment]::NewLine)"
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Lines = $lines
        Text = ($lines -join [Environment]::NewLine).Trim()
    }
}

function Get-WorktreeRecords {
    param([Parameter(Mandatory)][string]$RepoRoot)

    $result = Invoke-WorktreeGit -WorkingDirectory $RepoRoot -Arguments @('worktree', 'list', '--porcelain')
    $records = [System.Collections.Generic.List[object]]::new()
    $current = [ordered]@{}
    foreach ($line in @($result.Lines + '')) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            if ($current.Contains('Path')) {
                $records.Add([pscustomobject]@{
                    Path = $current['Path']
                    Branch = $current['Branch']
                    Head = $current['Head']
                    IsDetached = [bool]$current['IsDetached']
                    IsLocked = [bool]$current['IsLocked']
                    IsMain = $records.Count -eq 0
                })
            }
            $current = [ordered]@{}
            continue
        }
        if ($line.StartsWith('worktree ')) { $current.Path = $line.Substring(9).Trim(); continue }
        if ($line.StartsWith('HEAD ')) { $current.Head = $line.Substring(5).Trim(); continue }
        if ($line.StartsWith('branch refs/heads/')) { $current.Branch = $line.Substring(18).Trim(); continue }
        if ($line -eq 'detached') { $current.IsDetached = $true; continue }
        if ($line -like 'locked*') { $current.IsLocked = $true }
    }
    return $records.ToArray()
}

function Test-WorktreeGitRef {
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$RefName
    )
    $result = Invoke-WorktreeGit -WorkingDirectory $RepoRoot -Arguments @('rev-parse', '--verify', '--quiet', $RefName) -AllowFailure
    return $result.ExitCode -eq 0
}
