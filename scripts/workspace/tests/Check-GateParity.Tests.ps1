# Pester tests for scripts/workspace/check-gate-parity.py (retro 2026-12-07).
#
# The defect pinned: `scripts/validate_skill_frontmatter.py` kept a pre-fix
# `return 1` for a week while both shipped copies returned 3, because nothing
# compared the in-repo copies. The gate script lives in three places by design
# (each a distribution channel), so byte parity is the invariant a hand-edit
# breaks. These tests build a miniature repo whose three copies drift, and
# assert the check fails; a matched set must pass.

BeforeAll {
    $script:checker = (Resolve-Path (Join-Path $PSScriptRoot '..' 'check-gate-parity.py')).Path
    $script:fixtures = [System.Collections.Generic.List[string]]::new()

    # Mirror the layout the script walks: repo root is parents[2] of the file.
    function New-ParityRepo {
        param([string]$RepoCopy, [string]$SkillCopy, [string]$SeedCopy)
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('parity-' + [guid]::NewGuid().ToString('N'))
        $script:fixtures.Add($root)
        foreach ($rel in @(
                'scripts/workspace',
                'scripts',
                'skills/skill-lint-setup/scripts',
                'skills/home-repo-bootstrap/assets')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $root $rel) | Out-Null
        }
        Copy-Item $script:checker (Join-Path $root 'scripts/workspace/check-gate-parity.py')
        Set-Content -Path (Join-Path $root 'scripts/validate_skill_frontmatter.py') -Value $RepoCopy -NoNewline
        Set-Content -Path (Join-Path $root 'skills/skill-lint-setup/scripts/validate_frontmatter.py') -Value $SkillCopy -NoNewline
        Set-Content -Path (Join-Path $root 'skills/home-repo-bootstrap/assets/validate_skill_frontmatter.py') -Value $SeedCopy -NoNewline
        foreach ($rel in @(
                'scripts/check_skill_version_bump.py',
                'skills/skill-lint-setup/scripts/check_skill_version_bump.py',
                'skills/home-repo-bootstrap/assets/check_skill_version_bump.py')) {
            Set-Content -Path (Join-Path $root $rel) -Value '# bump gate' -NoNewline
        }
        return $root
    }

    function Invoke-Parity {
        param([Parameter(Mandatory)][string]$Root)
        $out = @(& python3 (Join-Path $Root 'scripts/workspace/check-gate-parity.py') 2>&1 | ForEach-Object { "$_" })
        return [pscustomobject]@{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
    }
}

AfterAll {
    foreach ($dir in $script:fixtures) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'check-gate-parity.py' {

    It 'passes when every in-repo copy is identical' {
        $repo = New-ParityRepo -RepoCopy 'return 3' -SkillCopy 'return 3' -SeedCopy 'return 3'
        $r = Invoke-Parity -Root $repo
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'byte-identical'
    }

    It 'fails when the repo copy drifts from the shipped copies' {
        # The exact 2026-12-07 shape: scripts/ returns 1, both shipped copies 3.
        $repo = New-ParityRepo -RepoCopy 'return 1' -SkillCopy 'return 3' -SeedCopy 'return 3'
        $r = Invoke-Parity -Root $repo
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'scripts/validate_skill_frontmatter\.py'
        $r.Output | Should -Match 'differs from'
    }

    It 'fails when the home-repo seed drifts' {
        $repo = New-ParityRepo -RepoCopy 'return 3' -SkillCopy 'return 3' -SeedCopy 'return 1'
        $r = Invoke-Parity -Root $repo
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'home-repo seed'
    }

    It 'fails when a copy is missing' {
        $repo = New-ParityRepo -RepoCopy 'return 3' -SkillCopy 'return 3' -SeedCopy 'return 3'
        Remove-Item (Join-Path $repo 'skills/home-repo-bootstrap/assets/validate_skill_frontmatter.py')
        $r = Invoke-Parity -Root $repo
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'missing copy'
    }
}
