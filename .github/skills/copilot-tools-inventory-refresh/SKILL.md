---
name: copilot-tools-inventory-refresh
description: '**REFRESH SKILL** — Keep `tools/inventory.yaml` (the workspace cross-runtime tools inventory) accurate across every Copilot runtime: Copilot CLI, VS Code (extension host and Agent Host / Agents window), the GitHub Copilot app, and the GitHub.com cloud agent. USE FOR: refreshing the tools inventory after any runtime update; validating the inventory YAML schema; checking that runtime spellings are current; detecting drift between the inventory and a live runtime surface (CLI --available-tools/--excluded-tools, agent tools: aliases, built-in MCP servers, Agent Host session tools); keeping the vscode vs Agents window vs Agent Host terminology correct; recording cli_version and last_verified metadata. DO NOT USE FOR: authoring new Copilot customization files (use copilot-cli-agent-customization instead); general coding.'
metadata:
  author: arisng
  version: 0.2.0
---

# Copilot Tools Inventory Refresh

Maintain `tools/inventory.yaml` — the workspace's single source of truth for cross-runtime tool concepts, aliases, defaults, and runtime caveats — grounded in every Copilot runtime: the GitHub Copilot CLI, VS Code (the extension host and the Agent Host behind the Agents window), the GitHub Copilot app, and the GitHub.com cloud agent.

## Relationship to Other Skills

| Skill | Owns |
|-------|------|
| **copilot-tools-inventory-refresh** (this skill) | The *inventory*: keeping `tools/inventory.yaml` accurate, validated, and fresh |
| `copilot-cli-agent-customization` | *Authoring*: creating/updating CLI customization files (agents, skills, hooks, plugins, instructions) |
| `copilot-cli-subsession` | *Invocation*: spawning programmatic CLI sub-sessions |

If the task is "refresh the tools inventory" → this skill. If the task is "create or fix a CLI customization file" → `copilot-cli-agent-customization`.

## Runtime Terms (keep these distinct)

Four Copilot runtimes meet in this inventory. The same product has a different tool vocabulary in each, and mixing the terms produces wrong entries:

| Runtime | Inventory key | What it is | Tool vocabulary |
|---|---|---|---|
| GitHub Copilot CLI | `cli` | The `copilot` terminal binary | CLI names (`bash`, `powershell`, `view`, `create`, `edit`, ...) |
| VS Code extension host | `vscode` | The editor window's extension process; runs the **Local** harness | `category/tool` names (`execute/runInTerminal`, `read/problems`, `agent`, `search`, ...) |
| Agent Host (Agents window) | `agent_host` | The process behind the Agents window and the Copilot SDK harness; a **client** of the same host, not a harness | CLI vocabulary, because its Copilot harness runs the Copilot SDK runtime, plus host-provided session tools |
| GitHub Copilot app | `cli` | The standalone desktop app (`copilot app`); a client of the same Agent Host / SDK stack | Copilot CLI vocabulary |
| GitHub.com cloud agent | `github_copilot` | Copilot running on github.com | Aliases (`execute`, `read`, `edit`, `search`, `agent`, ...) |

The distinctions that are most often blurred:

- **The Agents window is a client, not a runtime.** It displays a session; the Agent Host owns and runs it. A session shown in the Agents window can be backed by the Agent Host process on the same machine, a remote or Dev Container host, or a browser client over a dev tunnel. `agent_host` in this inventory means that host process, whatever client displays it.
- **The Agent Host is not the extension host.** The Agent Host runs harnesses (Copilot, Claude, Codex) in a dedicated process; the extension host runs editor extensions. Tools from extensions exist only in chats in an editor window where the extension runs.
- **The "Local" harness is the extension-host path.** A session uses the extension host when the user picks the Local harness, or resumes a session created before Agent Host sessions existed. Do not record an extension-host tool under `agent_host`.
- **`vscode` covers both VS Code windows.** The editor chat view and the Agents window are both VS Code clients; the Agents window's Copilot-harness tools are the `agent_host` entries, and the editor-side tools are the `vscode` entries.
- **The Copilot app and the CLI share one vocabulary.** The app runs the same Copilot SDK / Agent Host stack, so it uses the `cli` spellings; record app-only differences in `notes` rather than inventing a new key.
- **`github_copilot` is the cloud agent on github.com.** It is not the Copilot app and not the desktop CLI.

## Grounding Sources

Each runtime has its own grounding source; a refresh that touches a runtime must consult that runtime's source (see `references/grounding-sources.md` for the full corpus matrix). Every entry grounded from a runtime records that runtime's version and date in the metadata block.

1. **Copilot CLI** (docs + local): the CLI command reference ("Tool availability values" section) and `copilot version`, `copilot --help`, `copilot plugins list`.
2. **VS Code / Agent Host / Agents window** (docs): the VS Code Agents docs (agent-host, agent-harnesses, tools, sessions) and the live tool surface of a session, when one is available.
3. **GitHub Copilot app** (docs): the Copilot app documentation, cross-checked against the CLI vocabulary it shares.
4. **GitHub.com cloud agent** (docs): the custom-agents configuration reference, which defines the cloud `tools:` aliases.

Local introspection reflects the actually-installed binaries and is the fastest freshness check; the docs are the authority for a runtime with no local binary to inspect.

## Workflow

### 1. Capture Versions and Date

```powershell
copilot version
Get-Date -Format "yyyy-MM-dd"
```

Record these; they become `cli_version`, `last_verified`, and the per-runtime version keys (`vscode_version`, `copilot_app_version`, `agent_host_version`) in the inventory metadata. Capture a version only from a runtime you can actually inspect; leave a key out when its runtime was not refreshed.

### 2. Gather Grounding

- Run `copilot --help` and `copilot plugins list` (local).
- Fetch the CLI command reference page and the custom-agents-configuration page (docs), plus the VS Code Agents docs for any Agent Host, Agents window, or extension-host change.
- Workspace corpus: the former `.docs/reference/copilot/cli/` files were removed in the 2026-11 cleanup — rely on the official docs, the live tool surfaces, and this skill's `references/` instead.

### 3. Drift Diff

Compare the grounding signals against the current `tools/inventory.yaml`, per runtime:

- **Concrete CLI built-ins** (the `cli:` lists on `cli-surface` families and core built-ins): any tool names observed in the CLI command reference's tool availability values that are missing from the inventory → high-confidence **additions** to review.
- **Agent `tools:` aliases** (the `official_alias` conceptual surface vs. the CLI-frontmatter set `bash`/`view`/`edit`/`search`): flag if the docs changed which aliases are valid.
- **Built-in MCP servers** (`github-mcp-server`, `playwright/*`): whether they are still listed as built-ins.
- **VS Code extension-host tools** (`vscode:` lists on `vscode-surface` entries): whether the editor-side `category/tool` names changed.
- **Agent Host tools** (`agent_host:` lists): the Copilot-harness vocabulary plus the host-provided session-management tools. These are not in the CLI binary, so CLI grounding never covers them; check them against the VS Code Agents docs or a live Agents window session.
- **GitHub Copilot app**: it shares the CLI vocabulary, so treat it as covered by the CLI diff unless the app docs describe a difference.
- **`default` / `notes`**: only update when the grounding source actually changed behavior. Refresh any pinned version inside a `notes` value when the metadata moves.

The script `scripts/refresh-inventory.ps1` automates the CLI portion (steps 1–3) and emits a drift report plus the `last_verified`/`cli_version` values to apply. It does not ground the VS Code, Agent Host, app, or cloud surfaces; review those by hand.

**Diff confidence:** the report treats *observed-in-grounding-but-not-in-inventory* names as high-confidence additions. Names *in the inventory but not observed* are listed as "not confirmed" (informational only) — absence from a docs HTML page or from `--help` (which lists flags, not tools) does **not** prove removal. Never auto-delete based on the "not confirmed" list; verify against the actual tool-availability section first.

### 4. Apply Edits (Curated)

- Apply YAML edits **by hand**, guided by the drift report. Do NOT blind-auto-rewrite the file.
- Safe mechanical updates (`cli_version`, `last_verified`) may be applied automatically via `refresh-inventory.ps1 -ApplyMetadata`.
- Tool-name additions/removals must be reviewed: propose additions while preserving curation — do not blindly adopt the entire live tool surface.
- A runtime's version key is updated only from that runtime's own inspection (`code --version`, the Copilot app's about screen, a live Agent Host session); never copy the CLI version into another runtime's key.

### 5. Validate

```powershell
python3 .github/skills/copilot-tools-inventory-refresh/scripts/validate-inventory.py
```

The validator enforces the schema (required keys, unique ids, category membership, `default` enum, non-empty sources, accepted encodings for `runtime-dependent`/`(closest)`/`runtime-specific`) and cross-checks that referenced workspace-relative `sources` paths exist.

### 6. Cross-check VS Code Toolsets

If a runtime spelling changed, update `tools/inventory.yaml` per the workspace `tools/README.md` authoring rules, and keep the `vscode` (extension host) entry separate from the `agent_host` (Agents window / Agent Host) entry.

## Value Encoding Rules

These rules keep the YAML parseable and lossless (enforced by the validator):

- **`[]`** = verified no equivalent in that runtime.
- **`"runtime-dependent"`** = present but not a guaranteed built-in (sentinel string inside the list).
- **`(closest)` / `(closest equivalent)` qualifiers** → keep the list values and move the qualifier to `notes`.
- **`official_alias: runtime-specific`** → omit the `official_alias` field and record "runtime-specific" in `notes`.
- **Prose values** (e.g. "partially split across editor, memory, and runtime tooling") → move verbatim to `notes`.

## Guardrails

- **Alias vs concrete built-in distinction is critical.** Agent `tools:` frontmatter aliases (`bash`, `view`, `edit`, `search`, `task`, `web`, `todo`, `github/*`) are NOT the same surface as concrete built-ins accepted by `--available-tools`/`--excluded-tools` (`create`, `apply_patch`, `read_*`, `write_*`, `stop_*`, `list_*`, `sql`, `lsp`, `web_fetch`, `update_todo`). Never merge the two.
- **Do not delete entries** during a refresh without an explicit grounding-source change that justifies it. When in doubt, keep the entry and flag it in the drift report.
- **Do not auto-rewrite tool lists.** Only `-ApplyMetadata` (cli_version/last_verified) is safe to automate.
- **Keep `default` in the closed enum**: `enabled if available`, `enabled if configured`, `runtime-dependent`, `n/a`.
- **`.issues/` historical records** reference `inventory.md`; do not update them — they are history.
- **Do not regenerate `copilot-cli-help.md`** from this skill; it is a historical snapshot. The drift report may flag it as stale, but regenerating it is out of scope here.

## Common Pitfalls

**Colons in notes break YAML.** A `tools:` or `foo: bar` sequence inside an unquoted `notes:` value is a YAML mapping error. Avoid colon-space sequences in unquoted strings, or quote the value.

**The inventory counts 32 entries across 7 categories.** Verify after conversion/refresh that the category taxonomy is intact: `core-built-in`, `limited-applicability`, `builtin-mcp`, `custom-mcp`, `cli-surface`, `vscode-surface`, `agent-host`. In particular, no `cli-surface` family (`cli-shell-session-family`, `cli-file-write-family`, `cli-agent-management-family`, `cli-search-and-fetch-family`, `cli-orchestration-and-state-family`) or `vscode-surface` family (`vscode-terminal-family`, `vscode-memory`, `vscode-user-interaction`, `vscode-editor-control-family`) was dropped, and the `agent-host` families (`agent-host-copilot-harness-tools`, `agent-host-client-contributed-tools`, `agent-host-session-management-family`, `agent-host-builtin-agents`) are intact. Do not reintroduce a catch-all bucket such as the old `runtime-only` category; a runtime's concrete tool inventory belongs in that runtime's `*-surface` category, and an MCP tool set belongs in `custom-mcp`.

**Attribute a tool to the right runtime.** A `category/tool` name is a VS Code extension-host spelling (`vscode`); a CLI spelling (`bash`, `view`, `create`) belongs to `cli`, and to `agent_host` when the Agent Host's Copilot harness runs it; a session tool such as `send_message` or `move_session` is `agent_host` only. The Agents window is a client that displays Agent Host sessions, so never file its tools under `vscode`, and never file extension-host tools under `agent_host`.

**`create` is a valid concrete CLI built-in but NOT a valid agent `tools:` alias.** Both facts must survive in the inventory (see the `cli-file-write-family` entry).

## References

- [Grounding Sources](references/grounding-sources.md) — the per-runtime doc URLs and local commands to cross-check
- [Validation Script](scripts/validate-inventory.py) — schema + cross-reference validation
- [Refresh Script](scripts/refresh-inventory.ps1) — CLI version capture, drift report, optional metadata apply
