---
name: windows-toast-notify
description: "Send a Windows toast notification that KDE Connect forwards to a paired Android phone, and diagnose forwarding when it stops. USE FOR: raising a desktop toast from a script, pushing a PC alert to a Pixel/Android through KDE Connect, verifying KDE Connect notification forwarding, diagnosing why a Windows toast never reaches the phone. DO NOT USE FOR: ntfy/Pushover/webhook push services, Phone Link (Link to Windows), notifications without a phone target, or mobile push notification apps."
argument-hint: "Title and optional message"
metadata:
  version: 1.0.0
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
transport. Phone Link / Link to Windows is phone-to-PC only and cannot be used here.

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
| Network | Phone reachable on the same subnet. Different SSIDs on one router are fine when both sit in the same `/24`. A phone on another network needs Tailscale or routing. |

Diagnosis trail and verification commands:
[references/kde-connect-phone-forwarding.md](references/kde-connect-phone-forwarding.md).

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Toast shows on PC, never on phone | KDE Connect installed from MSI/EXE (unpackaged) | Replace with the AppX/MSIX build and remove the old install — two daemons fight over port 1716 and the config |
| Same | "Send notifications" plugin disabled for the device | Enable it in the KDE Connect app |
| Same | Phone Notifications plugin or "Receive notifications" off | Enable both in the phone app's plugin settings |
| Phone ping arrives, notifications do not | Transport is fine; listener not subscribed or phone receive toggle off | Check the per-device notification config for an app entry; re-check phone toggles |
| Toast not in Windows Notification Center | Toast was transient / AUMID not registered | Use a registered AUMID (the default is) |
| `0x80070490 Element not found` on NotificationChanged | Unpackaged process cannot subscribe | Use the packaged build |

## Anti-patterns

- Do not use Phone Link / Link to Windows for PC-to-phone; it only mirrors phone → PC.
- Do not use `msg.exe` or balloon-tip APIs — neither reaches the modern toast listener.
- Do not treat `kdeconnect-cli --ping-msg` as proof of notification forwarding: ping is
  a direct KDE Connect packet, not a Windows toast.
