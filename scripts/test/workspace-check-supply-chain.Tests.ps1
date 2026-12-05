Describe 'check-supply-chain.py' {
    BeforeAll {
        $checker = Join-Path (Split-Path $PSScriptRoot -Parent) 'workspace/check-supply-chain.py'
        # Split at runtime so this source file stays clean when the scanner runs
        # over the repo itself.
        $script:helperUrl = 'https://github.com' + '.helper'
    }

    It 'warns on a prose link but skips the same URL inside inline code' {
        # Scan a throwaway tree via --root, never the repo: asserting on the
        # whole-repo scan let any tracked file's prose fail this test (retro
        # 2026-12-05 - a fenced gh push command in a skill reference did it).
        $root = Join-Path $TestDrive 'scan'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $prose = 'Prose link https://' + 'unlisted-fixture-domain.example/x should warn.'
        $code = 'Inline code `credential.' + $script:helperUrl + '=helper` must not.'
        try {
            Set-Content -LiteralPath (Join-Path $root 'fixture.md') -Value @($prose, $code) -Encoding utf8
            $out = (& python3 $checker --root $root 2>&1 | Out-String)
            $out | Should -Match 'unlisted-fixture-domain\.example'
            $out | Should -Not -Match 'github\.com\.helper'
        }
        finally {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'skips a URL inside a fenced code block' {
        # Retro 2026-12-05: fences were not stripped, so a documented command in
        # a fenced block warned exactly like a prose link.
        $root = Join-Path $TestDrive 'fence'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $lines = @('## Push', '', '```powershell', 'git -c "credential.' + $script:helperUrl + '=!gh auth git-credential" push', '```')
        try {
            Set-Content -LiteralPath (Join-Path $root 'doc.md') -Value $lines -Encoding utf8
            $out = (& python3 $checker --root $root 2>&1 | Out-String)
            $out | Should -Not -Match 'github\.com\.helper'
            $out | Should -Match 'no findings'
        }
        finally {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'warns when the same URL appears in prose' {
        $root = Join-Path $TestDrive 'prose'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $root 'doc.md') `
                -Value ('See credential.' + $script:helperUrl + ' for details.') -Encoding utf8
            $out = (& python3 $checker --root $root 2>&1 | Out-String)
            $out | Should -Match 'domain \(links\): github\.com\.helper'
        }
        finally {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reports a missing --root as a tooling error' {
        $out = (& python3 $checker --root (Join-Path $TestDrive 'absent') 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 2
        $out | Should -Match 'is not a directory'
    }
}
