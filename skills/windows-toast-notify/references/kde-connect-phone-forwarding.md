# KDE Connect PC → phone notification forwarding — facts and diagnosis

## Why not Phone Link / Link to Windows

The Phone Link notification bridge is one-directional: phone → PC only. A Windows toast
raised on the PC stays on the PC. There is no supported PC → phone path in the app.

This setup does not use Phone Link / Link to Windows at all. The Phone Link app is
`Microsoft.YourPhone`; remove it on the PC if present (per-user, no elevation required):

```powershell
Get-AppxPackage -Name 'Microsoft.YourPhone' | Remove-AppxPackage
```

Note: `MicrosoftWindows.CrossDevice` (the OS Cross Device Experience host) is a Windows
system component and is not the Phone Link app — leave it alone. KDE Connect is the
only PC → phone notification transport.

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

## Away from home: KDE Connect over Tailscale

KDE Connect's LAN discovery is UDP broadcast / mDNS and does not cross Tailscale. The
documented manual-address path does — and an existing trusted pair keeps working from
the new addresses, so no re-pairing is needed.

1. Install and sign in to Tailscale on both the PC and the phone; use the same tailnet.
2. On the PC, add the phone's tailnet IP to `%LOCALAPPDATA%\kdeconnect\config` under
   `[General]` (`kdeconnectcore.dll` reads this key):

   ```ini
   [General]
   keyAlgorithm=EC
   customDevices=100.109.62.80
   ```

3. Restart KDE Connect (stop `kdeconnect-app.exe` and relaunch it from the Start Menu
   or `shell:AppsFolder\<PackageFamilyName>!KDEe.V.KDEConnect`).
4. On the phone, open KDE Connect → 3-dot menu → **Add devices by IP** → enter the PC's
   tailnet IP (or its MagicDNS name).
5. Verify on the PC: `kdeconnect-cli --list-devices` should report the phone on its
   `100.x.y.z` address as `(paired and reachable)`.

Requirements and caveats:

- The phone must have the Tailscale VPN connected while away from home (ideally
  always-on). With the VPN off, the phone is offline in the tailnet and the toast stays
  on the PC.
- The PC must be awake; Tailscale does not wake a sleeping PC.
- The PC daemon listens on all interfaces (port 1716) and the Windows firewall rule for
  `kdeconnectd.exe` covers Private and Public profiles; the Tailscale interface is
  Private, so inbound is allowed.
- Tailscale IPs are stable per device; MagicDNS names are friendlier in config.

## Duplicate notifications: the per-app filter file

The plugin keeps a per-application list in
`%LOCALAPPDATA%\kdeconnect\<device-id>\kdeconnect_sendnotifications\config`:

- Plain-text KConfig, `[applications]` section, keys `N\value=@Variant(...)`, plus
  `size=N`.
- Each value is a `NotifyingApplication` variant: Qt-serialized
  `name` (UTF-16BE QString), null `icon`, one-byte `active` bool, null
  `blacklistExpression`.
- The Windows KDE Connect app UI does not expose this list (its plugin QML shows only
  the general options), so the bundled `Set-SendNotificationFilter.ps1` edits it and
  `-List` prints it.
- Each name must match Windows' `AppInfo.DisplayInfo.DisplayName` exactly. For a
  packaged app, read `VisualElements.DisplayName` from `AppxManifest.xml` at
  `(Get-AppxPackage *<name>*).InstallLocation`; when the process name and manifest
  name differ (for example `Telegram` and `Telegram Desktop`), disable both.
- Reading the live toast list through `UserNotificationListener` in Windows PowerShell
  5.1 is unreliable: use `$listener = [UserNotificationListener]::Current` (not static),
  `Windows.UI.Notifications.NotificationKinds`, and expect `GetNotificationsAsync` to
  return an unprojected `System.__ComObject`. The manifest check above is cheaper and
  needs no WinRT projection.

Two failure modes produce duplicates on the phone:

1. **App on both devices.** Its Android push and its forwarded Windows toast both
   arrive. Fix: disable that app name in the filter; PC toasts keep working.
2. **Echo loop through KDE Connect itself.** On Windows, KDE Connect mirrors *phone*
   notifications to the desktop as toasts attributed to the **KDE Connect** app (the
   toast text is the phone app's title + body). The send-notifications listener sees
   that toast and, because the `KDE Connect` entry is active, forwards it back to the
   phone — the phone shows the original plus a copy. Confirmed on a live setup: the
   "KDE Connect" toast carried the phone app's title and body (`Zalo | …`). Fix:
   disable the `KDE Connect` entry.

Restart KDE Connect after editing — the plugin loads the list at startup.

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
