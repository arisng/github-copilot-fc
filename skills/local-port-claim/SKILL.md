---
name: local-port-claim
description: "Claim a new pinned local host port without colliding with other repos or Windows ephemeral allocation. USE FOR: adding a fixed Docker host port or shared service port on Windows, preventing another app from taking a pinned port, diagnosing 'Only one usage of each socket address' or 'access permissions' bind failures on a pinned port, syncing pinned ports across devices. DO NOT USE FOR: dynamic proxy or ephemeral client ports, changing an existing repo-pinned port convention, Linux/macOS port reservations, or firewall rules."
metadata:
  version: 1.1.0
  author: arisng
---

# Claim a Pinned Local Host Port

Windows allocates ephemeral client ports from a dynamic range (typically 49152–65535). A
fixed host binding — for example a Docker `-p 53935:1433` — is **not** protected from that
allocator while its listener is down. When a service stops, another process can take the
port as an ephemeral socket and block the owner from restarting. This skill gives a safe,
repeatable claim flow that works on any Windows machine, with or without a shared ops repo.

## Scope

Register **only pinned host ports that need OS-level protection**: fixed Docker host
mappings and shared service ports that other repos or tests depend on. Do **not** register
dynamic proxy ports, ephemeral client sockets, or numbers that appear only in docs/examples.

Three layers stay separate by design:

- **Owning repo**: declares the port number in code/config. Its convention is authoritative;
  never reassign it from another repo.
- **Machine-level claim file**: `~/.copilot/local-ports.json` (beside
  `~/.copilot/browser-profiles`). Always present on the machine, created on first use, no
  Git or ops repo required. This is the local source of truth for what this machine claims.
- **Optional versioned baseline**: a shared manifest in a Git-tracked ops repo (for example
  `port-ops/manifest/ports.json`). Seeds and syncs the machine-level claim file across
  devices when such a repo exists; never a prerequisite for claiming a port.

## Claim Flow

### 1. Open the machine-level claim file and check for collisions

Read `~/.copilot/local-ports.json` (create `{"ports": []}` if it does not exist). Then check
the candidate port across all four surfaces:

```powershell
netsh interface ipv4 show excludedportrange protocol=tcp
Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq <port>
docker ps -a --filter publish=<port> --format '{{.Names}} | {{.Ports}}'
rg '(localhost|127\.0\.0\.1)[:,]<port>\b' <repo-root-1> <repo-root-2>
```

Use `docker ps --filter publish=<port>` rather than string-matching `:port` in formatted
`{{.Ports}}` output: Docker renders contiguous host bindings as ranges (for example
`0.0.0.0:9000-9001->9000-9001/tcp`), which contains no `:9001` literal and silently looks
unclaimed under a naive text search.

A number mentioned in docs or examples is not automatically a conflict; an active listener,
an exclusion range, or another repo's pinned host binding is. If the port falls inside a
WinNAT/WSL excluded range, pick a different candidate rather than fighting the OS range.

### 2. Declare the port in the owning repo

Add or confirm the port in the repo that owns the service (e.g. a policy constant,
container-creation script, or test configuration). Keep that repo's own instructions as
the authority for the number; add a short pointer to the canonical registry so agents
troubleshooting machine-level port state know where to look.

### 3. Write one entry to `~/.copilot/local-ports.json`

Record `port`, `protocol`, `owner`, `kind`, `binding`, `exclude: true`, `source` (the file
declaring the port in the owning repo), and `comment`. Optionally record `devices` if the
file is mirrored to a versioned baseline. Do not duplicate a `port/protocol` entry.

```json
{
  "ports": [
    {
      "port": 53935,
      "protocol": "tcp",
      "owner": "my-repo / warm-sql",
      "kind": "pinned-host",
      "binding": "0.0.0.0:53935->1433",
      "exclude": true,
      "source": "scripts/Start-WarmSql.ps1",
      "comment": "Shared SQL Server; never reassign"
    }
  ]
}
```

### 4. Apply the Windows exclusion with dry-run and confirmation

Inspect current exclusions first (`netsh interface ipv4 show excludedportrange protocol=tcp`)
so the change is previewed before execution. Then:

- If the port is currently bound, stop **only** the owning container briefly — `netsh`
  refuses to add an exclusion while a socket holds the port (sharing violation).
- Apply the exclusion with elevation: `netsh interface ipv4 add excludedportrange protocol=tcp
  startport=<port> numberofports=1`. Windows shares one administered exclusion store
  between IPv4 and IPv6, so adding IPv4 once covers both families.
- Restart the owning container and re-check `netsh`, listeners, and `docker ps --filter
  publish=<port>` to confirm the port is protected and conflict-free.

Never delete exclusions, stop unrelated processes, or restart container networking
unattended. Exclusion changes are additive only.

### 5. Optional: mirror to a versioned baseline

If a Git-tracked ops repo with a shared port manifest is present on this machine (and the
device is in scope), mirror the new entry there, run that repo's manifest validation and
`audit`/`reconcile` flow, and commit it so other devices can bootstrap with a `git pull`
plus reconcile. If no such repo exists, stop here — `~/.copilot/local-ports.json` is the
complete record for this machine.

## Failure Interpretation

| Signature | Cause | Action |
|-----------|-------|--------|
| `Only one usage of each socket address` on restart | Another process holds the port | Identify the listener (`Get-NetTCPConnection` + owning PID); stop the conflicting process, never reassign the pinned port |
| `An attempt was made to access a socket in a way forbidden by its access permissions` while nothing listens | A WinNAT/Hyper-V excluded range covers the port | Follow the owning repo's `winnat` restart procedure (briefly interrupts NAT-backed container networking); never reset the service's container or volume |
| `netsh`: `The process cannot access the file because it is being used by another process` | Port is bound while adding the exclusion | Stop the owning container briefly, add the exclusion, restart it |

## Limits

- An administered exclusion stops **ephemeral** allocation only. Another application can
  still perform an explicit bind to the same port; treat that as a process conflict.
- Windows exclusion state is machine-owned and can rebalance across reboots. Re-audit
  `netsh` periodically rather than assuming a one-time apply is permanent.
