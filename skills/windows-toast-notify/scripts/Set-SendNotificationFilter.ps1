#Requires -Version 7.0
<#
.SYNOPSIS
    Lists or toggles KDE Connect's per-application "Send notifications" forwarding filter.
.DESCRIPTION
    KDE Connect's Windows "Send notifications" plugin keeps a per-application list
    (NotifyingApplication entries: name, icon, active, blacklistExpression) in a
    KConfig file at
    %LOCALAPPDATA%\kdeconnect\<device-id>\kdeconnect_sendnotifications\config.

    The Windows app UI exposes only the general plugin options, so this script edits
    the variant-encoded entries directly: setting an application's active flag to
    false stops Windows toasts from that application being forwarded to the phone.

    Disable the "KDE Connect" application to stop the echo loop: KDE Connect mirrors
    phone notifications to Windows as toasts attributed to itself, and an active
    "KDE Connect" entry forwards those mirrored toasts back to the phone.
.PARAMETER App
    Application display names to change, as Windows reports them. Under
    `pwsh -File`, pass one comma-separated string (quotes stripped):
    -App "Outlook,Zalo,Microsoft Teams".
.PARAMETER Disable
    Sets the active flag of each -App entry to false (do not forward).
.PARAMETER Enable
    Sets the active flag of each -App entry to true (forward).
.PARAMETER List
    Prints the current per-application filter table and exits.
.PARAMETER DeviceId
    KDE Connect device id. Defaults to the only device directory that has a
    send-notifications config.
.PARAMETER ConfigPath
    Full path to the send-notifications config file. Overrides -DeviceId.
.EXAMPLE
    .\Set-SendNotificationFilter.ps1 -List

.EXAMPLE
    .\Set-SendNotificationFilter.ps1 -App "Outlook,Zalo,Microsoft Teams,KDE Connect" -Disable
# Last Modified: 2026-12-30
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Position = 0)]
    [string[]]$App = @(),
    [Parameter()]
    [switch]$Disable,
    [Parameter()]
    [switch]$Enable,
    [Parameter()]
    [switch]$List,
    [Parameter()]
    [string]$DeviceId,
    [Parameter()]
    [string]$ConfigPath
)

if (-not $IsWindows) {
    throw 'Set-SendNotificationFilter.ps1 edits KDE Connect config on Windows only.'
}
if ($Disable -and $Enable) {
    throw 'Specify either -Disable or -Enable, not both.'
}

# pwsh -File flattens [string[]] argv into one comma-joined string.
$appNames = @(
    $App | ForEach-Object {
        ([string]$_).Split(',') | ForEach-Object {
            $name = $_.Trim().Trim([char[]]@("'", '"'))
            if ($name) { $name }
        }
    } | Select-Object -Unique
)

if (-not $List -and -not $appNames -and -not ($Disable -or $Enable)) {
    throw 'Specify -List, or -App with -Disable or -Enable.'
}
if (-not $List -and $appNames -and -not ($Disable -or $Enable)) {
    throw 'Specify -Disable or -Enable together with -App.'
}

function Resolve-ConfigPath {
    if ($ConfigPath) { return $ConfigPath }
    $root = Join-Path $env:LOCALAPPDATA 'kdeconnect'
    $candidates = @(if ($DeviceId) {
            Join-Path $root (Join-Path $DeviceId 'kdeconnect_sendnotifications\config')
        }
        else {
            Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                Join-Path $_.FullName 'kdeconnect_sendnotifications\config'
            } | Where-Object { Test-Path $_ }
        })
    if ($candidates.Count -ne 1) {
        throw "Expected one KDE Connect send-notifications config, found $($candidates.Count). Pass -DeviceId or -ConfigPath. Candidates: $($candidates -join ', ')"
    }
    return $candidates[0]
}

function ConvertFrom-KdeEscaped([string]$s) {
    $out = [System.Collections.Generic.List[byte]]::new()
    $i = 0
    while ($i -lt $s.Length) {
        $c = $s[$i]
        if ($c -eq '\') {
            $i++
            $n = $s[$i]
            if ($n -eq '0') { $out.Add(0) }
            elseif ($n -eq 'x') {
                $hex = ''
                $i++
                while ($i -lt $s.Length -and $hex.Length -lt 2 -and $s[$i] -match '[0-9a-fA-F]') {
                    $hex += $s[$i]
                    $i++
                }
                $out.Add([Convert]::ToByte($hex, 16))
                $i--
            }
            else { $out.Add([byte][char]$n) }
        }
        else { $out.Add([byte][char]$c) }
        $i++
    }
    return $out.ToArray()
}

function ConvertTo-KdeEscaped([byte[]]$bytes, [int]$from, [int]$to, [bool]$hexRule) {
    $sb = [System.Text.StringBuilder]::new()
    for ($i = $from; $i -le $to; $i++) {
        $x = $bytes[$i]
        $ch = [char]$x
        if ($x -eq 0) { [void]$sb.Append('\0') }
        elseif ($x -lt 0x20 -or $x -ge 0x7f -or $x -eq 0x5c -or ($hexRule -and ($ch -match '[0-9A-Fa-f]'))) {
            [void]$sb.Append('\x' + $x.ToString('x'))
        }
        else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

function ConvertFrom-EntryVariant([string]$inner) {
    $b = ConvertFrom-KdeEscaped $inner
    $nameLen = ($b[29] -shl 24) -bor ($b[30] -shl 16) -bor ($b[31] -shl 8) -bor $b[32]
    $name = [Text.Encoding]::BigEndianUnicode.GetString($b, 33, $nameLen)
    $activeIndex = 33 + $nameLen + 4
    [PSCustomObject]@{
        Name          = $name
        Active        = ($b[$activeIndex] -eq 1)
        ActiveIndex   = $activeIndex
        Bytes         = $b
    }
}

function ConvertTo-EntryVariant([byte[]]$b) {
    (ConvertTo-KdeEscaped $b 0 7 $false) +
    (ConvertTo-KdeEscaped $b 8 27 $false) +
    (ConvertTo-KdeEscaped $b 28 28 $false) +
    (ConvertTo-KdeEscaped $b 29 ($b.Length - 1) $true)
}

function New-EntryBytes([string]$name, [bool]$active) {
    $nameBytes = [Text.Encoding]::BigEndianUnicode.GetBytes($name)
    $bytes = [System.Collections.Generic.List[byte]]::new()
    $bytes.AddRange([byte[]](0, 0, 0, 0x7f, 0, 0, 0, 0x15))
    $bytes.AddRange([Text.Encoding]::ASCII.GetBytes('NotifyingApplication'))
    $bytes.Add(0)
    $len = $nameBytes.Length
    $bytes.Add([byte](($len -shr 24) -band 0xff))
    $bytes.Add([byte](($len -shr 16) -band 0xff))
    $bytes.Add([byte](($len -shr 8) -band 0xff))
    $bytes.Add([byte]($len -band 0xff))
    $bytes.AddRange($nameBytes)
    $bytes.AddRange([byte[]](0xff, 0xff, 0xff, 0xff))
    $bytes.Add([byte]$(if ($active) { 1 } else { 0 }))
    $bytes.AddRange([byte[]](0xff, 0xff, 0xff, 0xff))
    return $bytes.ToArray()
}

$path = Resolve-ConfigPath
if (-not (Test-Path $path)) {
    throw "KDE Connect send-notifications config not found: $path (send one toast first so the app list is created)."
}

$lines = [System.Collections.Generic.List[string]]::new()
Get-Content $path | ForEach-Object { $lines.Add($_) }

$entries = @()
foreach ($line in $lines) {
    if ($line -match '^(\d+)\\value=@Variant\((.+)\)$') {
        $e = ConvertFrom-EntryVariant $Matches[2]
        $e | Add-Member -NotePropertyName Key -NotePropertyValue ([int]$Matches[1])
        $entries += $e
    }
}

if ($List) {
    $entries | Sort-Object Name | Select-Object @{n = 'Key'; e = { $_.Key } }, Name, @{n = 'Active'; e = { $_.Active } } |
        Format-Table -AutoSize
    return
}

$changed = $false
$measure = $entries | Measure-Object -Property Key -Maximum
$nextKey = if ($null -eq $measure) { 1 } else { [int]$measure.Maximum + 1 }
foreach ($name in $appNames) {
    $entry = $entries | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $entry) {
        if ($Enable) {
            Write-Warning "'$name' has no entry yet — it is created on its first notification, already active. Nothing to enable."
            continue
        }
        if ($PSCmdlet.ShouldProcess($name, 'Add disabled entry')) {
            $entries += [PSCustomObject]@{
                Key         = $nextKey
                Name        = $name
                Active      = $false
                ActiveIndex = -1
                Bytes       = (New-EntryBytes $name $false)
            }
            $nextKey++
            $changed = $true
            Write-Host "Added disabled entry: $name" -ForegroundColor Green
        }
        continue
    }
    if ($entry.Active -eq (-not $Disable)) {
        Write-Host "Already $(if ($entry.Active) { 'enabled' } else { 'disabled' }): $name" -ForegroundColor DarkGray
        continue
    }
    if ($PSCmdlet.ShouldProcess($name, "Set active=$(-not $Disable)")) {
        $entry.Bytes[$entry.ActiveIndex] = [byte]$(if ($Disable) { 0 } else { 1 })
        $entry.Active = -not $Disable
        $changed = $true
        Write-Host "Set active=$($entry.Active): $name" -ForegroundColor Green
    }
}

if ($changed -and $PSCmdlet.ShouldProcess($path, 'Write config')) {
    $backup = "$path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item $path $backup -Force
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add('[applications]')
    $out.Add("size=$($entries.Count)")
    foreach ($e in $entries) {
        $out.Add("$($e.Key)\value=@Variant($(ConvertTo-EntryVariant $e.Bytes))")
    }
    [IO.File]::WriteAllText($path, (($out -join "`r`n") + "`r`n"), [Text.Encoding]::UTF8)
    Write-Host "Config written (backup: $backup)" -ForegroundColor Green
    Write-Host 'Restart KDE Connect for the change to take effect (stop kdeconnect-app.exe and relaunch it).' -ForegroundColor Yellow
}
