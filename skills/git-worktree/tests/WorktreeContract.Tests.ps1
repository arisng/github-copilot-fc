$ErrorActionPreference = 'Stop'

Describe 'git-worktree shared contract' {
    BeforeAll {
        $skillRoot = Resolve-Path (Join-Path $PSScriptRoot '..')
        $scripts = Join-Path $skillRoot 'scripts'
        $repoRoot = Join-Path ([IO.Path]::GetTempPath()) ("git-worktree-contract-" + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $repoRoot -Force
        git -C $repoRoot init -q
        git -C $repoRoot config user.name 'Worktree Contract Tests'
        git -C $repoRoot config user.email 'worktree-contract@example.invalid'
        Set-Content -LiteralPath (Join-Path $repoRoot 'README.md') -Value 'fixture'
        git -C $repoRoot add README.md
        git -C $repoRoot commit -q -m 'chore: fixture'

        function Invoke-WorktreeScript {
            param(
                [Parameter(Mandatory)][string]$ScriptName,
                [string[]]$Arguments = @()
            )
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = 'pwsh'
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.ArgumentList.Add('-NoLogo')
            $psi.ArgumentList.Add('-NoProfile')
            $psi.ArgumentList.Add('-File')
            $psi.ArgumentList.Add((Join-Path $scripts $ScriptName))
            foreach ($argument in $Arguments) { $psi.ArgumentList.Add($argument) }
            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $psi
            $null = $process.Start()
            $stdout = $process.StandardOutput.ReadToEnd()
            $stderr = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdout; StdErr = $stderr }
        }

        AfterAll {
            if (Test-Path -LiteralPath $repoRoot) {
                Remove-Item -LiteralPath $repoRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'loads defaults with no manifest and exposes the shared contract values' {
        $result = Invoke-WorktreeScript -ScriptName 'Get-WorktreeConventions.ps1' -Arguments @('-RepoRoot', $repoRoot)
        $result.ExitCode | Should -Be 0
        $conventions = $result.StdOut | ConvertFrom-Json -AsHashtable
        $conventions.integrationBranch | Should -Be 'main'
        $conventions.worktreeRoot | Should -Be '../{repo}.worktrees'
        $conventions.naming.issueTypes['Feature'] | Should -Be 'feature'
        $conventions.guards.identityEnv | Should -Be 'EXPECTED_WORKTREE'
        $conventions.integration.mergeMode | Should -Be 'Merge'
    }

    It 'merges a partial repo manifest over the defaults and refuses unknown keys' {
        $manifest = Join-Path $repoRoot '.worktree-conventions.json'
        Set-Content -LiteralPath $manifest -Value '{"integrationBranch":"develop","guards":{"identityEnv":"MY_WORKTREE"}}'
        try {
            $result = Invoke-WorktreeScript -ScriptName 'Get-WorktreeConventions.ps1' -Arguments @('-RepoRoot', $repoRoot)
            $result.ExitCode | Should -Be 0
            $conventions = $result.StdOut | ConvertFrom-Json -AsHashtable
            $conventions.integrationBranch | Should -Be 'develop'
            $conventions.guards.identityEnv | Should -Be 'MY_WORKTREE'
            $conventions.guards.identityBypassEnv | Should -Be 'ALLOW_UNVERIFIED_WORKTREE'
        }
        finally {
            Remove-Item -LiteralPath $manifest -Force -ErrorAction SilentlyContinue
        }
        Set-Content -LiteralPath $manifest -Value '{"unknownKey":true}'
        try {
            $result = Invoke-WorktreeScript -ScriptName 'Get-WorktreeConventions.ps1' -Arguments @('-RepoRoot', $repoRoot)
            $result.ExitCode | Should -Not -Be 0
            ($result.StdErr + $result.StdOut) | Should -Match 'Unknown worktree convention key'
        }
        finally {
            Remove-Item -LiteralPath $manifest -Force -ErrorAction SilentlyContinue
        }
    }

    It 'rejects an origin-qualified BaseRef with the correct form' {
        $result = Invoke-WorktreeScript -ScriptName 'New-GitWorktreeSession.ps1' -Arguments @(
            '-RepoRoot', $repoRoot, '-IssueType', 'task', '-Slug', 'probe', '-BaseRef', 'origin/main',
            '-SkipRestore', '-SkipBuild', '-SkipBootstrap', '-WhatIf')
        $result.ExitCode | Should -Not -Be 0
        ($result.StdErr + $result.StdOut) | Should -Match 'already remote-qualified'
    }
}
