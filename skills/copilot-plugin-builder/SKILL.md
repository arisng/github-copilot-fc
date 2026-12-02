---
name: copilot-plugin-builder
description: "Author, scaffold, test, and distribute GitHub Copilot plugins — portable Agent Plugins 1.0 packages (skills, MCP servers) plus Copilot agents, commands, rules, and hooks for the CLI, VS Code, the Copilot app, and the SDK. Use when creating or editing a plugin or its plugin.json, testing locally, distributing or installing via marketplace or Git, scoping plugin enablement per repository to keep context lean, migrating a legacy plugin to Agent Plugins 1.0, syncing versions, or building plugins with @github/copilot-sdk. Not for Copilot CLI extensions (tools/commands/canvas via @github/copilot-sdk/extension) — use copilot-extension-builder instead."
metadata:
  version: 0.5.0
  author: arisng
  lastVerified: 2026-12-02
  verifiedCliVersion: 1.0.118
---

# Copilot Plugin Builder

Author GitHub Copilot plugins — packages of skills, agents, hooks, and MCP servers that install into Copilot CLI, VS Code (Agents Window), the GitHub Copilot desktop app, and the Copilot SDK.

Agent Plugins 1.0 went generally available on 2026-08-12 across VS Code, Copilot CLI, the Copilot SDK, and the Copilot app, on all Copilot plans. Build one package; compatible clients load the portable parts.

**Verify before you write.** The standard and each client move independently, and the gap is real: the published **1.1.0 spec is a Working Draft**, and Copilot CLI **1.0.118 accepts the 1.1.0 `$schema` but implements only 1.0.0 semantics** — it reports `displayName` as `unknown field (ignored)` and ignores a portable root `hooks.json`. Probe the installed client instead of trusting the newest schema URL; see [Grounding & Freshness](#grounding--freshness).

## Grounding & Freshness

Three grounding layers, in trust order. Re-run the probes (they are the empirically confirmed baseline, `2026-12-02`) whenever a plugin misbehaves or a client updates.

| Layer | Source | What it settles |
|-------|--------|-----------------|
| Normative | [Agent Plugins spec 1.0.0](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.0.0.md) (Published), [1.1.0](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.1.0.md) (Working Draft) | Manifest closure, containment, `mcp.json`/`hooks.json` rules, failure isolation. Spec text beats the JSON Schema when they conflict |
| Client docs | [VS Code authoring reference](https://code.visualstudio.com/docs/agents/reference/agent-plugin-reference), [CLI plugin reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-plugin-reference) | Per-surface component locations, managed-settings policy, install precedence |
| Empirical | `copilot version` plus a throwaway-`COPILOT_HOME` install probe | What the installed binary actually does — **the tie-breaker** |

Drift rules that follow from the layers: a **doc claim newer than the installed client is not a requirement** — write the portable form the spec allows, but state the client's actual behavior; a **schema URL the client rejects is fatal** (see the table below), so never upgrade `$schema` without a probe.

### Empirical baseline — Copilot CLI 1.0.118

Confirmed by installing probe plugins into a temporary `COPILOT_HOME` (Windows, `bash` from PATH). Reuse these probes verbatim to re-verify after a CLI update.

**Run the gate instead of re-deriving it:**

```powershell
pwsh -NoProfile -File scripts/Test-PluginSurfaceDrift.ps1              # surface + install probes
pwsh -NoProfile -File scripts/Test-PluginSurfaceDrift.ps1 -SkipProbes  # fast, offline-safe
```

It compares the installed CLI against this skill's documented surface (plugin/marketplace subcommands, install source formats, hook env vars), runs the 1.0.0-manifest, unsupported-schema, and MCP-schema-mismatch probes in a throwaway `COPILOT_HOME`, and exits non-zero on drift. Treat its output — not a hand-rolled check — as the freshness verdict.

| Probe | Observed | Consequence for authors |
|-------|----------|-------------------------|
| `plugin.json` with `$schema` …/1.1.0 + `displayName` | Installs; warns `unknown field "displayName" (ignored)` | Write 1.0.0 fields only; `displayName` is inert in CLI 1.0.118 |
| `$schema` …/2.0.0 | `Plugin rejected: unsupported Agent Plugins version "2.0.0"` — still listed, contributes nothing | Pin exactly 1.0.0 (or 1.1.0 only after probing the target client) |
| Root `hooks.json` with `$schema` …/1.1.0/hooks.schema.json | **Never fires** | Portable hooks are 1.1.0-only; use `com.github.copilot/hooks/hooks.json` |
| `com.github.copilot/hooks/hooks.json` (`preToolUse`) | Fires — but only with a **trusted** cwd (`COPILOT_ALLOW_ALL=true` in `-p` mode) | Hooks are trust-gated; an untrusted dir silently runs none |
| `mcp.json` at 1.1.0 while `plugin.json` is 1.0.0 | `targets Agent Plugins 1.1.0 but plugin.json targets 1.0.0` — MCP disabled | Keep both `$schema` values on **the same version** |
| `skills/Bad_Name/SKILL.md` (`name: bad-name`), `skills/nest/deeper/SKILL.md` | Both load (`bad-name`, `deepskill`) | CLI is **more permissive than the spec** (no name↔dir check, recurses past one level); never rely on that — other clients skip or reject |
| `skills/<dir>/` with no `SKILL.md` | Not loaded | A directory alone is not a skill |
| `copilot plugin install <local-path>` | `Direct plugin installs … are deprecated. Only plugin@marketplace installs will be supported` | Marketplace is the supported channel; treat direct install as dev-only |
| Path-sourced marketplace plugin | `Enabled "x@y". It is loaded live from <dir>, so edits take effect on the next session — nothing was copied` | Marketplace dev loop needs **no reinstall**; direct installs are cached and do |

## Plugin Architecture

Plugins are **file-based** (markdown + JSON). No compilation required. Two Copilot formats:

| Format | Marker | Use |
|--------|--------|-----|
| **Agent Plugins 1.0** | `$schema: https://agent-plugins.org/schemas/1.0.0/plugin.schema.json` | Recommended — portable across Copilot runtimes and other Agent Plugins clients |
| **Legacy Copilot** | No `$schema` | Still supported (no migration required); use only when custom component paths are needed |

Always use **Agent Plugins 1.0** unless the user has a specific reason for the legacy format.

> Legacy **Copilot Extensions** (the GitHub App–based tools/commands/canvas platform) are a different artifact: sunset 2025-11-10, with plugins as the replacement.

### Portability model

| Component | Location (Agent Plugins 1.0) | Portable |
|-----------|------------------------------|----------|
| Skills | `skills/<name>/SKILL.md` | Yes — Agent Skills spec |
| MCP servers | `mcp.json` | Yes — MCP spec |
| Hooks | `hooks.json` (+ `hooks/`) | **1.1.0 only** — 1.0.0 has no portable hooks; CLI 1.0.118 does not load a root `hooks.json` |
| Agents | `com.github.copilot/agents/*.agent.md` | No — Copilot namespace |
| Commands | `com.github.copilot/commands/` | No |
| Rules | `com.github.copilot/rules/` | No |
| Hooks (Copilot) | `com.github.copilot/hooks/hooks.json` | No |
| LSP servers | `com.github.copilot/lsp.json` | No |
| Automation templates | `automations/*.automation.md` (VS Code) | No |
| Canvases / other extensions | loaded by CLI and Copilot app | No |

Clients ignore namespaces they don't implement (for example `com.example.client/`), so Copilot-specific components never block portability.

### Spec conformance vs. client laxity

The spec is deliberately stricter than any single client. Conform to the **spec**, because the lazier client will not be the one that loads your plugin:

| Rule (spec) | Copilot CLI 1.0.118 behavior |
|-------------|------------------------------|
| `skills/` discovery is **non-recursive**; each immediate subdirectory needs a `SKILL.md` | Recurses anyway (a 2-level nesting loaded) |
| Plugin `name`: 1–64 chars, `a-z0-9-.`, starts/ends alphanumeric, no `--` or `..` | Warns and continues on unknown fields; does not enforce dir↔name |
| Skill `name` should match its directory | Not checked — mismatch still loads |
| Fixed component locations cannot be overridden (1.0.0) | Enforced |
| Unknown top-level manifest field → report and ignore | Matches (`displayName` warning) |
| Unsupported `$schema` → reject plugin | Matches (whole plugin contributes nothing) |
| `mcp.json` `$schema` must match `plugin.json` | Matches (mismatch disables MCP) |

## Repo Layout: One Plugin or Many

Decide the repo layout before scaffolding — it fixes where `plugin.json` lives, how users install, and what marketplace entries point at. Layout is independent of manifest format: Agent Plugins 1.0 and legacy both work in either layout.

**Single-plugin repo** — the plugin is the repo:

```text
my-plugin/                      ← repository root
├── plugin.json
├── skills/
└── com.github.copilot/
```

- `copilot plugin install OWNER/REPO` works directly — the repo root must be the plugin root.
- One manifest, one version, no catalog required. Default for a first plugin.

**Multi-plugin repo** — related plugins share one repo behind one catalog:

```text
skills-repo/                    ← repository root
├── .github/plugin/marketplace.json
└── plugins/
    ├── formatter/plugin.json
    └── linter/plugin.json
```

- Direct installs carry a path: `copilot plugin install OWNER/REPO:plugins/formatter`.
- The catalog gives each plugin a flat identity: an entry like `{ "name": "formatter", "version": "1.2.0", "source": "./plugins/formatter" }` lets users run `copilot plugin install formatter@my-marketplace`.
- Each plugin versions independently; adding one touches only its directory plus its catalog entry.
- The catalog may live in the same repo (relative `source` paths) or in a separate catalog repo (GitHub `source` objects).

Reach for multi-plugin only once a second plugin is planned or you want one register-and-browse catalog for a family of plugins — until then the root layout costs nothing. Real example: [dotnet/skills](https://github.com/dotnet/skills) keeps its domain plugins (ASP.NET Core, MAUI, test, upgrade, …) under `plugins/` behind a single catalog; a new skill joins the best-matching domain plugin, and a new plugin is created only when no domain fits. Moving an existing plugin out of the repo root changes every install path and catalog `source` — ship that as a breaking change.

## Plugin Directory Layout (Agent Plugins 1.0)

```text
my-plugin/
├── plugin.json                    # Required manifest (with Agent Plugins $schema)
├── skills/                        # Portable skills (immediate subdirectories only)
│   └── skill-name/
│       └── SKILL.md
├── mcp.json                       # Portable MCP server configs (fixed location)
├── automations/                   # VS Code automation templates (*.automation.md)
├── scripts/                       # Hook/MCP support files (referenced via ${PLUGIN_ROOT})
└── com.github.copilot/            # Copilot-specific components
    ├── agents/
    │   └── my-agent.agent.md
    ├── commands/
    ├── rules/
    ├── hooks/
    │   └── hooks.json
    └── lsp.json
```

Minimal plugin: just `plugin.json` + one component (for example a skill, agent, hook, command, MCP server, or LSP config).

## Workflow

### Phase 1: Gather Requirements

Ask the user these questions (one at a time, skip if already specified):

1. **What should the plugin do?** — Get a clear purpose statement
2. **Which components?** — Skills, agents, hooks, commands, MCP servers, or a combination
3. **Which runtimes?** — Copilot CLI, VS Code/Agents Window, Copilot app, SDK (drives the test matrix)
4. **Plugin name?** — 1–64 chars, lowercase ASCII letters, digits, hyphens, periods
5. **One plugin or a family?** — Repo Layout decides where it lives; default to single-plugin

If unsure about components, suggest the simplest approach: a single skill.

### Phase 2: Scaffold the Plugin

Place the plugin per **Repo Layout** above — repository root for a single-plugin repo, `plugins/<name>/` for a multi-plugin repo — then create its component structure with `plugin.json`:

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "my-plugin",
  "version": "1.0.0",
  "description": "What this plugin does",
  "author": { "name": "Your Name" },
  "license": "MIT",
  "keywords": ["relevant", "tags"]
}
```

Rules:

- Allowed top-level fields: `$schema`, `name`, `version`, `description`, `author`, `homepage`, `repository`, `license`, `keywords`, `extensions`. Unknown fields are reported and ignored.
- `extensions` holds client-specific manifest data keyed by reverse-domain namespace (for example `"extensions": { "com.github.copilot": { ... } }`).
- In Agent Plugins 1.0, component locations are fixed — you cannot override them in `plugin.json`. Legacy format plugins may use component path fields instead.

Then author each component — see Phase 3 below.

### Phase 3: Author Components

#### Skills

Skills inject context/instructions into the agent via `SKILL.md`:

```markdown
---
name: my-skill
description: When and why to use this skill
---

# Instructions

Be concise. Use imperative form. Include only what the model doesn't already know.
```

Skills must be immediate subdirectories of `skills/`, each containing `SKILL.md` (plain kebab-case `name`, no namespace prefix). The spec requires that layout and checks nothing about the name; Copilot CLI happens to load a mismatched or extra-nested skill anyway, but VS Code and other clients may not — **always** make `directory name == frontmatter name` and keep nesting exactly one level. Follow skill-creator patterns for scripts/, references/, assets/.

#### Custom Agents

Agents are scoped sub-agents with isolated tools and prompts. Define as `.agent.md` files in `com.github.copilot/agents/`:

```markdown
---
name: my-agent
displayName: My Agent
description: What this agent does (used by runtime for intent matching)
tools:
  - grep
  - glob
  - view
---

You are a specialized agent. Your role is to...
```

Or programmatically via the SDK — see `references/sdk-examples.md`.

#### Hooks

Hooks are client-specific and fire at lifecycle points. **In Agent Plugins 1.0 there is no portable hooks component** — the 1.0.0 spec defines only skills and MCP servers, and Copilot CLI 1.0.118 was empirically confirmed to ignore a portable root `hooks.json`. Author hooks in the Copilot namespace (legacy format: `hooks.json` at the plugin root):

```json
{
  "version": 1,
  "hooks": {
    "sessionStart": [
      { "type": "command", "command": "./scripts/init.sh", "timeoutSec": 10 }
    ],
    "preToolUse": [
      { "type": "command", "powershell": "./scripts/validate.ps1", "matcher": "^(?:powershell)$", "timeoutSec": 5 }
    ]
  }
}
```

Copilot CLI (and VS Code) events, camelCase: `agentStop`, `errorOccurred`, `notification`, `permissionRequest`, `postToolUse`, `postToolUseFailure`, `preCompact`, `preToolUse`, `preMcpToolCall`, `sessionEnd`, `sessionStart`, `subagentStart`, `subagentStop`, `userPromptSubmitted`, `userPromptTransformed`. Use `timeoutSec` (default 30; `timeout` is an alias). Prefer `bash` + `powershell` pairs over a single `command` so the hook is cross-platform; `command` is copied to both.

**Hooks are trust-gated.** Empirically, a plugin hook fires only when the session's working directory is trusted — in `-p` mode that means `COPILOT_ALLOW_ALL=true`, or `--allow-all`; a plain `--allow-all-tools` run executes no hooks at all, silently. "My hook never ran" is usually a trust problem, not a hook-file problem. Test with a trusted directory and check the env vars the runtime supplies to hooks (`COPILOT_PLUGIN_ROOT`, `COPILOT_PLUGIN_DATA`, `COPILOT_HOOK_DIR`, `COPILOT_PROJECT_DIR`, `COPILOT_SESSION_CWD`, `COPILOT_CLI=1`).

If the user targets **1.1.0** (hooks became portable: root `hooks.json` with `$schema` …/1.1.0/hooks.schema.json, `{command, args}` handlers, PascalCase events `SessionStart`/`UserPromptSubmit`/`PreToolUse`/`PostToolUse`/`Stop`, JSON-decision stdout), verify their client actually loads it before shipping — see [Grounding & Freshness](#grounding--freshness). For payloads, matchers, payload formats (camelCase vs PascalCase/VS Code-compatible), and SDK hook registration, see `references/hook-lifecycle.md`.

#### Automation templates (VS Code)

Reusable prompt + schedule templates in `automations/*.automation.md` with YAML frontmatter (`version`, `id`, `name`, `schedule`). Templates only seed the New Automation dialog — they cannot auto-start. Extra folders via `extensions.com.github.copilot.automations.paths`.

#### MCP Servers

External tool providers. Create `mcp.json` at plugin root:

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json",
  "mcpServers": {
    "my-server": {
      "type": "stdio",
      "command": "node",
      "args": ["${PLUGIN_ROOT}/server/index.js"],
      "env": { "DATA_DIR": "${PLUGIN_DATA}" }
    }
  }
}
```

Transports: `stdio`, `streamable-http`, `sse` (deprecated). Variables: `${PLUGIN_ROOT}` (package root), `${PLUGIN_DATA}` (writable state that persists across updates). For `stdio`, Copilot CLI also provides these as environment variables (`PLUGIN_ROOT`, `PLUGIN_DATA`, plus the `COPILOT_PLUGIN_ROOT`/`COPILOT_PLUGIN_DATA` and `CLAUDE_PLUGIN_ROOT`/`CLAUDE_PLUGIN_DATA` aliases).

Rules the spec enforces and installers actually apply:

- `mcp.json`'s `$schema` must target **the same Agent Plugins version as `plugin.json`**. A mismatch is not fatal to the plugin, but MCP is disabled for it (empirically confirmed: `targets Agent Plugins 1.1.0 but plugin.json targets 1.0.0`).
- `command` is a single executable token, never a shell string. A bundled executable must use a plugin-relative `./path`, and placeholders are **not** expanded in `command` (only in `args`, `env` values, and `cwd`).
- `cwd` must be `./…`, `${PLUGIN_ROOT}[/…]`, or `${PLUGIN_DATA}[/…]`, and must not escape after resolution.
- A server's `env` must not define `PLUGIN_ROOT` or `PLUGIN_DATA` — the client reserves them, and such an entry invalidates that server.
- A bad server entry, or an unsupported transport, skips **that server only**; other components keep loading.

### Phase 4: Install and Test

Test in every runtime the plugin targets. Hooks and MCP servers execute local code — review them before installing anything from a community marketplace.

**Copilot CLI:**

```bash
copilot plugin install ./my-plugin   # local install (dev only — see below)
copilot plugin list                  # verify loaded
copilot plugin list --json           # machine-readable: name, version, enabled, marketplace
```

Then in an interactive session: `/plugin list`, `/skills list`, `/agent`.

Two empirically confirmed gotchas:

- **Direct installs are deprecated.** `copilot plugin install <owner/repo|URL|path>` prints `Direct plugin installs … are deprecated. Only plugin@marketplace installs will be supported in a future release.` Use them for development, not for shipping.
- **Caching differs by channel.** A direct install is *copied* into `~/.copilot/installed-plugins/_direct/<source>/` and cached — re-run `copilot plugin install <path>` after every edit. A **path-sourced marketplace** plugin is *loaded live* from its real directory, so edits apply on `/restart` or in a new session with no reinstall. Prefer a local marketplace for the dev loop.

Uninstall by the `name` field from `plugin.json`, not the directory path. `copilot plugin enable/disable <name>` works for direct installs too (CLI 1.0.118), though the docs claim otherwise. `copilot plugin update <name>` with `--all` updates everything.

**Hooks need trust.** A plugin hook only fires when the session working directory is trusted. In non-interactive mode use `COPILOT_ALLOW_ALL=true` (or `--allow-all`); `--allow-all-tools` alone runs **no** hooks. Verify a hook actually fired (write a marker file) rather than assuming silence means success.

**VS Code / Agents Window:**

- Ensure `chat.plugins.enabled` is `true`.
- Install via Extensions view (`@agentPlugins`), Command Palette **Chat: Install Plugin From Source**, or the Agent Customizations editor's Plugins page.
- For local development, register the path with `chat.pluginLocations` (Experimental): `{ "/path/to/my-plugin": true }`.
- VS Code automatically discovers plugins installed by Copilot CLI from `~/.copilot/installed-plugins/` (marketplace subfolders plus a `_direct` bucket for Git-URL installs).
- Verify components appear: skills in **Configure Skills**, MCP servers in the tools list, agents in the picker, hooks fire on their events.

**Copilot app:** install from the `awesome-copilot` marketplace (registered by default).

**Copilot SDK:** load a plugin programmatically — see `references/sdk-examples.md`.

### Phase 5: Distribute

**Local development:**

```bash
copilot plugin install ./my-plugin
```

**From GitHub repo:**

```bash
copilot plugin install OWNER/REPO
copilot plugin install OWNER/REPO:PATH/TO/PLUGIN
```

**Via marketplace:** users register and browse with:

```bash
copilot plugin marketplace add OWNER/REPO      # or a local path / .git URL
copilot plugin marketplace browse my-marketplace
copilot plugin install my-plugin@my-marketplace
```

Other CLI surface as of 1.0.118 (aliases in parentheses): `copilot plugin install` (`add`), `uninstall` (`remove`, `rm`), `list [--json]`, `update NAME [--all]`, `enable`, `disable`; `copilot plugin marketplace` (`marketplaces`) `add|remove NAME [--force]|list [--json]|browse NAME|update [NAME]` (`refresh`). Only `awesome-copilot` is built in; `copilot-plugins` (`github/copilot-plugins`) is now an ordinary marketplace users must add. The old cross-kind flags (`--kind`, `--scope`, `--mcp`, `--skill`) were removed — use the split commands `copilot mcp`, `copilot skill`, `copilot instruction`, `copilot lsp`.

> [!IMPORTANT]
> A marketplace's registration key is the `name` inside its `marketplace.json`, not the repo name. `marketplace add` has no option to set a local alias, so pick a stable `name` before publishing — renaming it breaks every `plugin@marketplace` identifier already in user settings.

In VS Code, marketplaces are configured with `chat.plugins.marketplaces` (shorthand `owner/repo`, `.git` URL, SCP-style remote, or `file:` URI; pin with `#<ref>` or a full 40-character commit SHA). Organizations govern plugins with `enabledPlugins`, `extraKnownMarketplaces`, and `strictKnownMarketplaces` in `managed-settings.json` across VS Code, CLI, the Copilot app, and Copilot cloud agent.

For per-repository enablement (and the resulting context savings), see [Distribution Scope: User vs. Repository](#distribution-scope-user-vs-repository).

### Maintain the Catalog

Nothing generates `marketplace.json` — it is a hand-maintained index of the repo's plugin directories. On any plugin addition, removal, rename, or description edit, land the catalog edit in the same commit, holding these invariants:

- Every plugin directory has exactly one entry, and every entry resolves to a plugin directory. An unlisted plugin is an **orphan**: invisible to `marketplace browse`, installable only by full path.
- Entry `name` and `description` mirror the plugin's `plugin.json`; `source` points at its directory.
- Entry `version`, when present, mirrors `plugin.json` (see Version Bump).

Verify the catalog against the repo:

```bash
python3 scripts/verify-version-sync.py <marketplace-dir>
```

The script exits non-zero on version or name drift and warns on orphans, description divergence, and unresolvable sources. For schema, source types, versioning, and multi-host catalogs (one catalog per host), see `references/marketplace-guide.md` → "Maintaining the Catalog".

### Version Bump

When bumping a plugin's version, **always update both files atomically**:

1. `plugin.json` → `version` (source of truth)
2. `marketplace.json` → `plugins[name=X].version` (when your entries carry `version`, it must mirror plugin.json)

When present, these MUST match. Drift causes users to miss updates or install unexpected versions. See `references/marketplace-guide.md` → "Bump Procedure" for the full checklist including verification and commit steps.

## Distribution Scope: User vs. Repository

Installing a plugin is a **machine** action; enabling it is a **scope** action. A user-level install plus a repo-level enable is how you keep the context cost of a plugin family out of projects that do not need it — every enabled plugin's skills and tool descriptions compete for the window.

**Settings layers** (verified precedence, later wins):

| Scope | File | Purpose | Commit? |
|-------|------|---------|---------|
| User | `~/.copilot/settings.json` | Global defaults for all repos | — |
| Repository | `.github/copilot/settings.json` | Shared, team-wide | **Yes** |
| Local | `.github/copilot/settings.local.json` | Personal overrides | **No** — gitignore it |

Precedence: built-in defaults → MDM → user → repository → local → env vars → CLI flags. `.claude/settings.json` and `.claude/settings.local.json` are read too, for `enabledPlugins`, `extraKnownMarketplaces`, `hooks`, `disableAllHooks`, and `companyAnnouncements`.

**Opt-in (recommended for context hygiene)** — install once, leave off globally, enable per repo:

```json
// ~/.copilot/settings.json
{ "enabledPlugins": { "dotnet-blazor@dotnet-agent-skills": false } }

// my-blazor-app/.github/copilot/settings.json
{ "enabledPlugins": { "dotnet-blazor@dotnet-agent-skills": true } }
```

**Opt-out** — keep global defaults, silence noise per repo. Use `settings.local.json` so it stays personal rather than a team decision.

**Repo-carried plugins.** A repository can declare both the marketplace and the plugin, so a teammate needs no setup:

```json
{
  "extraKnownMarketplaces": {
    "dotnet-agent-skills": { "source": { "source": "github", "repo": "dotnet/skills" } }
  },
  "enabledPlugins": { "dotnet-blazor@dotnet-agent-skills": true }
}
```

On the first session in that repo the CLI clones the marketplace, installs the plugin if missing, and enables it **only in that repository**. Verified end-to-end on a fresh `COPILOT_HOME`: after one session the plugin is on disk with `enabled: true` inside the repo and `enabled: false` outside it.

### Scope gotchas (all empirically confirmed)

- **Trust gates repo settings.** They load only in a trusted folder. An untrusted directory silently ignores `enabledPlugins`, so a repo-scoped disable appears not to work. Check trust before debugging the JSON.
- **Repo settings only affect marketplace installs.** A plugin installed from a **direct** source (`owner/repo`, URL, local path) reports an empty `marketplace` and repo `enabledPlugins` never touches it — not under its bare name, not under `name@marketplace`. Share it through a marketplace, or repo scope silently does nothing.
- **`extraKnownMarketplaces.source` must be an object** — `{"source": {"source": "github", "repo": "owner/repo"}}`. A bare string, or a `file` object, fails validation with `Repository settings discovery was incomplete: … Invalid input`, and the rest of the file is dropped.
- **A repo-managed plugin cannot be toggled locally.** If the current repo's `enabledPlugins` decides a plugin, `copilot plugin enable|disable` refuses instead of persisting a global value that would have no effect.
- **`disabledSkills`** is finer-grained than a plugin toggle and accepts `plugin:skill`, so one plugin can stay on for a single skill.
- **Scriptability is poor for records.** `copilot config --repo enabledPlugins.name@market` fails (dotted sub-keys unsupported for record settings), and passing the whole record demands a sub-key. Hand-edit `enabledPlugins`.
- `settings.local.json` is **not** auto-created or auto-gitignored — add the ignore entry yourself.

`scripts/Test-PluginSurfaceDrift.ps1` replays the repo-scope probe (trusted directory, marketplace install, enable inside, assert disabled outside), so these claims fail loudly if a client change breaks them.

## Submission Review

**Trigger: use before shipping any plugin.** Run the sectioned PASS/FAIL checklist in
[references/submission-review.md](references/submission-review.md) — manifest validity,
cross-file consistency, component discoverability, frontmatter completeness, README
quality, and release readiness (stable bundle via `-OutputRoot`, marketplace version
parity, throwaway `COPILOT_HOME` install smoke). Report one
`[PASS]/[FAIL] <section>: <evidence>` line per section plus a prioritized fix list.

The plugin's root `README.md` must follow
[references/plugin-readme-template.md](references/plugin-readme-template.md)
(Installation / Quick start / How it works / Components / License) — the review's README
section grades against it.

## SDK Usage

The `@github/copilot-sdk` provides programmatic control via JSON-RPC. Supports 6 languages: TypeScript, Python, Go, .NET, Rust, Java. Agent Plugins 1.0 support is generally available in the SDK, and the SDK manages CLI process lifecycle automatically.

Quick start (TypeScript):

```typescript
import { CopilotClient, approveAll } from "@github/copilot-sdk";

const client = new CopilotClient();
await client.start();
const session = await client.createSession({
    model: "auto",
    onPermissionRequest: approveAll,
});
const response = await session.sendAndWait({ prompt: "Hello" });
console.log(response?.data.content);
await client.stop();
```

For SDK examples in all languages, custom tools, streaming, plugin loading, and MCP configuration, see `references/sdk-examples.md`.

## Authoritative Sources

Trust order for any claim below: spec → client docs → empirical probe (see [Grounding & Freshness](#grounding--freshness)).

- [Agent Plugins 1.0.0 specification](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.0.0.md) — **Published**; normative for manifest closure, containment, `mcp.json`, failure isolation
- [Agent Plugins 1.1.0 specification](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.1.0.md) — **Working Draft**; adds portable hooks, `assets/` icons, `displayName`, `privacyPolicyUrl`/`termsOfServiceUrl` — not implemented by CLI 1.0.118
- [Agent Plugins site](https://agent-plugins.org/) and [schemas](https://agent-plugins.org/schemas) — canonical `$schema` identifiers
- [Agent plugins in VS Code](https://code.visualstudio.com/docs/agent-customization/agent-plugins) — discovery, install, marketplaces, settings, troubleshooting
- [Agent plugin authoring reference](https://code.visualstudio.com/docs/agents/reference/agent-plugin-reference) — manifest fields, formats, hooks, automations, cross-tool compatibility
- [GitHub Copilot CLI plugin reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-plugin-reference) — CLI commands, legacy manifest fields, file locations, precedence
- [Plugin and marketplace reference](https://docs.github.com/en/copilot/reference/plugin-and-marketplace-reference) — shared terms and per-surface boundaries
- [Creating a plugin (Copilot CLI)](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/plugins-creating) — format selection, structure, test loop
- [GitHub Copilot hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference) — hook events, payloads, command-hook format
- [Agent Plugins 1.0 changelog (2026-08-12)](https://github.blog/changelog/2026-08-12-agent-plugins-1-0-in-vs-code-copilot-cli-and-the-copilot-app/) — GA scope, migration, enterprise settings
- [Finding and installing plugins (Copilot CLI)](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/plugins-finding-installing) — CLI install/marketplace commands

Empirical grounding for this skill: `copilot version` → **1.0.118**, probes verified **2026-12-02**. After a CLI update, re-run `copilot plugin [SUBCOMMAND] --help` and the throwaway-`COPILOT_HOME` probes above before trusting any behavior claim here.

## References

- [references/plugin-manifest.md](references/plugin-manifest.md) — Full manifest schema, fields, and validation
- [references/sdk-examples.md](references/sdk-examples.md) — SDK usage in all 6 languages with custom tools, streaming, plugin loading, MCP
- [references/hook-lifecycle.md](references/hook-lifecycle.md) — All hook events with input/output signatures
- [references/marketplace-guide.md](references/marketplace-guide.md) — Marketplace schema, catalog maintenance, versioning, and distribution
- [references/submission-review.md](references/submission-review.md) — PASS/FAIL checklist to run before a plugin ships
- [references/plugin-readme-template.md](references/plugin-readme-template.md) — Consumer-facing README template (Installation, Quick start, Components, License)
- [scripts/Test-PluginSurfaceDrift.ps1](scripts/Test-PluginSurfaceDrift.ps1) — Drift gate: installed CLI and real install behavior vs. this skill's claims
