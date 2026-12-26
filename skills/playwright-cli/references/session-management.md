# Session Management

Run multiple isolated browser sessions concurrently with state persistence.

## Named Sessions

Use `--session` flag to isolate browser contexts:

```bash
# Session 1: Authentication flow
playwright-cli --session=auth open https://app.example.com/login

# Session 2: Public browsing (separate cookies, storage)
playwright-cli --session=public open https://example.com

# Commands are isolated by session
playwright-cli --session=auth fill e1 "user@example.com"
playwright-cli --session=public snapshot
```

## Session Isolation Properties

Each session has independent:
- Cookies
- LocalStorage / SessionStorage
- IndexedDB
- Cache
- Browsing history
- Open tabs

## Session Commands

```bash
# List browsers/sessions (v0.1.23 name; there is no session-list)
playwright-cli list

# Close a session's browser - profile data survives
playwright-cli -s=mysession close

# Close everything
playwright-cli close-all

# Force-kill stale/zombie browser processes
playwright-cli kill-all

# Delete the current session's data (cookies, storage, profile dirs)
playwright-cli delete-data
```

## Environment Variable

Set a default session name via environment variable:

```bash
export PLAYWRIGHT_CLI_SESSION="mysession"
playwright-cli open example.com  # Uses "mysession" automatically
```

## Common Patterns

### Concurrent Scraping

```bash
#!/bin/bash
# Scrape multiple sites concurrently

# Start all sessions
playwright-cli --session=site1 open https://site1.com &
playwright-cli --session=site2 open https://site2.com &
playwright-cli --session=site3 open https://site3.com &
wait

# Take snapshots from each
playwright-cli --session=site1 snapshot
playwright-cli --session=site2 snapshot
playwright-cli --session=site3 snapshot

# Cleanup
playwright-cli --session=site1 close
playwright-cli --session=site2 close
playwright-cli --session=site3 close
```

### A/B Testing Sessions

```bash
# Test different user experiences
playwright-cli --session=variant-a open "https://app.com?variant=a"
playwright-cli --session=variant-b open "https://app.com?variant=b"

# Compare
playwright-cli --session=variant-a screenshot
playwright-cli --session=variant-b screenshot
```

### Profile persistence

By default the profile is a temp dir (`Temp\playwright_chromiumdev_profile-*`) that does
not survive restarts - nothing to pass for throwaway work. Opt into persistence with
`--profile` (v0.1.23; there is no `--isolated` flag):

```bash
playwright-cli -s=mysession open --profile "C:\profiles\mysession" https://example.com
```

## Default Session

When `--session` is omitted, commands use the default session:

```bash
# These use the same default session
playwright-cli open https://example.com
playwright-cli snapshot
playwright-cli close  # Closes default session
```

## Session Configuration

Session settings are passed per `open` (v0.1.23 has no `config` subcommand):

```bash
# Config file (default .playwright/cli.config.json)
playwright-cli --session=mysession open --config=playwright-cli.json

# Browser / channel: chrome, firefox, webkit, msedge
playwright-cli --session=mysession open --browser=firefox https://example.com

# Headed mode (default is headless)
playwright-cli --session=mysession open --headed https://example.com
```

## Best Practices

### 1. Name Sessions Semantically

```bash
# GOOD: Clear purpose
playwright-cli --session=github-auth open https://github.com
playwright-cli --session=docs-scrape open https://docs.example.com

# AVOID: Generic names
playwright-cli --session=s1 open https://github.com
```

### 2. Always Clean Up

```bash
# Close session browsers when done (profile data survives)
playwright-cli -s=auth close
playwright-cli -s=scrape close

# Or close all at once
playwright-cli close-all
```

### 3. Delete Stale Session Data

```bash
# Remove the current session's data to free disk space
playwright-cli delete-data
```
