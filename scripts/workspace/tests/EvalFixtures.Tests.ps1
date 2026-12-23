# Pester tests for the 'Eval fixtures' check in scripts/workspace/workspace-check.ps1
# (retro 2026-12-23).
#
# The defect pinned: evals/machina-{driving,simulator} declared inputs.files under
# their default fixtures base and the files were absent - preflight WARNed as
# ratchet-pending debt that nothing else watched, so a fixture could also drift
# silently from the skills/ source it mirrors while preflight still passed.
# These tests build a miniature repo and assert every outcome of Test-EvalFixtures.

BeforeAll {
    $script:gate = (Resolve-Path (Join-Path $PSScriptRoot '..' 'workspace-check.ps1')).Path
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:fixtures = [System.Collections.Generic.List[string]]::new()

    function New-FixtureRepo {
        param([string]$TaskPath, [string]$SourceText = 'source-v1', [string]$FixtureText)
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('evalfx-' + [guid]::NewGuid().ToString('N'))
        $script:fixtures.Add($root)
        foreach ($rel in @('evals/demo/tasks', 'skills/demo/scripts')) {
            New-Item -ItemType Directory -Force -Path (Join-Path $root $rel) | Out-Null
        }
        Set-Content -Path (Join-Path $root 'evals/demo/eval.yaml') -Value "name: demo`ntasks:`n  - tasks/*.yaml`n" -Encoding utf8NoBOM
        Set-Content -Path (Join-Path $root 'evals/demo/tasks/case-01.yaml') -Value ("inputs:`n  files:`n    - path: $TaskPath`n") -Encoding utf8NoBOM
        Set-Content -Path (Join-Path $root 'skills/demo/scripts/run.py') -Value $SourceText -NoNewline -Encoding utf8NoBOM
        if ($PSBoundParameters.ContainsKey('FixtureText')) {
            $fixture = Join-Path $root 'evals/demo/fixtures/skills/demo/scripts/run.py'
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $fixture) | Out-Null
            Set-Content -Path $fixture -Value $FixtureText -NoNewline -Encoding utf8NoBOM
        }
        return $root
    }

    function Invoke-FixtureCheck {
        param([Parameter(Mandatory)][string]$Root)
        # The gate script only defines functions until its Run section, so load
        # the definitions by executing everything above that marker, then point
        # $repoRoot at the miniature repo. Written to a file: the definitions
        # are far past the Windows command-line limit for -EncodedCommand.
        $text = Get-Content -Raw -LiteralPath $script:gate
        $cut = $text.IndexOf('# --- Run ---')
        if ($cut -lt 0) { throw 'Run marker not found in workspace-check.ps1' }
        $scriptFile = Join-Path $Root 'run-check.ps1'
        $prefix = $text.Substring(0, $cut)
        $prefix += "`n`$repoRoot = '$($Root -replace "'", "''")'`n"
        $prefix += "`$r = Test-EvalFixtures`n"
        $prefix += "Write-Output (('STATUS|{0}|{1}') -f `$r.Status, `$r.Detail)`n"
        Set-Content -Path $scriptFile -Value $prefix -Encoding utf8NoBOM
        $out = @(& $script:pwsh -NoProfile -File $scriptFile 2>&1 | ForEach-Object { "$_" })
        return ($out -join "`n")
    }
}

AfterAll {
    foreach ($dir in $script:fixtures) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Eval fixtures check' {

    It 'passes when every declared fixture exists and matches its source' {
        $repo = New-FixtureRepo -TaskPath 'skills/demo/scripts/run.py' -FixtureText 'source-v1'
        $out = Invoke-FixtureCheck -Root $repo
        $out | Should -Match 'STATUS\|PASS'
    }

    It 'fails when a declared fixture is missing' {
        $repo = New-FixtureRepo -TaskPath 'skills/demo/scripts/run.py'
        $out = Invoke-FixtureCheck -Root $repo
        $out | Should -Match 'STATUS\|FAIL'
        $out | Should -Match 'missing declared fixture'
        $out | Should -Match 'skills/demo/scripts/run\.py'
    }

    It 'fails when a fixture drifts from the source it mirrors' {
        $repo = New-FixtureRepo -TaskPath 'skills/demo/scripts/run.py' -FixtureText 'source-v2'
        $out = Invoke-FixtureCheck -Root $repo
        $out | Should -Match 'STATUS\|FAIL'
        $out | Should -Match 'drifted from source'
    }
}
