# Pester tests for scripts/workspace/check-author-identity.ps1 (retro 2026-12-06).
# The script exits with a code, so every invocation runs as a subprocess.
#
# The defect pinned: the real clone carried `alice <alice@example.com>` in its
# local .git/config, and commits were already on origin/main before anyone
# noticed. The gate must FAIL on a reserved test domain and PASS on a real
# identity, on an unset identity (git refuses to commit anyway), and on a real
# display name that merely resembles a fixture ("Test User" is legitimate).

BeforeAll {
    $script:checker = (Resolve-Path (Join-Path $PSScriptRoot '..' 'check-author-identity.ps1')).Path
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:fixtures = [System.Collections.Generic.List[string]]::new()

    function New-FixtureRepo {
        param([string]$Name, [string]$Email)
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('author-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $script:fixtures.Add($dir)
        $null = & git -C $dir init -q 2>&1
        if ($Name) { $null = & git -C $dir config user.name $Name 2>&1 }
        if ($Email) { $null = & git -C $dir config user.email $Email 2>&1 }
        return $dir
    }

    function Invoke-Check {
        param([Parameter(Mandatory)][string]$RepoRoot)
        $out = @(& $script:pwsh -NoProfile -File $script:checker -RepoRoot $RepoRoot 2>&1 | ForEach-Object { "$_" })
        return [pscustomobject]@{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
    }
}

AfterAll {
    foreach ($dir in $script:fixtures) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'check-author-identity.ps1' {

    It 'fails on <Email>' -ForEach @(
        @{ Email = 'alice@example.com' }
        @{ Email = 'retro@example.test' }
        @{ Email = 'gate@example.invalid' }
        @{ Email = 't@t' }
    ) {
        $repo = New-FixtureRepo -Name 'alice' -Email $Email
        $r = Invoke-Check -RepoRoot $repo
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'fixture'
        $r.Output | Should -Match 'user\.email'
    }

    It 'passes on a real identity' {
        $repo = New-FixtureRepo -Name 'Aris Nguyen' -Email 'nda1291@outlook.com'
        $r = Invoke-Check -RepoRoot $repo
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'Aris Nguyen <nda1291@outlook\.com>'
    }

    It 'passes on a real domain that merely looks like a fixture name' {
        # "Test User" is a legitimate display name; only the domain is judged.
        $repo = New-FixtureRepo -Name 'Test User' -Email 'user@company.com'
        $r = Invoke-Check -RepoRoot $repo
        $r.Code | Should -Be 0
    }

    It 'passes when no local identity is set (git refuses to commit anyway)' {
        $repo = New-FixtureRepo
        $r = Invoke-Check -RepoRoot $repo
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'no local user\.email'
    }

    It 'passes outside a git work tree (gate inert)' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('author-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $script:fixtures.Add($dir)
        $r = Invoke-Check -RepoRoot $dir
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'inert'
    }
}
