---
name: googleworkspace-cli
description: Unified CLI interface for Google Workspace APIs (Drive, Gmail, Calendar, Sheets, Docs, Chat, Admin, etc.) with structured output and multi-service support
metadata:
  version: 0.1.1
  author: arisng
---

# Google Workspace CLI Agent Skill

## Overview

The **googleworkspace-cli** agent skill provides a unified, production-ready interface to 18+ Google Workspace services through the `gws` command-line tool. It eliminates authentication boilerplate, API fragmentation, and credential management complexity—enabling Copilot agents to orchestrate email campaigns, calendar workflows, document collaboration, and admin tasks without manually learning each service's API. Use this skill when agents need to integrate with enterprise Google Workspace environments, automate workflows across multiple services, or manage bulk operations securely.

---

## What It Does

- **Gmail operations**: Search, send, reply, label, archive, and thread management with full-text query support
- **Drive management**: Create, upload, share, manage permissions, organize folders, and handle team drives
- **Calendar automation**: Query events, check attendee availability, create meetings, handle recurring patterns
- **Sheets integration**: Read, write, append data, use formulas, and export spreadsheets
- **Docs creation**: Create documents, append content, insert tables, manage collaborators
- **Chat messaging**: Post messages to spaces, create threads, manage channels
- **Admin operations**: Create/suspend users, manage groups, configure org policies, run admin reports
- **Batch operations**: Bulk create/update/delete with automatic pagination and error recovery
- **Multi-format output**: JSON, CSV, YAML, and human-readable table formats natively supported
- **Dry-run & validation**: Preview changes before executing destructive operations; automatic input sanitization

---

## Installation & Setup

### 1. Install the gws CLI Tool

```powershell
# Windows (using Scoop or manual download)
scoop install gws

# Or download from GitHub directly
Invoke-WebRequest -Uri "https://github.com/googleworkspace/cli/releases/download/latest/gws-windows-amd64.exe" `
  -OutFile "$env:PROGRAMFILES\gws\gws.exe"

# Linux/macOS
curl -L https://github.com/googleworkspace/cli/releases/download/latest/gws-linux-amd64 -o /usr/local/bin/gws
chmod +x /usr/local/bin/gws
```

### 2. Authenticate with Google Workspace

```powershell
# Interactive OAuth2 flow (one-time setup)
gws auth setup

# Verify authentication status
gws auth status

# Output:
# Account: user@example.com
# Domain: example.com
# Scopes: gmail,drive,calendar,sheets,docs,chat,admin
# Expires: 2026-05-01
```

### 3. Optional: Export Credentials for CI/Headless Environments

```powershell
# Export authentication token for non-interactive use
gws auth export --format env >> .env

# Then load in CI/CD pipeline
cat .env | docker run --env-file /dev/stdin gws:latest gws gmail search --query "from:team"
```

### 4. Verify Installation

```powershell
# Test connectivity to all services
gws health check

# List available services
gws service list

# Test a simple Gmail operation
gws gmail search --query "is:unread" --limit 1 --output json
```

---

## Quick Start Examples

### Example 1: Search Emails and Apply Labels

**Scenario**: Find urgent emails from leadership and tag them with a custom label.

```powershell
# Search for urgent emails
$emails = gws gmail search --query 'from:(boss@example.com OR ceo@example.com) subject:(urgent OR critical)' `
  --limit 50 --output json | ConvertFrom-Json

# Apply "Urgent" label to each email
foreach ($email in $emails.messages) {
    gws gmail modify --id $email.id `
      --add-label-ids "URGENT" `
      --remove-label-ids "INBOX" `
      --output json
}

# Send auto-reply to sender
$firstEmail = $emails.messages[0]
gws gmail send `
  --to $firstEmail.headers.From `
  --subject "Re: $($firstEmail.headers.Subject)" `
  --body "I've received your urgent message and prioritized it. Will respond within 2 hours." `
  --output json
```

### Example 2: Create Shared Document and Notify Team

**Scenario**: Create a meeting notes document, share it with the team, and send a calendar invite.

```powershell
# Create a new Google Doc
$doc = gws docs create --title "Team Meeting - Q2 Planning" `
  --description "Collaborative notes and action items" `
  --output json | ConvertFrom-Json

$docId = $doc.documentId

# Share document with team (editor access)
gws drive share --file-id $docId `
  --role editor `
  --emails-file teams.txt `
  --output json

# Insert initial content
gws docs append --document-id $docId `
  --text "# Meeting Agenda

## Topics
- Q2 OKRs
- Resource Planning
- Timeline

## Notes
(To be filled in during meeting)

## Action Items
- [ ] Action 1
- [ ] Action 2
" `
  --output json

# Create calendar event and invite attendees
gws calendar create `
  --summary "Team Meeting - Q2 Planning" `
  --start "2026-04-15T10:00:00Z" `
  --end "2026-04-15T11:00:00Z" `
  --attendees-file teams.txt `
  --conference-type hangoutsMeet `
  --description "Meeting notes: $(https://docs.google.com/document/d/$docId/edit)" `
  --output json
```

### Example 3: Query Calendar and Find Available Meeting Slots

**Scenario**: Find when all team members are available and suggest optimal meeting times.

```powershell
# List attendees
$attendees = @("alice@example.com", "bob@example.com", "charlie@example.com")

# Check availability for next 5 business days
$startTime = (Get-Date).AddDays(1).ToUniversalTime().ToString('o')
$endTime = (Get-Date).AddDays(6).ToUniversalTime().ToString('o')

$freebusy = gws calendar freebusy `
  --emails $attendees `
  --time-min $startTime `
  --time-max $endTime `
  --output json | ConvertFrom-Json

# Analyze results to find best time slots (3+ hours of free time for all)
$availability = @()
foreach ($slot in $freebusy.calendars) {
    if ($slot.busy.Count -lt 2) {  # Less than 2 busy blocks = mostly free
        $availability += $slot
    }
}

Write-Host "Best times for all attendees:"
$availability | ForEach-Object { Write-Host "  $_" }

# Create meeting at suggested time
if ($availability.Count -gt 0) {
    gws calendar create `
      --summary "Team Sync" `
      --start "2026-04-16T14:00:00Z" `
      --end "2026-04-16T15:00:00Z" `
      --attendees $attendees `
      --conference-type hangoutsMeet `
      --output json
}
```

---

## Key Capabilities

Per-service command examples (60+) live in the
[commands by service](references/command-reference.md) reference:

- **Gmail** - search, read, send, labels, batch modify, archive
- **Drive** - list, create, upload, share, permissions, audit
- **Calendar** - events, recurrence, free/busy, availability
- **Sheets** - read, write, append, batch update, CSV export
- **Docs** - create, append, tables, images, comments
- **Chat** - spaces, messages, cards, membership
- **Admin** - users, groups, org units, license reports

---

## Common Patterns

Four end-to-end workflows with full code live in the
[common patterns](references/common-patterns.md) reference:

1. Read email -> parse data -> write to sheet
2. Query calendar conflicts -> suggest slots -> create event
3. List files -> check permissions -> audit security
4. Batch create -> track status -> notify on completion

---

## Security & Best Practices

### Credential Storage

- **OS Native Storage**: Credentials are stored using the OS credential manager:
  - **Windows**: Credential Manager (`cmdkey` CLI)
  - **macOS**: Keychain (`security` CLI)
  - **Linux**: `pass` (encrypted GPG store)
- **Never logged**: Credentials never appear in logs or agent output
- **Automatic refresh**: OAuth2 tokens automatically refreshed before expiry

### OAuth2 Scopes

Principle of least privilege: Request only required scopes during authentication.

```powershell
# Request specific scopes (not all)
gws auth setup --scopes "gmail.send,gmail.readonly,calendar.readonly"

# Check current scopes
gws auth status

# Revoke token if needed
gws auth revoke
```

Common scopes:

- `gmail.readonly` — Read emails only
- `gmail.send` — Send emails
- `gmail.modify` — Modify labels, archive, etc.
- `calendar.events` — Create/modify calendar events
- `drive.readonly` — Read files (not modify)
- `drive.file` — Create/modify files created by app only
- `sheets.readonly` — Read spreadsheets
- `admin.directory.user.readonly` — Read-only admin access

### Dry-Run Mode

Always use `--dry-run` before destructive operations:

```powershell
# Preview without executing
gws gmail batch-modify --ids "msg1,msg2,msg3" `
  --remove-labels "INBOX" `
  --dry-run --output json

# If output looks correct, execute
gws gmail batch-modify --ids "msg1,msg2,msg3" `
  --remove-labels "INBOX" `
  --output json
```

### Input Sanitization

All inputs are validated to prevent injection attacks:

```powershell
# Sanitization is automatic:
# - Path traversal blocked: gws drive upload --file "../../secret.txt" → ERROR
# - SQL injection prevention: gws admin list-users --query "'; DROP TABLE--" → ERROR
# - Command injection: Special characters escaped automatically
# - XPath attacks: XML input validated against schema

# Explicitly sanitize if needed
gws admin create-user --first-name $input `
  --sanitize `  # Removes HTML, scripts, etc.
  --output json
```

### Audit Logging

All API calls are logged to a secure audit log:

```powershell
# View audit logs
gws logs list --since "1 hour ago" --output json

# Filter by operation
gws logs list --operation "gmail.send" --output json

# Export audit logs (CSV for analysis)
gws logs export --format csv --since "7 days ago" > audit-log.csv

# Audit log includes:
# - Timestamp
# - User email
# - Operation (service.action)
# - Resource ID (file ID, email ID, etc.)
# - Result (success/failure)
# - Duration (ms)
# - IP address
```

### Sensitive Data Handling

- **Encryption in transit**: All API calls use TLS 1.3
- **Encryption at rest**: Sensitive data (credentials, attachment content) encrypted with AES-256-GCM
- **Sanitization**: Implement Model Armor guards to prevent data exfiltration

```powershell
# Example: Prevent email content leakage
# (Model Armor automatically enforces this)
# gws gmail get --id "msg123" --format full → ❌ Model Armor blocks if agent hasn't declared need
# gws gmail get --id "msg123" --format metadata → ✓ Allowed (headers only, no body)

# Agents must declare data access needs in their instructions
```

---

## Troubleshooting

Six failure modes - API not enabled, permission denied, rate limited,
token expired, file not found, network timeout - are diagnosed step by
step in the [troubleshooting](references/troubleshooting.md) reference.

---

## References

### Skill Reference Files

- [Commands by service](references/command-reference.md) - per-service command examples
- [Common patterns](references/common-patterns.md) - four end-to-end workflows
- [Troubleshooting](references/troubleshooting.md) - six failure modes with fixes
- [Recipes](references/recipes.md) - copy-paste PowerShell workflows
- [Service API reference](references/schema-reference.md) - API concepts and output formats

### Official Resources

- **GitHub Repository**: <https://github.com/googleworkspace/cli>
- **gws Documentation**: <https://github.com/googleworkspace/cli/tree/main/docs>
- **Google Workspace APIs**: <https://developers.google.com/workspace/apis>
- **Google Discovery Service**: <https://developers.google.com/discovery/v1/reference>
- **OAuth2 Setup Guide**: <https://developers.google.com/workspace/guides/create-credentials#oauth2_authorization>

### Related Skills and Agents

- **Google Calendar CLI**: For calendar-specific operations and event management
- **Issue Writer Skill**: Template for creating documentation and structured metadata

### Dependencies

- **gws CLI** (Rust binary): <https://github.com/googleworkspace/cli/releases>
- **Google Workspace Account**: With appropriate admin/user permissions
- **OAuth2 Credentials**: Created in Google Cloud Console
- **Copilot CLI**: v1.0+ (for skill discovery and invocation)

### API Reference Quick Links

- [Gmail API](https://developers.google.com/gmail/api/reference/rest)
- [Drive API](https://developers.google.com/drive/api/reference/rest/v3)
- [Calendar API](https://developers.google.com/calendar/api/reference/rest/v1)
- [Sheets API](https://developers.google.com/sheets/api/reference/rest/v4)
- [Docs API](https://developers.google.com/docs/api/reference/rest/v1)
- [Chat API](https://developers.google.com/workspace/chat/api/reference/rest/v1)
- [Admin SDK](https://developers.google.com/admin-sdk/directory/reference/rest/v1)

---

## Version History

| Version | Date       | Changes |
|---------|-----------|---------|
| 1.0     | 2026-04-01 | Initial release: 18+ service APIs, security hardening, multi-format output |

## Support

For issues, questions, or feature requests:

1. Check the [troubleshooting guide](references/troubleshooting.md)
2. Review the [gws GitHub issues](https://github.com/googleworkspace/cli/issues)
3. Consult [Google Workspace API docs](https://developers.google.com/workspace)
4. File an issue with command output: `gws --version && gws auth status`
