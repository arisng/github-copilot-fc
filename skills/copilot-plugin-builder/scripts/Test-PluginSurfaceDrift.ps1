<#
.SYNOPSIS
    Detect drift between this skill's documented Copilot plugin surface and the
    installed GitHub Copilot CLI.

.DESCRIPTION
    Captures the installed CLI's plugin command surface, hook environment
    variables, and (optionally) real install-probe behavior in a throwaway
    COPILOT_HOME, then compares them against what SKILL.md documents.

    The manifest/install probes answer the questions docs cannot: does this CLI
    accept the Agent Plugins 1.1.0 schema, what does it do with an unsupported
    version, and does it require matching $schema versions across plugin.json
    and mcp.json.

    Exits non-zero on drift so it can gate a skill refresh.

    Expected surface lives in references/plugin-manifest.md and
    references/marketplace-guide.md; the baseline table lives in SKILL.md
    ("Empirical baseline").

.PARAMETER CliCommand
    Path to the copilot CLI. Default: the first copilot found on PATH.

.PARAMETER SkipProbes
    Skip the throwaway-COPILOT_HOME install probes (fast, offline-safe mode).

.PARAMETER ReportPath
    Optional path to write a markdown copy of the report.

.EXAMPLE
    pwsh -NoProfile -File scripts/Test-PluginSurfaceDrift.ps1

.EXAMPLE
    pwsh -NoProfile -File scripts/Test-PluginSurfaceDrift.ps1 -SkipProbes -ReportPath ./drift.md

.OUTPUTS
    Exit codes: 0 = no drift, 1 = drift found, 2 = infrastructure failure.
#>
[CmdletBinding()]
param(
    [string]$CliCommand,
    [string]$ReportPath,
    [switch]$SkipProbes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Surface this skill documents. Keep in sync with SKILL.md / references/.
$ExpectedPluginCommands = @(
    'install', 'uninstall', 'update', 'list', 'enable', 'disable', 'marketplace'
)
$ExpectedMarketplaceCommands = @('add', 'remove', 'list', 'browse', 'update')
$ExpectedInstallTokens = @('plugin@marketplace', 'owner/repo', '--from-github')
$ExpectedHookEnvVars = @(
    'COPILOT_PLUGIN_ROOT', 'COPILOT_PLUGIN_DATA', 'COPILOT_HOOK_DIR',
    'COPILOT_PROJECT_DIR', 'COPILOT_SESSION_CWD', 'COPILOT_ALLOW_ALL'
)
# Skill frontmatter baseline; drift here is a warning, not a failure.
$DocumentedCliVersion = '1.0.118'

function Resolve-Cli {
    param([string]$Requested)
    if ($Requested) {
        if (-not (Test-Path -LiteralPath $Requested)) {
            throw "copilot CLI not found at '$Requested'."
        }
        return $Requested
    }
    $found = Get-Command copilot -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $found) {
        throw 'copilot CLI not found on PATH. Pass -CliCommand <path>.'
    }
    return $found.Source
}

function Get-CliText {
    param([string]$Exe, [string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $Exe @Arguments 2>&1
    }
    finally {
        $ErrorActionPreference = $previous
    }
    # Join explicitly: "$array" collapses multi-line output with spaces.
    return (($raw | ForEach-Object { "$_" }) -join "`n")
}

function Get-Subcommands {
    param([string]$HelpText)
    $names = [System.Collections.Generic.HashSet[string]]::new()
    $inCommands = $false
    foreach ($line in ($HelpText -split "`n")) {
        if ($line -match '^\s*Commands:\s*$') { $inCommands = $true; continue }
        if ($inCommands) {
            if ($line -match '^\s*Options:\s*$' -or $line -match '^\s*Arguments:\s*$') { $inCommands = $false; continue }
            $m = [regex]::Match($line, '^\s{2}([a-z][a-z0-9-]*)\s')
            if ($m.Success) { [void]$names.Add($m.Groups[1].Value) }
        }
    }
    return $names
}

$results = [System.Collections.Generic.List[string]]::new()
$failures = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()

function Add-Result {
    param([string]$Level, [string]$Area, [string]$Detail)
    $results.Add(('[{0}] {1}: {2}' -f $Level, $Area, $Detail))
    if ($Level -eq 'FAIL') { $script:failures.Add("$Area — $Detail") }
    if ($Level -eq 'WARN') { $script:warnings.Add("$Area — $Detail") }
}

function Test-ContainsAll {
    param([string]$Area, [string]$Haystack, [string[]]$Needles)
    $missing = @($Needles | Where-Object { $Haystack -notmatch [regex]::Escape($_) })
    if ($missing.Count -gt 0) {
        Add-Result -Level 'FAIL' -Area $Area -Detail ("missing: " + ($missing -join ', '))
    }
    else {
        Add-Result -Level 'PASS' -Area $Area -Detail ("all {0} documented item(s) present" -f $Needles.Count)
    }
}

# --- Locate the CLI ---
try {
    $cli = Resolve-Cli -Requested $CliCommand
}
catch {
    Write-Error $_.Exception.Message
    exit 2
}

# --- Version ---
$versionText = Get-CliText -Exe $cli -Arguments @('version')
$versionMatch = [regex]::Match($versionText, '(\d+\.\d+\.\d+)')
$cliVersion = if ($versionMatch.Success) { $versionMatch.Groups[1].Value } else { 'unknown' }
if ($cliVersion -ne 'unknown' -and $cliVersion -ne $DocumentedCliVersion) {
    Add-Result -Level 'WARN' -Area 'CLI version' -Detail (
        "installed $cliVersion, skill documents $DocumentedCliVersion — re-run the probes and update the baseline table")
}
else {
    Add-Result -Level 'PASS' -Area 'CLI version' -Detail $cliVersion
}

# --- Plugin command surface ---
$pluginHelp = Get-CliText -Exe $cli -Arguments @('plugin', '--help')
$pluginCommands = Get-Subcommands -HelpText $pluginHelp
$missingPlugin = @($ExpectedPluginCommands | Where-Object { -not $pluginCommands.Contains($_) })
if ($missingPlugin.Count -gt 0) {
    Add-Result -Level 'FAIL' -Area 'plugin commands' -Detail ("missing: " + ($missingPlugin -join ', '))
}
else {
    Add-Result -Level 'PASS' -Area 'plugin commands' -Detail "all $($ExpectedPluginCommands.Count) subcommand(s) present"
}
if ($pluginHelp -match 'plugins\b.*alias|alias.*plugins') {
    Add-Result -Level 'PASS' -Area 'plugin alias' -Detail '`copilot plugins` alias documented in --help'
}
else {
    # --help does not advertise the legacy plural alias; probe it functionally
    # instead, because the alias itself is still a documented compatibility surface.
    $aliasOut = Get-CliText -Exe $cli -Arguments @('plugins', '--help')
    if ($aliasOut -match 'Usage: copilot plugin') {
        Add-Result -Level 'PASS' -Area 'plugin alias' -Detail '`copilot plugins` alias resolves to `copilot plugin` (not advertised in --help)'
    }
    else {
        Add-Result -Level 'FAIL' -Area 'plugin alias' -Detail 'legacy `copilot plugins` alias no longer resolves — remove it from the skill'
    }
}

# --- Marketplace surface ---
$marketHelp = Get-CliText -Exe $cli -Arguments @('plugin', 'marketplace', '--help')
$marketCommands = Get-Subcommands -HelpText $marketHelp
$missingMarket = @($ExpectedMarketplaceCommands | Where-Object { -not $marketCommands.Contains($_) })
if ($missingMarket.Count -gt 0) {
    Add-Result -Level 'FAIL' -Area 'marketplace commands' -Detail ("missing: " + ($missingMarket -join ', '))
}
else {
    Add-Result -Level 'PASS' -Area 'marketplace commands' -Detail "all $($ExpectedMarketplaceCommands.Count) subcommand(s) present"
}

# --- Install source formats ---
$installHelp = Get-CliText -Exe $cli -Arguments @('plugin', 'install', '--help')
Test-ContainsAll -Area 'install source formats' -Haystack $installHelp -Needles $ExpectedInstallTokens

# --- Hook environment variables ---
$envHelp = Get-CliText -Exe $cli -Arguments @('help', 'environment')
Test-ContainsAll -Area 'hook env vars' -Haystack $envHelp -Needles $ExpectedHookEnvVars

# --- Install probes (throwaway COPILOT_HOME) ---
if (-not $SkipProbes) {
    $originalHome = $env:COPILOT_HOME
    $probeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("plugin-surface-probe-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $probeHome = Join-Path $probeRoot 'home'
        $null = New-Item -ItemType Directory -Force -Path $probeHome
        $env:COPILOT_HOME = $probeHome

        function New-ProbePlugin {
            param([string]$Name, [string]$PluginSchema, [string]$McpSchema)
            $dir = Join-Path $probeRoot $Name
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $dir 'skills/probe')
            $manifest = @{ '$schema' = $PluginSchema; name = $Name; version = '0.0.1' } | ConvertTo-Json
            Set-Content -LiteralPath (Join-Path $dir 'plugin.json') -Value $manifest
            Set-Content -LiteralPath (Join-Path $dir 'skills/probe/SKILL.md') -Value (
                "---`nname: probe`ndescription: drift probe skill for $Name`n---`n`n# Probe")
            if ($McpSchema) {
                $mcp = @{ '$schema' = $McpSchema; mcpServers = @{} } | ConvertTo-Json
                Set-Content -LiteralPath (Join-Path $dir 'mcp.json') -Value $mcp
            }
            return $dir
        }

        $v1 = New-ProbePlugin -Name 'probe-v1' -PluginSchema 'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json'
        $v1Out = Get-CliText -Exe $cli -Arguments @('plugin', 'install', $v1)
        if ($v1Out -match 'installed successfully') {
            Add-Result -Level 'PASS' -Area 'probe 1.0.0 manifest' -Detail 'accepted'
        }
        else {
            Add-Result -Level 'FAIL' -Area 'probe 1.0.0 manifest' -Detail 'not accepted — baseline claims it installs'
        }
        if ($v1Out -match 'deprecated') {
            Add-Result -Level 'PASS' -Area 'probe direct-install deprecation' -Detail 'warns as documented'
        }
        else {
            Add-Result -Level 'WARN' -Area 'probe direct-install deprecation' -Detail 'no deprecation warning; SKILL.md may overstate it'
        }

        $unsupported = New-ProbePlugin -Name 'probe-v9' -PluginSchema 'https://agent-plugins.org/schemas/9.9.9/plugin.schema.json'
        $unsupportedOut = Get-CliText -Exe $cli -Arguments @('plugin', 'install', $unsupported)
        if ($unsupportedOut -match 'unsupported Agent Plugins version|rejected') {
            Add-Result -Level 'PASS' -Area 'probe unsupported schema' -Detail 'rejected as documented'
        }
        else {
            Add-Result -Level 'FAIL' -Area 'probe unsupported schema' -Detail 'unsupported version was not reported'
        }

        $mismatch = New-ProbePlugin -Name 'probe-mismatch' `
            -PluginSchema 'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json' `
            -McpSchema 'https://agent-plugins.org/schemas/1.1.0/mcp.schema.json'
        $mismatchOut = Get-CliText -Exe $cli -Arguments @('plugin', 'install', $mismatch)
        if ($mismatchOut -match 'targets Agent Plugins .* but plugin\.json targets|Invalid MCP config') {
            Add-Result -Level 'PASS' -Area 'probe mcp schema mismatch' -Detail 'flagged as documented'
        }
        else {
            Add-Result -Level 'FAIL' -Area 'probe mcp schema mismatch' -Detail 'schema mismatch not reported'
        }
    }
    catch {
        Add-Result -Level 'FAIL' -Area 'install probes' -Detail $_.Exception.Message
    }
    finally {
        if ($null -eq $originalHome) { Remove-Item Env:COPILOT_HOME -ErrorAction SilentlyContinue }
        else { $env:COPILOT_HOME = $originalHome }
        Remove-Item -LiteralPath $probeRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
else {
    Add-Result -Level 'SKIP' -Area 'install probes' -Detail 'skipped (-SkipProbes)'
}

# --- Report ---
foreach ($line in $results) { Write-Output $line }

if ($ReportPath) {
    $body = @('# Plugin surface drift report', '', "CLI: ``$cli`` ($cliVersion)", '') + @($results | ForEach-Object { "- $_" })
    Set-Content -LiteralPath $ReportPath -Value ($body -join "`n")
    Write-Output "Report written to $ReportPath"
}

if ($failures.Count -gt 0) {
    Write-Output ("drift: {0} failure(s), {1} warning(s)" -f $failures.Count, $warnings.Count)
    exit 1
}
Write-Output ("no drift: {0} warning(s)" -f $warnings.Count)
exit 0
