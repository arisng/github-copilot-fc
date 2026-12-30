---
name: local-port-claim
description: "Claim a new pinned local host port without colliding with other repos or Windows ephemeral allocation. USE FOR: adding a fixed Docker host port or shared service port on Windows, preventing another app from taking a pinned port, diagnosing 'Only one usage of each socket address' or 'access permissions' bind failures on a pinned port, syncing pinned ports across devices. DO NOT USE FOR: dynamic proxy or ephemeral client ports, changing an existing repo-pinned port convention, Linux/macOS port reservations, or firewall rules."
metadata:
  version: 1.0.1
  author: arisng
---

# Claim a Pinned Local Host Port

Windows allocates ephemeral client ports from a dynamic range (typically 49152–65535). A
fixed host binding — for example a Docker `-p 53935:1433` — is **not** protected from that
allocator while its listener is down. When a service stops, another process can take the
port as an ephemeral socket and block the owner from restarting. This skill gives a safe,
repeatable claim flow across multiple repositories and devices.

## Scope

Register **only pinned host ports that need OS-level protection**: fixed Docker host
mappings and shared service ports that other repos or tests depend on. Do **not** register
dynamic proxy ports, ephemeral client sockets, or numbers that appear only in docs/examples.

Two sources of truth stay separate by design:

- **Owning repo**: declares the port number in code/config (its convention is authoritative;
  never reassign it from another repo).
- **Canonical port registry** (a versioned manifest in the user's ops repo): declares the
  owner, binding, devices, and Windows exclusion state; reconciles OS exclusions across
  devices.

## Claim Flow

### 1. Find the canonical registry and check for collisions

Locate the registry manifest in the ops repo on this machine (for example a `ports.json`
under a `port-ops/manifest/` directory). Read its declared ports and their `devices` scope.
Then check the candidate port across all four surfaces:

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

### 3. Add one entry to the canonical registry

Record `port`, `protocol`, `owner`, `kind`, `devices`, `exclude: true`, `binding`, `source`
(the file declaring the port in the owning repo), and `comment`. Do not duplicate a
`port/protocol` for overlapping `devices`. Validate the manifest with the ops repo's
guardrail before touching Windows state.

### 4. Apply the Windows exclusion with dry-run and confirmation

Run the registry's `audit` and `reconcile --dry-run` equivalents first. Then:

- If the port is currently bound, stop **only** the owning container briefly — `netsh`
  refuses to add an exclusion while a socket holds the port (sharing violation).
- Apply the exclusion with elevation (`netsh interface ipv4 add excludedportrange protocol=tcp
  startport=<port> numberofports=1`). Windows shares one administered exclusion store
  between IPv4 and IPv6, so adding IPv4 once covers both families.
- Restart the owning container and re-run `diff`/`audit` to confirm the port is protected
  and conflict-free.

Never delete exclusions, stop unrelated processes, or restart container networking
unattended. Reconciliation applies missing exclusions only.

### 5. Sync to other devices

Commit the registry entry, `git pull` on the other device, and run its `reconcile` there.
One pull plus reconcile bootstraps all pins on a fresh machine.

## Failure Interpretation

| Signature | Cause | Action |
|-----------|-------|--------|
| `Only one usage of each socket address` on restart | Another process holds the port | Identify the listener (`Get-NetTCPConnection` + owning PID); stop the conflicting process, never reassign the pinned port |
| `An attempt was made to access a socket in a way forbidden by its access permissions` while nothing listens | A WinNAT/Hyper-V excluded range covers the port | Follow the owning repo's `winnat` restart procedure (briefly interrupts NAT-backed container networking); never reset the service's container or volume |
| `netsh`: `The process cannot access the file because it is being used by another process` | Port is bound while adding the exclusion | Stop the owning container briefly, add the exclusion, restart it |

## Limits

- An administered exclusion stops **ephemeral** allocation only. Another application can
  still perform an explicit bind to the same port; treat that as a process conflict.
- Windows exclusion state is machine-owned and can rebalance across reboots. Audit it
  regularly rather than assuming a one-time apply is permanent.
