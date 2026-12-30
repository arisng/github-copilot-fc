# KDE Connect PC → phone notification forwarding — facts and diagnosis

## Why not Phone Link / Link to Windows

The Phone Link notification bridge is one-directional: phone → PC only. A Windows toast
raised on the PC stays on the PC. There is no supported PC → phone path in the app.

## How KDE Connect forwards PC notifications

1. On Windows, the `Send notifications` plugin subscribes to the WinRT
   `Windows.UI.Notifications.Management.UserNotificationListener.NotificationChanged`
   event.
2. On each new toast it reads `AppInfo.DisplayInfo.DisplayName` (the app name), the
   `ToastGeneric` text elements (title + body), and optionally the app logo.
3. It sends a `kdeconnect.notification` packet to the paired phone.
4. On Android, the `Notifications` plugin displays it if "Receive notifications" is on.

The listener reads *new* notifications. A toast that never lands in the Notification
Center (transient toast, unregistered AUMID) may never be delivered.

## The root cause found on the first Windows setup

An unpackaged install (winget `KDE.KDEConnect`, MSI to
`%LOCALAPPDATA%\Programs\KDE Connect`) never forwards, even with every plugin enabled:

- `UserNotificationListener.GetAccessStatus()` and `RequestAccessAsync()` both return
  `Allowed` (the global consent store says `Allow`).
- Reading notifications works (`GetNotificationsAsync` returns them).
- **Subscribing to `NotificationChanged` fails** with `HRESULT 0x80070490`
  (`Element not found`) from an unpackaged process — it needs package identity.
- The daemon log shows the plugin loaded and no notification activity; the per-device
  `kdeconnect_sendnotifications\config` (auto-created when the first notification is
  processed) never appears.

Installing the packaged build (`KDE.KDEConnect.AppX`, MSIX, Store package
`KDEe.V.KDEConnect`) fixes it: the same toast is processed and the app is recorded in
`%LOCALAPPDATA%\kdeconnect\<device-id>\kdeconnect_sendnotifications\config`.

Watch for two installs at once: the MSI and the AppX ship their own daemon and they
contend for port 1716 and the shared config directory. Uninstall the MSI before (or
right after) installing the AppX build.

## Verification commands

```powershell
# The packaged app registers an app execution alias for the CLI
kdeconnect-cli --list-devices

# First toast should create this file and list the app name
Get-Content "$env:LOCALAPPDATA\kdeconnect\<device-id>\kdeconnect_sendnotifications\config"

# Consent store (global listener access)
Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\userNotificationListener'

# Fired toasts should be visible in the Notification Center list
# (Win+N) — a transient toast will not appear there

# Send a test toast with the bundled script
pwsh -NoProfile -File "$env:USERPROFILE\.agents\skills\windows-toast-notify\scripts\Send-Toast.ps1" -Title 'Test' -Message 'check phone'
```

## Distinguishing the failure layers

| Check | What it proves |
|-------|----------------|
| `kdeconnect-cli --list-devices` shows the phone reachable | Pairing + network are fine |
| `kdeconnect-cli --ping-msg 'x'` arrives on the phone | KDE Connect transport works (not a notification test) |
| `kdeconnect-cli --list-notifications -d <id>` returns phone notifications | Phone-side Notifications plugin and protocol work |
| Per-device `kdeconnect_sendnotifications\config` exists after a toast | Windows listener subscribed and processed the toast |
| Toast present in Notification Center (Win+N) | The toast is in the list the listener reads |

## Notes

- PowerShell 7 cannot project WinRT types; the bundled script runs the toast call in
  Windows PowerShell 5.1 (`powershell.exe -EncodedCommand`). Setting
  `$ProgressPreference = 'SilentlyContinue'` there keeps type loading from emitting
  CLIXML progress noise on the host's stderr.
- Different Wi-Fi SSIDs on the same router are fine as long as the phone and PC are in
  the same subnet (KDE Connect discovered the phone via LAN across two SSIDs). An
  isolated guest network or a different subnet needs Tailscale or routing.
- The default toast AUMID is Windows PowerShell's registered AUMID
  (`{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe`); KDE
  Connect registers it under the app name "Windows PowerShell".
