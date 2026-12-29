---
name: copilot-to-agy
description: >-
  Audit and port GitHub Copilot customizations (instructions, path rules, prompt
  files, custom agents, skills, hooks, MCP servers, plugins) to Google
  Antigravity (AGY) while maximizing shared single-source-of-truth files and
  avoiding duplication. USE FOR: migrating from GitHub Copilot to AGY, sharing
  skills via skills.json or junctions, consolidating copilot-instructions.md
  into AGENTS.md, translating .github/instructions, .github/prompts,
  .github/agents, hooks.json, or MCP configs for AGY, auditing drift between
  Copilot and AGY setups. DO NOT USE FOR: migrating Claude Code, Codex, Cursor,
  or Gemini CLI configs (use migrate-agent-settings), installing Marketplace
  plugins, or authoring standalone AGY skills or plugins from scratch.
metadata:
  version: 1.0.1
  author: arisng
---

# Port GitHub Copilot Customizations to Antigravity (AGY)

Move a user or repository from GitHub Copilot to Google Antigravity while
keeping **one canonical source** wherever both tools support it. Never blindly
copy folders or duplicate rules.

Read [references/mapping-matrix.md](./references/mapping-matrix.md) before
performing translations so frontmatter keys, glob rules, hook contracts, and MCP
schemas stay exact.

## Sharing Priority (Always Prefer Higher Tiers)

| Tier | Strategy | Examples |
| --- | --- | --- |
| 1 | **Already shared** (no action) | Root `AGENTS.md`, skills already in `~/.agents/skills` when both tools read it |
| 2 | **Share in place** (manifest or link) | `.agents/skills.json` → `.github/skills`; `~/.gemini/config/skills.json` → `~/.agents/skills`; `~/.copilot/skills` junction → `~/.agents/skills`; consolidating shared rules into `AGENTS.md` |
| 3 | **Thin adapter** (single-source logic) | AGY `.agents/rules/*.md` using `@[label](path)` or concise translated frontmatter; AGY `hooks.json` wrapping the existing `.ps1`/`.sh` guard script via a stdin/stdout adapter; `.agents/agents/<name>.md`; `mcp_config.json`; `.prompt.md` → `SKILL.md` |
| 4 | **Skip / manual review** | Copilot CLI extensions (`@github/copilot-sdk/extension`), `byok-profiles.json` / `model-allowlist.json`, Canvas UI, VS Code chat settings, legacy SSE MCP servers without Streamable HTTP |

## Workflow

Work in four steps. **Never write, move, link, or delete files before the user
confirms the plan in Step 2.** Never modify or delete Copilot source files
unless the user explicitly opts into consolidation (such as moving rules into
`AGENTS.md`).

### Step 1: Audit Both Sides (Read-Only)

Run the bundled read-only inventory script:

```powershell
python3 scripts/audit_copilot_agy.py --repo <repo-path> --scope all
```

Use `--scope workspace` for one repo only, `--scope global` for user-level
configs only, or `--json` for structured output. The script never prints secret
values from MCP configs; it reports only server names, transports, key names,
and placeholder/SSE flags.

Note anything already configured on the AGY side (`AGENTS.md`, `GEMINI.md`,
`.agents/`, `~/.gemini/config/`) so nothing is duplicated or clobbered.

### Step 2: Present a Share-First Migration Plan & Confirm

Present one concise summary grouped by **workspace** and **global** scope, using
the four tiers above:

1. **Already shared** — list with no changes needed.
2. **Share in place** — propose exact `skills.json` entries, junction targets
   (on Windows, junctions require no admin rights), and any `AGENTS.md`
   consolidation (noting whether Copilot's `.github/copilot-instructions.md`
   would shrink to a pointer).
3. **Thin adapters / conversions** — list each rule, prompt, agent, hook, and
   MCP server to generate, including where it will live:
   - Repo-scoped items stay in `<repo>/.agents/` (or `<repo>/AGENTS.md`).
   - Global items go into a single reversible AGY plugin
     `~/.gemini/config/plugins/<plugin-name>/` (or `~/.gemini/config/` directly
     when the user prefers flat files like `skills.json`).
   - Warn explicitly before promoting any workspace MCP server or rule into a
     global plugin, since it will then apply to every workspace.
4. **Skipped / manual** — one-line reason per item.

Never echo tokens, API keys, passwords, or `Authorization` headers in chat.

Ask once for confirmation:

- Proceed with all proposed actions, or exclude/adjust specific items?
- For global translated items: plugin name (default suggestion:
  `copilot-shared`, lowercase kebab-case; choose another if that directory
  already exists under `~/.gemini/config/plugins/`).
- Whether to consolidate `.github/copilot-instructions.md` into `AGENTS.md`
  (zero duplication, modifies Copilot source) or keep it untouched and wrap it.

Wait for the user's answer.

### Step 3: Apply Changes (Zero-Duplication First)

Follow the exact schema rules in
[references/mapping-matrix.md](./references/mapping-matrix.md):

1. **Shared skills via `skills.json` (zero copies)**:
   - Workspace: create `<repo>/.agents/skills.json` pointing to `.github/skills`
     (or `skills/` if that is the repo's folder).
   - Global: create `~/.gemini/config/skills.json` pointing to
     `~/.agents/skills`. Ensure `~/.copilot/skills` links (junction on Windows,
     symlink on Unix) to `~/.agents/skills`. Only remove redundant per-skill
     junctions inside `~/.gemini/config/skills/` *after* verifying AGY loads
     every skill through `skills.json`.
   - Keep `SKILL.md` frontmatter valid in both harnesses: kebab-case `name`
     matching folder name, `description` 10–1024 chars, `metadata.version`
     semver for user-level skills.
2. **Rules & instructions**:
   - Prefer shared rules in root `AGENTS.md` (read natively by both tools).
   - Do not copy `AGENTS.md` into `GEMINI.md` or `.agents/rules/`.
   - Convert `.github/instructions/*.instructions.md` to `.agents/rules/*.md`
     with exact lowercase snake_case `trigger` (`always_on`, `glob`,
     `model_decision`, `manual`) and flattened `globs` (comma-separated, braces
     expanded, workspace-relative paths prefixed with `**/`, leading `*` quoted).
   - Keep every rule file at or below **24,000 bytes** (after `@[label](path)`
     expansion); if larger, split or summarize and tell the user rather than
     truncating silently.
3. **Prompts → skills**:
   - Convert `.github/prompts/*.prompt.md` into `skills/<name>/SKILL.md` with
     `name` and `description` frontmatter; replace Copilot variable syntax with
     plain instructions to apply the workflow to the user's request.
4. **Agents**:
   - Convert `*.agent.md` to `agents/<name>.md`. Map tool grants to AGY native
     tool names, set `mainAgent` / `subagent`, drop Copilot-only keys (`model`,
     `handoffs`, `target`), and prefix names that collide with built-ins
     (`self`, `research`, `browser`, `image-generator`).
5. **Hooks (wrap, do not fork)**:
   - Keep existing `.ps1` / `.sh` policy logic in its original file.
   - Add a thin adapter script that translates AGY's camelCase stdin/stdout
     protojson contract to/from the existing guard script.
   - In AGY plugins, place `hooks.json` directly at the **plugin root**
     (`<plugin>/hooks.json`), not inside `hooks/hooks.json`.
6. **MCP servers**:
   - Write `mcp_config.json` with only allowed keys (`command`, `args`, `env`,
     `cwd`, `url`, `headers`, `disabled`, `variables`).
   - Drop redundant pass-through env vars (`"X": "${env:X}"`). Rewrite non-empty
     references (`${env:X}`, `$X`) to `${X}` and declare `X` in `variables`
     (note: plugins with `variables` start **disabled** until filled in).
   - Keep literal secrets untouched in local config without printing them.
   - Make every `cwd` absolute. Flag legacy SSE (`/sse` or `"type": "sse"`)
     and offer `npx -y mcp-remote <url>` only with user approval.

### Step 4: Verify & Hand Back

1. Validate every generated JSON file (`skills.json`, `plugin.json`,
   `mcp_config.json`, `hooks.json`) parses cleanly.
2. Check every generated rule file has valid frontmatter and is ≤ 24,000 bytes.
3. If the workspace has a skill-lint gate (e.g. `task lint:skills` or
   `validate_skill_frontmatter.py`), run it after any skill edits.
4. Re-run `python3 scripts/audit_copilot_agy.py --repo <repo-path> --scope all`
   to confirm shared items show as `ALREADY_SHARED` and no accidental copies
   were introduced.
5. Report concisely:
   - What is now shared in place (zero copies)
   - What thin adapters/conversions were created and where
   - What was skipped and why
   - Any manual follow-ups: link `[<plugin-name>](customization://<plugin-name>)`
     if a global plugin was created, list any MCP `variables` to fill in (and
     note the plugin starts disabled until enabled), and remind the user to
     restart/refresh AGY or authenticate OAuth MCP servers.
