#Requires -Version 7.0
<#
.SYNOPSIS
    Raises a Windows toast notification that KDE Connect forwards to a paired phone.
.DESCRIPTION
    Builds a ToastText02 notification with the WinRT ToastNotificationManager and
    shows it under the given AppUserModelID. The toast is a regular Windows toast:
    it appears in the Notification Center and, when KDE Connect (packaged/MSIX build)
    has its "Send notifications" plugin enabled, is forwarded to the paired device.

    Windows PowerShell 5.1 runs the WinRT block because PowerShell 7 cannot project
    WinRT types natively. The toast is attributed to the AUMID so KDE Connect can
    resolve an app display name for it.
.PARAMETER Title
    First text line of the toast.
.PARAMETER Message
    Body text of the toast. Empty string shows title only.
.PARAMETER AppId
    AppUserModelID the toast is attributed to. Defaults to Windows PowerShell's
    registered AUMID, which exists on every Windows install and is what KDE
    Connect's notification listener registers on the first toast.
.EXAMPLE
    .\Send-Toast.ps1 -Title 'Build finished' -Message 'main is green'

.EXAMPLE
    .\Send-Toast.ps1 -Title 'Backup done' -Message '12 files copied' -AppId '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
# Last Modified: 2026-12-30
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Title,
    [Parameter(Position = 1)][string]$Message = '',
    [string]$AppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
)

if (-not $IsWindows) {
    throw 'Send-Toast.ps1 sends Windows toast notifications and only runs on Windows.'
}

$winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path $winPs)) {
    throw "Windows PowerShell not found at $winPs (needed for the WinRT toast API)."
}

$payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{
                title   = $Title
                message = $Message
                appId   = $AppId
            } | ConvertTo-Json -Compress)))

$inner = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$a = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PAYLOAD__')) | ConvertFrom-Json

$null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
$null = [Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]
$null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]

$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent(
    [Windows.UI.Notifications.ToastTemplateType]::ToastText02)
$nodes = $xml.GetElementsByTagName('text')
$nodes.Item(0).AppendChild($xml.CreateTextNode($a.title)) | Out-Null
if ($a.message) {
    $nodes.Item(1).AppendChild($xml.CreateTextNode($a.message)) | Out-Null
}

$toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($a.appId).Show($toast)
'@
$inner = $inner.Replace('__PAYLOAD__', $payload)

$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
& $winPs -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded
if ($LASTEXITCODE -ne 0) {
    throw "Toast notification failed (powershell.exe exit code $LASTEXITCODE)."
}

Write-Host "Toast shown: $Title" -ForegroundColor Green
[PSCustomObject]@{
    Title   = $Title
    Message = $Message
    AppId   = $AppId
    Sent    = $true
}
