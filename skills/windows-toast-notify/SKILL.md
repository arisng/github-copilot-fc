---
name: windows-toast-notify
description: "Send a Windows toast notification that KDE Connect forwards to a paired Android phone, and diagnose forwarding when it stops. USE FOR: raising a desktop toast from a script, pushing a PC alert to a Pixel/Android through KDE Connect, verifying KDE Connect notification forwarding, diagnosing why a Windows toast never reaches the phone. DO NOT USE FOR: ntfy/Pushover/webhook push services, Phone Link (Link to Windows), notifications without a phone target, or mobile push notification apps."
argument-hint: "Title and optional message"
metadata:
  version: 1.2.2
  author: arisng
---

# Windows Toast Notification with KDE Connect Phone Forwarding

Raises a real Windows toast and, when KDE Connect is set up on the device, lets KDE
Connect forward it to the paired phone automatically.

## When to Use

- A script must alert the user on this PC and on their phone at the same time.
- You need to verify or debug KDE Connect PC-to-phone notification forwarding.
- The alert is best-effort and must not block a long-running operation.

Do not use for push services (ntfy, Pushover, Telegram) — those have their own
transport. Phone Link / Link to Windows is phone-to-PC only and cannot be used here;
this skill never depends on it, and the PC should not have the Phone Link app
(`Microsoft.YourPhone`) installed or configured for notification forwarding.

## Procedure

### 1. Send the toast

Run the bundled `Send-Toast.ps1` (in this skill's `scripts` folder) with PowerShell 7:

```powershell
$skill = Join-Path $env:USERPROFILE '.agents\skills\windows-toast-notify'
pwsh -NoProfile -File (Join-Path $skill 'scripts' 'Send-Toast.ps1') -Title 'Build finished' -Message 'main is green'
```

- `-Title` is required; `-Message` and `-AppId` are optional.
- Default `-AppId` is Windows PowerShell's registered AUMID, which exists on every
  Windows install and is the one KDE Connect's listener registers on first use.
- The script shells out to Windows PowerShell 5.1 for the WinRT
  `ToastNotificationManager` call, because PowerShell 7 cannot project WinRT types.
  It exits non-zero and throws when the toast API fails.
- Output is one `PSCustomObject` (`Title`, `Message`, `AppId`, `Sent`).

### 2. Verify delivery

1. The toast appears on this PC and is listed in the Notification Center (Win+N). A
   toast that is not in the Notification Center was never seen by the listener.
2. On the phone, the same title/message arrives as a KDE Connect notification.
3. The first successful toast writes the app into KDE Connect's per-device app list:
   `%LOCALAPPDATA%\kdeconnect\<device-id>\kdeconnect_sendnotifications\config` under
   `[applications]`. If that file is absent after a toast, the Windows listener never
   delivered the event.

## Requirements for phone forwarding

| Layer | Requirement |
|-------|-------------|
| Windows KDE Connect | Install the **packaged** (MSIX / AppX / Microsoft Store) build: `winget install --id KDE.KDEConnect.AppX -e`. The unpackaged MSI/EXE build can read notifications but cannot subscribe to `UserNotificationListener.NotificationChanged` (HRESULT `0x80070490`, "Element not found") — no subscription, no forwarding. |
| Windows plugin | Enable the "Send notifications" plugin for the phone (per-device config `kdeconnect_sendnotificationsEnabled=true`). |
| Windows permission | Notification-listener consent must be Allowed: `HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\userNotificationListener` → `Value = Allow`. |
| Phone app | KDE Connect installed and paired; Notifications plugin enabled with "Notification sync" and "Receive notifications" ON; Android notification access and post-notifications permission granted. |
| Network | Phone reachable on the same subnet. Different SSIDs on one router are fine when both sit in the same `/24`. Away from home, use Tailscale — see "Away from home" below. |

Diagnosis trail and verification commands:
[references/kde-connect-phone-forwarding.md](references/kde-connect-phone-forwarding.md).

## Away from home (Tailscale)

When the phone is not on the PC's LAN (café, cellular, travel), route KDE Connect over
Tailscale instead of relying on broadcast discovery:

1. Tailscale signed in on both devices (same tailnet); phone VPN connected.
2. PC: add the phone's tailnet IP under `[General]` in
   `%LOCALAPPDATA%\kdeconnect\config` as `customDevices=100.x.y.z`, then restart KDE
   Connect.
3. Phone: KDE Connect 3-dot menu → **Add devices by IP** → the PC's tailnet IP.
4. Verify `kdeconnect-cli --list-devices` shows the phone on its `100.x` address as
   `(paired and reachable)`.

The existing trusted pair keeps working from the new addresses — no re-pairing. The PC
must be awake and the phone's Tailscale VPN on; Tailscale does not wake a sleeping PC.
Step-by-step detail and caveats: [references/kde-connect-phone-forwarding.md](references/kde-connect-phone-forwarding.md).

## Avoiding duplicate notifications

Two different mechanisms cause the phone to show the same notification twice. Both are
fixed through KDE Connect's per-application send filter — a `NotifyingApplication`
list in `%LOCALAPPDATA%\kdeconnect\<device-id>\kdeconnect_sendnotifications\config`
that the Windows app UI does not expose. Use the bundled `Set-SendNotificationFilter.ps1`:

```powershell
$skill = Join-Path $env:USERPROFILE '.agents\skills\windows-toast-notify'
pwsh -NoProfile -File (Join-Path $skill 'scripts' 'Set-SendNotificationFilter.ps1') -List
# pwsh -File flattens [string[]] argv: pass one double-quoted comma-separated list
pwsh -NoProfile -File (Join-Path $skill 'scripts' 'Set-SendNotificationFilter.ps1') -App "Outlook,Zalo,Microsoft Teams" -Disable
# restart KDE Connect afterwards
```

When adding an app, the filter name is Windows' `AppInfo.DisplayInfo.DisplayName`. For
packaged apps, read `VisualElements.DisplayName` in `AppxManifest.xml` under
`(Get-AppxPackage *<name>*).InstallLocation`; when the process name and manifest name
differ (for example `Telegram` and `Telegram Desktop`), disable both. Config layout and
diagnosis trail: [references/kde-connect-phone-forwarding.md](references/kde-connect-phone-forwarding.md#duplicate-notifications-the-per-app-filter-file).

| Cause | What the phone shows | Fix |
|-------|----------------------|-----|
| App runs on both devices and notifies on both | Native phone notification + forwarded PC toast | `-Disable` that app in the filter. The PC toast still appears on the PC. |
| Echo loop: KDE Connect mirrors a phone notification to Windows as a toast attributed to the **KDE Connect** app, and the listener forwards it back to the phone | Original phone notification + a copy titled "KDE Connect" (or the mirrored app name) with the same body | `-Disable 'KDE Connect'` — always. This stops phone-originated notifications from bouncing back while PC-originated forwarding keeps working. |

Restart KDE Connect (stop `kdeconnect-app.exe`, relaunch) or reload the daemon after
any filter change — the plugin reads the list at startup.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Toast shows on PC, never on phone | KDE Connect installed from MSI/EXE (unpackaged) | Replace with the AppX/MSIX build and remove the old install — two daemons fight over port 1716 and the config |
| Same | "Send notifications" plugin disabled for the device | Enable it in the KDE Connect app |
| Same | Phone Notifications plugin or "Receive notifications" off | Enable both in the phone app's plugin settings |
| Phone ping arrives, notifications do not | Transport is fine; listener not subscribed or phone receive toggle off | Check the per-device notification config for an app entry; re-check phone toggles |
| Toast not in Windows Notification Center | Toast was transient / AUMID not registered | Use a registered AUMID (the default is) |
| `0x80070490 Element not found` on NotificationChanged | Unpackaged process cannot subscribe | Use the packaged build |
| Away from home, toast stays on PC | Phone Tailscale VPN off, or `customDevices` / phone "Add devices by IP" not set | Turn Tailscale on on both ends and follow "Away from home (Tailscale)" |
| Duplicate notification on the phone | App notifies on both devices, or the "KDE Connect" echo loop | See "Avoiding duplicate notifications" and `Set-SendNotificationFilter.ps1` |

## Anti-patterns

- Do not use Phone Link / Link to Windows (or the Phone Link app, `Microsoft.YourPhone`)
  at all: it only mirrors phone → PC and is not part of this setup. Remove the app if
  present; KDE Connect is the only transport this skill relies on.
- Do not use `msg.exe` or balloon-tip APIs — neither reaches the modern toast listener.
- Do not treat `kdeconnect-cli --ping-msg` as proof of notification forwarding: ping is
  a direct KDE Connect packet, not a Windows toast.
