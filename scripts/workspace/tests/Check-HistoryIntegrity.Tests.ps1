# Pester tests for scripts/workspace/check-history-integrity.ps1 (retro 2026-12-06).
# The script exits with a code, so every invocation runs as a subprocess.
#
# The failure this pins: a commit-tree rewrite that forgets to parent its first
# commit onto the original base creates two unrelated histories. The gate must
# FAIL there and PASS in every legitimate state, above all the ordinary
# "branch is ahead of its upstream" case where the upstream tip is NOT an
# ancestor of HEAD (false-positive risk: treating "not an ancestor" as failure
# would block every unpushed commit).

BeforeAll {
    $script:checker = (Resolve-Path (Join-Path $PSScriptRoot '..' 'check-history-integrity.ps1')).Path
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:fixtures = [System.Collections.Generic.List[string]]::new()

    function New-FixtureRepo {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('hist-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $script:fixtures.Add($dir)
        $null = & git -C $dir init -q 2>&1
        $null = & git -C $dir -c user.name=t -c user.email=t@t commit -q --allow-empty -m 'base' 2>&1
        return $dir
    }

    function Invoke-Check {
        param(
            [Parameter(Mandatory)][string]$RepoRoot,
            [string]$Upstream
        )
        $arguments = @('-NoProfile', '-File', $script:checker, '-RepoRoot', $RepoRoot)
        if ($Upstream) { $arguments += @('-Upstream', $Upstream) }
        $out = @(& $script:pwsh @arguments 2>&1 | ForEach-Object { "$_" })
        return [pscustomobject]@{
            Code   = $LASTEXITCODE
            Output = ($out -join "`n")
        }
    }

    function Add-Commit {
        param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$Message)
        $file = Join-Path $RepoRoot ([guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -Path $file -Value $Message
        $null = & git -C $RepoRoot add $file 2>&1
        $null = & git -C $RepoRoot -c user.name=t -c user.email=t@t commit -q -m $Message 2>&1
    }
}

AfterAll {
    foreach ($dir in $script:fixtures) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'check-history-integrity.ps1' {

    It 'passes when HEAD descends from the upstream' {
        $repo = New-FixtureRepo
        $base = (& git -C $repo rev-parse HEAD).Trim()
        Add-Commit -RepoRoot $repo -Message 'child'
        $r = Invoke-Check -RepoRoot $repo -Upstream $base
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'HEAD descends from'
    }

    It 'passes when the branch is merely divergent (shares an ancestor, neither descends)' {
        # The regression guard: "not an ancestor" is normal and must not fail.
        # Two sibling branches off one base share an ancestor while neither
        # tip descends from the other.
        $repo = New-FixtureRepo
        $base = (& git -C $repo rev-parse HEAD).Trim()
        Add-Commit -RepoRoot $repo -Message 'on main line'
        $null = & git -C $repo branch sibling $base 2>&1
        $null = & git -C $repo checkout -q sibling 2>&1
        Add-Commit -RepoRoot $repo -Message 'on sibling'
        $null = & git -C $repo checkout -q - 2>&1
        # The sibling tip diverges from HEAD: a shared base, neither descends.
        $siblingSha = (& git -C $repo rev-parse sibling).Trim()
        $r2 = Invoke-Check -RepoRoot $repo -Upstream $siblingSha
        $r2.Code | Should -Be 0
        $r2.Output | Should -Match 'share ancestor'
    }

    It 'fails when a rewrite severs HEAD from its base' {
        $repo = New-FixtureRepo
        $base = (& git -C $repo rev-parse HEAD).Trim()
        # Orphan branch: a fresh root commit, so the two histories are unrelated.
        $null = & git -C $repo checkout -q --orphan rewritten 2>&1
        Add-Commit -RepoRoot $repo -Message 'rewritten tip'
        $r = Invoke-Check -RepoRoot $repo -Upstream $base
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'shares no ancestor'
        $r.Output | Should -Match 'commit-tree'
    }

    It 'passes when no upstream is configured' {
        $repo = New-FixtureRepo
        $r = Invoke-Check -RepoRoot $repo
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'no upstream configured'
    }

    It 'passes when the upstream ref was never fetched' {
        $repo = New-FixtureRepo
        $r = Invoke-Check -RepoRoot $repo -Upstream 'origin/main'
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'has no local ref'
    }
}
