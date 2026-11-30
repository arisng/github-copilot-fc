# Pester tests for the manifest-key consistency rule (retro 2026-11-30).
#
# The rule compares two machine-readable sources: the `## Fields` table in
# references/manifest-schema.md and the keys issue-tracker-init.ps1 emits via
# Add-Json*Pair. The defect it guards: e3434bb added a manifest key to the
# writer and the table, left SKILL.md silent, and no gate compared anything.
#
# Each test builds a throwaway repo containing only the two files the rule
# reads, then runs the real check-manifest-keys.ps1 against it, so the rule's
# own extraction logic is what is under test.

BeforeAll {
    $script:checker = (Resolve-Path (Join-Path $PSScriptRoot '..' 'check-manifest-keys.ps1')).Path
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:fixtures = [System.Collections.Generic.List[string]]::new()

    function New-FixtureRepo {
        param(
            [Parameter(Mandatory)][string]$FieldsTable,
            [Parameter(Mandatory)][string]$Emissions
        )
        $repo = Join-Path ([System.IO.Path]::GetTempPath()) ('manifest-rule-' + [guid]::NewGuid().ToString('N'))
        $skillRef = Join-Path $repo 'skills/issue-tracking/references'
        $skillScripts = Join-Path $repo 'skills/issue-tracking/scripts'
        New-Item -ItemType Directory -Force -Path $skillRef, $skillScripts | Out-Null
        $script:fixtures.Add($repo)

        Set-Content -Path (Join-Path $skillRef 'manifest-schema.md') -Encoding UTF8 -Value @"
## Fields

| key | required | default | meaning |
|---|---|---|---|
$FieldsTable

## Tracker routes

| `github` | own row that must NOT be read as a key |
|---|---|
"@
        Set-Content -Path (Join-Path $skillScripts 'issue-tracker-init.ps1') -Encoding UTF8 -Value @"
# fixture writer
$Emissions
"@
        return $repo
    }

    function Invoke-Rule {
        param([Parameter(Mandatory)][string]$Repo)
        $out = @(& $script:pwsh -NoProfile -File $script:checker -RepoRoot $Repo 2>&1 | ForEach-Object { "$_" })
        return [pscustomobject]@{
            Code  = $LASTEXITCODE
            Lines = @($out | Where-Object { $_ -match '^\[(FAIL|PASS)\] manifest:' })
        }
    }
}

AfterAll {
    foreach ($dir in $script:fixtures) {
        Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'manifest key consistency rule' {
    It 'passes when the documented table and the writer agree' {
        $repo = New-FixtureRepo -FieldsTable '| `tracker` | yes | — | routes |' `
            -Emissions "Add-JsonPair -Key 'tracker' -Value x"
        $r = Invoke-Rule -Repo $repo
        $r.Code | Should -Be 0
        ($r.Lines -join "`n") | Should -Match '\[PASS\] manifest: 1 documented'
    }

    It 'fails when the writer emits a key the table does not document' {
        $repo = New-FixtureRepo -FieldsTable '| `tracker` | yes | — | routes |' `
            -Emissions "Add-JsonPair -Key 'tracker' -Value x`nAdd-JsonStringArrayPair -Key 'themeRealms' -Values @()"
        $r = Invoke-Rule -Repo $repo
        $r.Code | Should -Be 1
        ($r.Lines -join "`n") | Should -Match "themeRealms' is written by issue-tracker-init"
    }

    It 'fails when the table documents a key the writer never emits' {
        $repo = New-FixtureRepo -FieldsTable '| `tracker` | yes | — | routes |' `
            -Emissions "Add-JsonPair -Key 'tracker' -Value x"
        $repo2 = New-FixtureRepo -FieldsTable "| ``tracker`` | yes | — | routes |`n| ``ghostKey`` | no | — | never written |" `
            -Emissions "Add-JsonPair -Key 'tracker' -Value x"
        $r = Invoke-Rule -Repo $repo2
        $r.Code | Should -Be 1
        ($r.Lines -join "`n") | Should -Match "ghostKey' is documented in manifest-schema.md"
    }

    It 'ignores backticked cells from tables outside ## Fields' {
        # The fixture doc carries a Tracker-routes table with a `github` cell;
        # reading it would report `github` as an undocumented key.
        $repo = New-FixtureRepo -FieldsTable '| `tracker` | yes | — | routes |' `
            -Emissions "Add-JsonPair -Key 'tracker' -Value x"
        $r = Invoke-Rule -Repo $repo
        ($r.Lines -join "`n") | Should -Not -Match "'github'"
    }

    It 'reads object-map emissions as keys' {
        $repo = New-FixtureRepo -FieldsTable "| ``issueTemplateOverrides`` | no | — | map |" `
            -Emissions "Add-JsonObjectPair -Key 'issueTemplateOverrides' -Map @{}"
        $r = Invoke-Rule -Repo $repo
        $r.Code | Should -Be 0
    }

    It 'compares key names, not values, so a version bump stays green' {
        # The rule exists to catch a key nobody documented or a doc promising a
        # key nobody writes. Changing a documented key's VALUE (schemaVersion
        # 1 -> 2, ADR-0001) is not that defect: the manifest key set is
        # unchanged, so the gate must not flag it and block a legitimate bump.
        $repo = New-FixtureRepo -FieldsTable "| ``schemaVersion`` | no | ``1`` | generation |" `
            -Emissions "Add-JsonPair -Key 'schemaVersion' -Value 2 -AsNumber `$true"
        $r = Invoke-Rule -Repo $repo
        $r.Code | Should -Be 0
    }
}
