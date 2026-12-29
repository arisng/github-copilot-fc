<#
.SYNOPSIS
    preToolUse hook: create_session must pass a model served by an active provider.
.DESCRIPTION
    The Agents window harness does not inherit the parent chat's selected model into
    a new session. When create_session omits `model`, the opening turn boots on the
    hosted CAPI baseline (`claude-sonnet-5.5`), which a BYOK-only machine cannot
    serve, and the chat fails with `400 The requested model is not supported.`
    (errorCode: model_not_supported).

    This hook reads the machine manifest owned by copilot-byok
    ($COPILOT_HOME/model-allowlist.json, default ~/.copilot/model-allowlist.json) and
    denies create_session before the request reaches the provider when:
      - `model` is omitted,
      - the manifest is missing, unreadable, or has no active provider,
      - the requested model is not served by an active provider.

    A model is accepted when its provider prefix matches an active provider id OR
    its exact id is listed under an active provider, so a newly released model
    under an active provider is allowed.

    Contract: payload JSON on stdin; one strict JSON verdict on stdout for
    create_session as {"permissionDecision":"allow|deny","permissionDecisionReason":"..."};
    other tools produce no verdict. Exit 0 always (fail closed on internal
    exception by denying).
#>
$ErrorActionPreference = 'Stop'

function Write-Verdict {
    param([string]$Decision, [string]$Reason)
    if ($Decision -ne 'allow' -and $Decision -ne 'deny') { $Decision = 'deny' }
    $json = $null
    try {
        $json = [ordered]@{
            permissionDecision       = $Decision
            permissionDecisionReason = "$Reason"
        } | ConvertTo-Json -Compress -Depth 3
    }
    catch {
        $json = '{"permissionDecision":"deny","permissionDecisionReason":"create_session model guard failed while formatting its verdict. Pass an explicit model from the active provider in $COPILOT_HOME/model-allowlist.json to avoid 400 model_not_supported."}'
    }
    [Console]::Out.WriteLine($json)
    exit 0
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

function Get-CopilotHome {
    $homePath = $env:COPILOT_HOME
    if (-not [string]::IsNullOrWhiteSpace($homePath)) { return $homePath }
    $userHome = $HOME
    if ([string]::IsNullOrWhiteSpace($userHome)) {
        $userHome = [Environment]::GetFolderPath('UserProfile')
    }
    return (Join-Path $userHome '.copilot')
}

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $payload = $raw | ConvertFrom-Json -AsHashtable

    $toolArgs = $null
    $isCreate = $false
    $toolCalls = Get-Prop -Object $payload -Names @('toolCalls')
    if ($null -ne $toolCalls) {
        foreach ($call in @($toolCalls)) {
            if ($null -eq $call) { continue }
            $callName = Get-Prop -Object $call -Names @('name', 'toolName')
            if ("$callName" -ceq 'create_session') {
                $toolArgs = Get-Prop -Object $call -Names @('args', 'arguments', 'toolArgs')
                $isCreate = $true
                break
            }
        }
    }
    else {
        $toolName = Get-Prop -Object $payload -Names @('toolName', 'name')
        if ($null -eq $toolName -or "$toolName" -cne 'create_session') { exit 0 }
        $isCreate = $true
        $toolArgs = Get-Prop -Object $payload -Names @('toolArgs', 'tool_input', 'arguments')
    }
    if (-not $isCreate) { exit 0 }

    if ($null -eq $toolArgs) { $toolArgs = [ordered]@{} }
    if ($toolArgs -is [string]) {
        if ([string]::IsNullOrWhiteSpace($toolArgs)) {
            $toolArgs = [ordered]@{}
        }
        else {
            try { $toolArgs = $toolArgs | ConvertFrom-Json -AsHashtable }
            catch { $toolArgs = [ordered]@{} }
        }
    }

    $manifestPath = Join-Path (Get-CopilotHome) 'model-allowlist.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        # Self-migration: machines that only install the updated skill still
        # hold the pre-2026-12-29 llm-providers.json. Rename it on first run.
        $legacyPath = Join-Path (Get-CopilotHome) 'llm-providers.json'
        if (Test-Path -LiteralPath $legacyPath -PathType Leaf) {
            try { Move-Item -LiteralPath $legacyPath -Destination $manifestPath -ErrorAction Stop }
            catch { }
        }
    }
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        Write-Verdict 'deny' "create_session requires an explicit model, but the machine model allowlist manifest is missing at '$manifestPath'. Run copilot-byok's guided setup to write it, then pass model.default to create_session. An omitted model boots the new chat on the hosted baseline claude-sonnet-5.5 and fails with 400 model_not_supported."
    }

    $manifest = $null
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
    }
    catch {
        Write-Verdict 'deny' "create_session requires an explicit model, but the machine manifest '$manifestPath' is not valid JSON: $($_.Exception.Message). Run copilot-byok's guided setup to repair it, then pass an active provider's model id. An omitted or unsupported model fails with 400 model_not_supported."
    }
    if ($manifest -isnot [System.Collections.IDictionary]) {
        Write-Verdict 'deny' "create_session requires an explicit model, but the machine manifest '$manifestPath' must contain a JSON object. Run copilot-byok's guided setup to repair it; an omitted model fails with 400 model_not_supported."
    }

    $modelSection = Get-Prop -Object $manifest -Names @('model')
    $default = "$(Get-Prop -Object $modelSection -Names @('default'))".Trim()
    $activeProviders = [System.Collections.Generic.List[string]]::new()
    $activeModels = [System.Collections.Generic.List[string]]::new()

    foreach ($provider in @(Get-Prop -Object $modelSection -Names @('providers'))) {
        if ($null -eq $provider) { continue }
        $active = Get-Prop -Object $provider -Names @('active')
        if ($active -isnot [bool] -or -not $active) { continue }
        $providerId = "$(Get-Prop -Object $provider -Names @('id'))".Trim()
        if (-not [string]::IsNullOrWhiteSpace($providerId) -and -not $activeProviders.Contains($providerId)) {
            $activeProviders.Add($providerId)
        }
        foreach ($entry in @(Get-Prop -Object $provider -Names @('models'))) {
            if ($null -eq $entry) { continue }
            $modelId = "$(Get-Prop -Object $entry -Names @('id'))".Trim()
            if (-not [string]::IsNullOrWhiteSpace($modelId) -and -not $activeModels.Contains($modelId)) {
                $activeModels.Add($modelId)
            }
        }
    }

    if ($activeProviders.Count -eq 0) {
        Write-Verdict 'deny' "create_session requires an explicit model, but '$manifestPath' declares no active provider. Run copilot-byok's guided setup to activate one, then pass an active provider's model id. An omitted or unsupported model fails with 400 model_not_supported."
    }

    $available = if ($activeModels.Count -gt 0) { $activeModels -join ', ' } else { '(none listed)' }
    $suggestion = if (-not [string]::IsNullOrWhiteSpace($default)) {
        $default
    }
    elseif ($activeModels.Count -gt 0) {
        $activeModels[0]
    }
    else {
        ''
    }
    $suggestionPhrase = if (-not [string]::IsNullOrWhiteSpace($suggestion)) {
        "Pass model '$suggestion'"
    }
    else {
        'Pass a model listed under an active provider'
    }

    $requested = "$(Get-Prop -Object $toolArgs -Names @('model'))".Trim()
    if ([string]::IsNullOrWhiteSpace($requested)) {
        Write-Verdict 'deny' "create_session has no model argument. $suggestionPhrase (model.default in $manifestPath). Available: $available. The harness does not inherit the parent model: an omitted model boots the new chat on the hosted baseline claude-sonnet-5.5 (chat:capi), which this machine rejects with 400 model_not_supported. Retry the create_session call with model '$suggestion'."
    }

    $requestedProvider = if ($requested.Contains('/')) { ($requested -split '/', 2)[0] } else { $requested }
    $servedBy = $null
    if ($activeProviders.Contains($requestedProvider)) {
        $servedBy = $requestedProvider
    }
    elseif ($activeModels.Contains($requested)) {
        foreach ($provider in @(Get-Prop -Object $modelSection -Names @('providers'))) {
            if ($null -eq $provider) { continue }
            $active = Get-Prop -Object $provider -Names @('active')
            if ($active -isnot [bool] -or -not $active) { continue }
            $providerId = "$(Get-Prop -Object $provider -Names @('id'))".Trim()
            foreach ($entry in @(Get-Prop -Object $provider -Names @('models'))) {
                $modelId = "$(Get-Prop -Object $entry -Names @('id'))".Trim()
                if ($modelId -ceq $requested) { $servedBy = $providerId; break }
            }
            if ($null -ne $servedBy) { break }
        }
        if ($null -eq $servedBy) { $servedBy = $requestedProvider }
    }

    if ($null -eq $servedBy) {
        Write-Verdict 'deny' "create_session model '$requested' is not served by an active provider in $manifestPath (active providers: $($activeProviders -join ', '); available models: $available). $suggestionPhrase to avoid 400 model_not_supported."
    }

    Write-Verdict 'allow' "create_session model '$requested' is served by active provider '$servedBy' in $manifestPath."
}
catch {
    Write-Verdict 'deny' "create_session model guard failed ($($_.Exception.Message)). Pass an explicit model from an active provider in `$COPILOT_HOME/model-allowlist.json (default ~/.copilot/model-allowlist.json) to avoid the 400 model_not_supported opening-turn failure."
}
