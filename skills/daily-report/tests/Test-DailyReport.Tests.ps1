Describe 'Test-DailyReport.ps1' {
    BeforeAll {
        $scriptDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts'
        $tester = Join-Path $scriptDir 'Test-DailyReport.ps1'
        $merge = Join-Path $scriptDir 'Merge-Glossary.ps1'

        function New-Fixture([string]$stamp) {
            $root = Join-Path $TestDrive ('r' + [Guid]::NewGuid().ToString('N').Substring(0, 6))
            $dir = Join-Path $root 'reports/daily/alice'
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            & $merge -GlossaryPath (Join-Path $dir 'glossary.md') -Owner 'alice' -TermsJson '[{"term":"git proof","meaning":"Author-filtered window commits as proof rows.","op":"insert"}]' | Out-Null
            $report = Join-Path $dir '261110.md'
            $body = @"
---
created: $stamp
updated: $stamp
---

# Daily Report

## 🏆 Completed Today

### 1. Verified sync
- **Why:** Untested sync leaves conflicting history.
- **Result:** Fetched and rebased the branch.
- **Refs:** session ``16f5c5b5`` · sync check -> PASS.

## 👀 Under Review
| Item | Awaiting | Where |
| :--- | :--- | :--- |
| x | y | z |

## 🚀 Active Work
| Task Item | Why it matters | Current State |
| :--- | :--- | :--- |
| t | w | s |

## ⚠️ Blockers & Risks
| What is stuck | Impact | Who holds it |
| :--- | :--- | :--- |
| b | i | o |

## 📋 Next Up
1. Keep going.

## Glossary
| Term | Status | Meaning |
| :--- | :--- | :--- |
| git proof | known | Author-filtered window commits as proof rows. |
"@
            [IO.File]::WriteAllText($report, $body)
            # The report cites session 16f5c5b5; enforcement requires its export
            # under the full UUID, matching the template's link form.
            $sessDir = Join-Path $dir 'sessions/261110'
            New-Item -ItemType Directory -Force -Path $sessDir | Out-Null
            [IO.File]::WriteAllText((Join-Path $sessDir '16f5c5b5-1111-4222-8333-444444444444.html'), "<!doctype html><html><body>transcript 16f5c5b5</body></html>")
            return $report
        }

        function New-CoverageReceipt([string]$Report, [string]$Json) {
            $p = Join-Path (Split-Path $Report -Parent) 'sessions/261110/coverage.json'
            [IO.File]::WriteAllText($p, $Json)
            return $p
        }

        # Multi-mode fixture: New-Fixture's report, then tags its changes with
        # [alpha] (watched dir leaf 'watched-alpha') and a manifest in multi mode.
        function New-MultiFixture([string]$Stamp) {
            $watched = Join-Path $TestDrive 'watched-alpha'
            New-Item -ItemType Directory -Force -Path $watched | Out-Null
            git -C $watched init -q
            $report = New-Fixture $Stamp
            $root = Split-Path (Split-Path (Split-Path (Split-Path $report -Parent) -Parent) -Parent) -Parent
            git -C $root init -q
            $manifest = @{ schema = 1; mode = 'multi'; repos = @($watched) } | ConvertTo-Json
            [IO.File]::WriteAllText((Join-Path $root 'reports/daily/daily-report.manifest.json'), $manifest)
            return [pscustomobject]@{ report = $report; root = $root }
        }
    }

    It 'passes a report that satisfies every guardrail' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
    }

    It 'breaks a word-budget failure down by section' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $filler = ('signal outcome decision proof session report glossary refs active review blocker priority evidence anchor ladder pointer cache load ' * 40).Trim()
        $c = [IO.File]::ReadAllText($r) -replace '## Glossary', "1. $filler`n`n## Glossary"
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'budget: \d+ words \(max 600\)'
        "$out" | Should -Match 'words by section'
        "$out" | Should -Match 'Next Up=\d+'
    }

    It 'fails on a covers field or Covers line' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'created:', 'covers: x`ncreated:'
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
    }

    It 'fails on a clock time in the body' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        Add-Content $r '- note at 14:30 about the run.'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'timeless body'
    }

    It 'fails on a commit hash or turn number in refs' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'sync check -> PASS\.', 'commit ``0123456789abcdef`` · turn 3.'
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
    }

    It 'fails when a known glossary row diverges from canonical' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'Author-filtered window commits as proof rows\.', 'Different meaning.'
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'canonical'
    }

    It 'fails on a wrong path or name' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $bad = Join-Path (Split-Path $r -Parent) 'Daily Report - 2026-11-10.md'
        Move-Item $r $bad
        $out = & $tester -ReportPath $bad -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
    }

    It 'fails when an exported transcript for a cited session is missing' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        Remove-Item (Join-Path (Split-Path $r -Parent) 'sessions/261110/16f5c5b5-1111-4222-8333-444444444444.html')
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'sessions:'
        "$out" | Should -Match '16f5c5b5'
    }

    It 'passes the template link form: 8-char label over a full-UUID target' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'session `16f5c5b5`', '[16f5c5b5](sessions/261110/16f5c5b5-1111-4222-8333-444444444444.html)'
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
    }

    It 'fails a transcript link whose target is a short slug' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'session `16f5c5b5`', '[16f5c5b5](sessions/261110/16f5c5b5.html)'
        [IO.File]::WriteAllText($r, $c)
        [IO.File]::WriteAllText((Join-Path (Split-Path $r -Parent) 'sessions/261110/16f5c5b5.html'), '<html>x</html>')
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'must name the full session UUID'
    }

    It 'fails a transcript link whose label is not the 8-char id of its target' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'session `16f5c5b5`', '[some other name](sessions/261110/16f5c5b5-1111-4222-8333-444444444444.html)'
        [IO.File]::WriteAllText($r, $c)
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match "must be the 8-char id '16f5c5b5'"
    }

    It 'does not demand an export for grill session mentions' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($r) -replace 'session `16f5c5b5`', 'grill session `20261105-120133`'
        [IO.File]::WriteAllText($r, $c)
        Remove-Item (Join-Path (Split-Path $r -Parent) 'sessions/261110/16f5c5b5-1111-4222-8333-444444444444.html')
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
    }

    It 'passes with a verified coverage receipt whose in-scope session the report cites' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $cov = New-CoverageReceipt $r '{"schema":1,"date":"2026-11-10","verified":true,"missed":[],"inScopeIds":["16f5c5b5-1111-4222-8333-444444444444"],"outOfScope":[],"unattributed":[]}'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson $cov 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
    }

    It 'fails on an unverified coverage receipt' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $cov = New-CoverageReceipt $r '{"schema":1,"date":"2026-11-10","verified":false,"missed":[],"inScopeIds":[],"outOfScope":[],"unattributed":[]}'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson $cov 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'coverage: receipt is unverified'
    }

    It 'fails when evidence missed an in-scope session' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $cov = New-CoverageReceipt $r '{"schema":1,"date":"2026-11-10","verified":true,"missed":["eeeeeeee-1111-4222-8333-444444444444"],"inScopeIds":["eeeeeeee-1111-4222-8333-444444444444"],"outOfScope":[],"unattributed":[]}'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson $cov 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'coverage: in-scope session\(s\) missing from evidence'
    }

    It 'notes an in-scope session the report never cites without failing the gate' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $cov = New-CoverageReceipt $r '{"schema":1,"date":"2026-11-10","verified":true,"missed":[],"inScopeIds":["deadbeef-0000-4222-8333-444444444444"],"outOfScope":[],"unattributed":[]}'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson $cov 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
        "$out" | Should -Match 'not cited by the report'
        "$out" | Should -Match 'deadbeef-0000-4222-8333-444444444444'
    }

    It 'fails when a coverage receipt in-scope id is not a full UUID' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $cov = New-CoverageReceipt $r '{"schema":1,"date":"2026-11-10","verified":true,"missed":[],"inScopeIds":["deadbeef"],"outOfScope":[],"unattributed":[]}'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson $cov 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'is not a full UUID'
    }

    It 'fails when the coverage receipt file is missing' {
        $r = New-Fixture '2026-11-10 13:57 +07:00'
        $out = & $tester -ReportPath $r -GitUser 'alice' -Date '2026-11-10' -CoverageJson (Join-Path $TestDrive 'ghost-coverage.json') 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'coverage: receipt not found'
    }

    It 'passes a tagged multi-mode report with untagged blockers and next up' {
        $f = New-MultiFixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($f.report)
        $c = $c -replace '### 1\. ', '### 1. [alpha] '
        $c = $c -replace '\| x \| y \| z \|', '| [alpha] x | y | z |'
        $c = $c -replace '\| t \| w \| s \|', '| [alpha] t | w | s |'
        [IO.File]::WriteAllText($f.report, $c)
        $out = & $tester -ReportPath $f.report -RepoRoot $f.root -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'PASS'
    }

    It 'fails a multi-mode Completed item without a [repo] scope tag' {
        $f = New-MultiFixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($f.report)
        $c = $c -replace '### 1\. ', '### 1. [alpha] '
        $c = $c -replace '\| x \| y \| z \|', '| [alpha] x | y | z |'
        $c = $c -replace '\| t \| w \| s \|', '| [alpha] t | w | s |'
        $c = $c -replace '### 1\. \[alpha\] ', '### 1. '
        [IO.File]::WriteAllText($f.report, $c)
        $out = & $tester -ReportPath $f.report -RepoRoot $f.root -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match 'scoping: Completed item has no \[repo\] scope tag'
    }

    It 'fails an unknown repo alias in a multi-mode tag' {
        $f = New-MultiFixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($f.report)
        $c = $c -replace '### 1\. ', '### 1. [ghost] '
        $c = $c -replace '\| x \| y \| z \|', '| [alpha] x | y | z |'
        $c = $c -replace '\| t \| w \| s \|', '| [alpha] t | w | s |'
        [IO.File]::WriteAllText($f.report, $c)
        $out = & $tester -ReportPath $f.report -RepoRoot $f.root -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match "scoping: unknown repo alias 'ghost'"
    }

    It 'fails an untagged Under Review row in multi mode' {
        $f = New-MultiFixture '2026-11-10 13:57 +07:00'
        $c = [IO.File]::ReadAllText($f.report)
        $c = $c -replace '### 1\. ', '### 1. [alpha] '
        $c = $c -replace '\| \[alpha\] x \|', '| x |'
        $c = $c -replace '\| t \| w \| s \|', '| [alpha] t | w | s |'
        [IO.File]::WriteAllText($f.report, $c)
        $out = & $tester -ReportPath $f.report -RepoRoot $f.root -GitUser 'alice' -Date '2026-11-10' 2>&1
        $LASTEXITCODE | Should -Be 1
        "$out" | Should -Match "scoping: row 'x' has no \[repo\] scope tag"
    }
}
