<#
.SYNOPSIS
    Installs, repairs, or checks the create_session model guard hook.
.DESCRIPTION
    Installs a byte-identical copy of assets/create-session-model-guard.ps1 as the
    preToolUse guard and merges one canonical registration into hooks.json while
    preserving every unrelated hook and registration. Re-running is idempotent.

    Scope:
      Machine (default) - install $COPILOT_HOME/hooks/create-session-model-guard.ps1
                          and merge into $COPILOT_HOME/hooks/hooks.json with
                          matcher ^create_session$, timeoutSec 30, and a powershell
                          command running pwsh -NoProfile -File <absolute forward-slash path>.
      Repo             - install <RepoRoot>/.github/hooks/create-session-model-guard.ps1
                          and merge into <RepoRoot>/.github/hooks/hooks.json with
                          command pwsh -NoProfile -File .github/hooks/create-session-model-guard.ps1.

    The guard reads the machine manifest owned by copilot-byok at
    $COPILOT_HOME/model-allowlist.json. When that manifest is missing, unreadable,
    or has no active provider this script reports the dependency and points at
    copilot-byok's guided setup, and exits 2 (an explicit dependency failure).
    -Apply still installs/refreshes the files before reporting that dependency.

    After -Apply the installed guard is validated with synthetic stdin payloads:
    a create_session with no model must deny, and a create_session with
    model.default must allow when the manifest exists.

    Exit codes:
      0  installed/current and manifest usable; -Check clean
      1  -Check found a MISSING/STALE guard or registration, or post-apply self-check failed
      2  invalid input (bad arguments, missing bundled asset, invalid hooks.json)
         or unmet manifest dependency (missing/unreadable/no active provider -
         run copilot-byok's guided setup)

.EXAMPLE
    pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Check
.EXAMPLE
    pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Apply
.EXAMPLE
    pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Apply -Scope Repo -RepoRoot C:/Workplace/app
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Check,
    [string]$Scope = 'Machine',
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'
$prefix = 'ensure-session-model-guard:'

if ($Apply -and $Check) { "$prefix ERROR pass either -Apply or -Check"; exit 2 }
if (-not $Apply -and -not $Check) { "$prefix ERROR pass either -Apply or -Check"; exit 2 }
$scopeNorm = "$Scope".Trim().ToLowerInvariant()
if ($scopeNorm -notin @('machine', 'repo')) {
    "$prefix ERROR -Scope must be Machine or Repo (got '$Scope')"
    exit 2
}

function Get-Prop {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($name in $Names) {
            if ($Object.Contains($name) -and $null -ne $Object[$name]) { return $Object[$name] }
        }
        return $null
    }
    foreach ($name in $Names) {
        $p = $Object.PSObject.Properties[$name]
        if ($null -ne $p -and $null -ne $p.Value) { return $p.Value }
    }
    return $null
}

function ConvertTo-LfText {
    param([string]$Text)
    return ($Text -replace "`r`n", "`n")
}

function Get-CopilotHome {
    $homePath = $env:COPILOT_HOME
    if (-not [string]::IsNullOrWhiteSpace($homePath)) { return $homePath }
    $userHome = $HOME
    if ([string]::IsNullOrWhiteSpace($userHome)) {
        $userHome = [Environment]::GetFolderPath('UserProfile')
    }
    return (Join-Path $userHome '.copilot')
}

$repoRootPath = if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    (Get-Location).Path
}
elseif ([System.IO.Path]::IsPathRooted($RepoRoot)) {
    $RepoRoot
}
else {
    Join-Path (Get-Location).Path $RepoRoot
}

$copilotHome = Get-CopilotHome
$manifestPath = Join-Path $copilotHome 'model-allowlist.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    # Self-migration: rename the pre-2026-12-29 llm-providers.json on first run
    # of the updated installer, so install-only upgrades keep working.
    $legacyManifestPath = Join-Path $copilotHome 'llm-providers.json'
    if (Test-Path -LiteralPath $legacyManifestPath -PathType Leaf) {
        try { Move-Item -LiteralPath $legacyManifestPath -Destination $manifestPath -ErrorAction Stop }
        catch { }
    }
}

if ($scopeNorm -eq 'repo') {
    $targetDir = Join-Path (Join-Path $repoRootPath '.github') 'hooks'
    $guardLabel = '.github/hooks/create-session-model-guard.ps1'
    $hooksJsonLabel = '.github/hooks/hooks.json'
    $hookCommand = 'pwsh -NoProfile -File .github/hooks/create-session-model-guard.ps1'
}
else {
    $targetDir = Join-Path $copilotHome 'hooks'
    $guardPathForLabel = Join-Path $targetDir 'create-session-model-guard.ps1'
    $guardLabel = ([System.IO.Path]::GetFullPath($guardPathForLabel)).Replace('\', '/')
    $hooksJsonLabel = ([System.IO.Path]::GetFullPath((Join-Path $targetDir 'hooks.json'))).Replace('\', '/')
    $hookCommand = if ($guardLabel -match '\s') {
        "pwsh -NoProfile -File `"$guardLabel`""
    }
    else {
        "pwsh -NoProfile -File $guardLabel"
    }
}

$guardPath = Join-Path $targetDir 'create-session-model-guard.ps1'
$hooksJsonPath = Join-Path $targetDir 'hooks.json'

$assetPath = Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets') 'create-session-model-guard.ps1'
if (-not (Test-Path -LiteralPath $assetPath -PathType Leaf)) {
    "$prefix ERROR bundled asset missing at $assetPath"
    exit 2
}
$guardSourceText = [System.IO.File]::ReadAllText($assetPath)

$hadHooksFile = Test-Path -LiteralPath $hooksJsonPath -PathType Leaf
$document = $null
if ($hadHooksFile) {
    try {
        $hooksText = [System.IO.File]::ReadAllText($hooksJsonPath)
        if ([string]::IsNullOrWhiteSpace($hooksText)) { throw 'empty hooks.json' }
        $document = $hooksText | ConvertFrom-Json -AsHashtable
    }
    catch {
        "$prefix ERROR $hooksJsonLabel is not valid JSON ($($_.Exception.Message))"
        exit 2
    }
    if ($document -isnot [System.Collections.IDictionary]) {
        "$prefix ERROR $hooksJsonLabel must contain a JSON object"
        exit 2
    }
    if ($document.Contains('hooks') -and $document['hooks'] -isnot [System.Collections.IDictionary]) {
        "$prefix ERROR $hooksJsonLabel has a non-object 'hooks' property"
        exit 2
    }
}

function Test-IsOurEntry {
    param($Entry)
    if ($Entry -isnot [System.Collections.IDictionary]) { return $false }
    return ([string]$Entry['powershell'] -match 'create-session-model-guard\.ps1')
}

function Test-CanonicalEntry {
    param($Entry)
    if ($Entry -isnot [System.Collections.IDictionary]) { return $false }
    if ([string]$Entry['type'] -cne 'command') { return $false }
    if ([string]$Entry['powershell'] -cne $hookCommand) { return $false }
    if ([string]$Entry['matcher'] -cne '^create_session$') { return $false }
    if ($null -eq $Entry['timeoutSec']) { return $false }
    return ([int]$Entry['timeoutSec'] -eq 30)
}

function Get-PreToolUseEntries {
    param($Document)
    if ($Document -isnot [System.Collections.IDictionary]) { return @() }
    if (-not $Document.Contains('hooks') -or $Document['hooks'] -isnot [System.Collections.IDictionary]) { return @() }
    $hooks = $Document['hooks']
    if (-not $hooks.Contains('preToolUse')) { return @() }
    $pre = $hooks['preToolUse']
    if ($null -eq $pre) { return @() }
    return @($pre)
}

function Get-ManifestDependency {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{
            Ok      = $false
            Default = ''
            Message = "$prefix ERROR machine model allowlist manifest missing at $Path - run copilot-byok's guided setup to create model-allowlist.json, then re-run this script"
        }
    }
    $manifest = $null
    try {
        $manifest = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
    }
    catch {
        return @{
            Ok      = $false
            Default = ''
            Message = "$prefix ERROR machine model allowlist manifest at $Path is not valid JSON ($($_.Exception.Message)) - run copilot-byok's guided setup to repair model-allowlist.json, then re-run this script"
        }
    }
    if ($manifest -isnot [System.Collections.IDictionary]) {
        return @{
            Ok      = $false
            Default = ''
            Message = "$prefix ERROR machine model allowlist manifest at $Path must contain a JSON object - run copilot-byok's guided setup to repair model-allowlist.json, then re-run this script"
        }
    }
    $modelSection = Get-Prop -Object $manifest -Names @('model')
    $activeProviders = [System.Collections.Generic.List[string]]::new()
    $activeModels = [System.Collections.Generic.List[string]]::new()
    foreach ($provider in @(Get-Prop -Object $modelSection -Names @('providers'))) {
        if ($null -eq $provider) { continue }
        $active = Get-Prop -Object $provider -Names @('active')
        if ($active -isnot [bool] -or -not $active) { continue }
        $providerId = "$(Get-Prop -Object $provider -Names @('id'))".Trim()
        if (-not [string]::IsNullOrWhiteSpace($providerId)) { $activeProviders.Add($providerId) }
        foreach ($entry in @(Get-Prop -Object $provider -Names @('models'))) {
            if ($null -eq $entry) { continue }
            $modelId = "$(Get-Prop -Object $entry -Names @('id'))".Trim()
            if (-not [string]::IsNullOrWhiteSpace($modelId)) { $activeModels.Add($modelId) }
        }
    }
    if ($activeProviders.Count -eq 0) {
        return @{
            Ok      = $false
            Default = ''
            Message = "$prefix ERROR machine model allowlist manifest at $Path declares no active provider - run copilot-byok's guided setup to activate one, then re-run this script"
        }
    }
    $default = "$(Get-Prop -Object $modelSection -Names @('default'))".Trim()
    if ([string]::IsNullOrWhiteSpace($default) -and $activeModels.Count -gt 0) { $default = $activeModels[0] }
    return @{
        Ok      = $true
        Default = $default
        Message = "$prefix OK manifest $Path (active provider(s): $($activeProviders -join ', '))"
    }
}

function Invoke-GuardSelfCheck {
    param([string]$GuardPath, $Payload)
    $psExe = (Get-Process -Id $PID).Path
    $payloadJson = $Payload | ConvertTo-Json -Depth 10 -Compress
    $out = @($payloadJson | & $psExe -NoProfile -NonInteractive -File $GuardPath 2>$null)
    $exitCode = $LASTEXITCODE
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    $decision = ''
    try {
        $verdict = $text | ConvertFrom-Json
        if ($null -ne $verdict) { $decision = "$($verdict.permissionDecision)" }
    }
    catch { $decision = '' }
    return @{ ExitCode = $exitCode; Text = $text.Trim(); Decision = $decision }
}

if ($Check) {
    $problems = [System.Collections.Generic.List[string]]::new()

    if (-not (Test-Path -LiteralPath $guardPath -PathType Leaf)) {
        $problems.Add("MISSING $guardLabel (run ensure-session-model-guard.ps1 -Apply)")
    }
    else {
        $wiredText = [System.IO.File]::ReadAllText($guardPath)
        if ((ConvertTo-LfText -Text $wiredText) -cne (ConvertTo-LfText -Text $guardSourceText)) {
            $problems.Add("STALE $guardLabel (installed copy differs from the bundled asset - run ensure-session-model-guard.ps1 -Apply)")
        }
    }

    if (-not $hadHooksFile) {
        $problems.Add("MISSING registration in $hooksJsonLabel (run ensure-session-model-guard.ps1 -Apply)")
    }
    else {
        $entries = @(Get-PreToolUseEntries -Document $document)
        $ours = @($entries | Where-Object { Test-IsOurEntry -Entry $_ })
        if ($ours.Count -eq 0) {
            $problems.Add("MISSING registration in $hooksJsonLabel (run ensure-session-model-guard.ps1 -Apply)")
        }
        elseif ($ours.Count -ne 1 -or -not (Test-CanonicalEntry -Entry $ours[0])) {
            $problems.Add("STALE registration in $hooksJsonLabel (run ensure-session-model-guard.ps1 -Apply)")
        }
    }

    $dependency = Get-ManifestDependency -Path $manifestPath
    if (-not $dependency.Ok) {
        foreach ($problem in $problems) { "$prefix $problem" }
        $dependency.Message
        exit 2
    }
    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) { "$prefix $problem" }
        exit 1
    }
    "$prefix OK $guardLabel and its registration in $hooksJsonLabel"
    $dependency.Message
    exit 0
}

$wroteGuard = $false
if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
if (-not (Test-Path -LiteralPath $guardPath -PathType Leaf)) {
    $wroteGuard = $true
}
else {
    $wiredText = [System.IO.File]::ReadAllText($guardPath)
    if ((ConvertTo-LfText -Text $wiredText) -cne (ConvertTo-LfText -Text $guardSourceText)) { $wroteGuard = $true }
}
if ($wroteGuard) {
    [System.IO.File]::WriteAllText($guardPath, $guardSourceText, [System.Text.UTF8Encoding]::new($false))
}

$wroteHooksJson = $false
if ($null -eq $document) {
    $document = [ordered]@{ version = 1; hooks = [ordered]@{ preToolUse = @() } }
    $wroteHooksJson = $true
}
if (-not $document.Contains('hooks')) {
    $document['hooks'] = [ordered]@{ preToolUse = @() }
    $wroteHooksJson = $true
}
$hooks = $document['hooks']
$entries = @(Get-PreToolUseEntries -Document $document)
$ours = @($entries | Where-Object { Test-IsOurEntry -Entry $_ })
if (-not ($ours.Count -eq 1 -and (Test-CanonicalEntry -Entry $ours[0]))) {
    $kept = @($entries | Where-Object { -not (Test-IsOurEntry -Entry $_) })
    $canonicalEntry = [ordered]@{
        type       = 'command'
        powershell = $hookCommand
        matcher    = '^create_session$'
        timeoutSec = 30
    }
    $hooks['preToolUse'] = @($kept + $canonicalEntry)
    $wroteHooksJson = $true
}

if ($wroteHooksJson) {
    $jsonText = ($document | ConvertTo-Json -Depth 10) + [Environment]::NewLine
    $hooksJsonDir = Split-Path -Parent $hooksJsonPath
    if (-not (Test-Path -LiteralPath $hooksJsonDir)) { New-Item -ItemType Directory -Path $hooksJsonDir -Force | Out-Null }
    [System.IO.File]::WriteAllText($hooksJsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
}

if ($wroteGuard) { "$prefix INSTALLED $guardLabel" } else { "$prefix OK $guardLabel" }
if ($wroteHooksJson) { "$prefix INSTALLED registration in $hooksJsonLabel" } else { "$prefix OK registration in $hooksJsonLabel" }

$omittedPayload = [ordered]@{
    toolName = 'create_session'
    toolArgs = [ordered]@{ title = 'self-check'; prompt = 'probe' }
}
$omitted = Invoke-GuardSelfCheck -GuardPath $guardPath -Payload $omittedPayload
$selfCheckFailed = $false
if ($omitted.ExitCode -eq 0 -and $omitted.Decision -eq 'deny') {
    "$prefix OK self-check omitted model -> deny"
}
else {
    "$prefix ERROR self-check omitted model expected deny (exit $($omitted.ExitCode), decision '$($omitted.Decision)', output '$($omitted.Text)')"
    $selfCheckFailed = $true
}

$dependency = Get-ManifestDependency -Path $manifestPath
if (-not $dependency.Ok) {
    $dependency.Message
    if ($selfCheckFailed) { exit 1 }
    exit 2
}

if (-not [string]::IsNullOrWhiteSpace($dependency.Default)) {
    $defaultPayload = [ordered]@{
        toolName = 'create_session'
        toolArgs = [ordered]@{ title = 'self-check'; prompt = 'probe'; model = $dependency.Default }
    }
    $withDefault = Invoke-GuardSelfCheck -GuardPath $guardPath -Payload $defaultPayload
    if ($withDefault.ExitCode -eq 0 -and $withDefault.Decision -eq 'allow') {
        "$prefix OK self-check model.default '$($dependency.Default)' -> allow"
    }
    else {
        "$prefix ERROR self-check model.default '$($dependency.Default)' expected allow (exit $($withDefault.ExitCode), decision '$($withDefault.Decision)', output '$($withDefault.Text)')"
        $selfCheckFailed = $true
    }
}
else {
    "$prefix WARN manifest has no model.default or active model id; skipped allow self-check"
}

if ($selfCheckFailed) { exit 1 }
$dependency.Message
exit 0
