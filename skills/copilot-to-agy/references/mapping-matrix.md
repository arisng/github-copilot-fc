# GitHub Copilot ↔ Antigravity (AGY) Mapping Matrix

## Table of Contents

1. [Discovery Locations (Workspace & Global)](#1-discovery-locations)
2. [Share-First Decision Rules](#2-share-first-decision-rules)
3. [Instructions & Rules Translation](#3-instructions--rules-translation)
4. [Skills Sharing & Frontmatter Compatibility](#4-skills-sharing--frontmatter-compatibility)
5. [Prompt Files → Skills](#5-prompt-files--skills)
6. [Custom Agents Translation](#6-custom-agents-translation)
7. [Lifecycle Hooks Translation](#7-lifecycle-hooks-translation)
8. [MCP Server Schema Translation](#8-mcp-server-schema-translation)
9. [Non-Portable / Skip List](#9-non-portable--skip-list)
10. [Windows Notes & Gotchas](#10-windows-notes--gotchas)

---

## 1. Discovery Locations

| Artifact | GitHub Copilot (Workspace) | GitHub Copilot (Global) | AGY (Workspace) | AGY (Global) |
| --- | --- | --- | --- | --- |
| Primary instructions | `AGENTS.md`, `.github/copilot-instructions.md` | `~/.copilot/copilot-instructions.md` | `AGENTS.md`, `GEMINI.md` | `~/.gemini/AGENTS.md`, `~/.gemini/GEMINI.md` |
| Path-scoped rules | `.github/instructions/*.instructions.md` | — | `.agents/rules/*.md` | `~/.gemini/config/plugins/<p>/rules/*.md` |
| Skills | `.github/skills/*/SKILL.md` (or `skills/*/SKILL.md`) | `~/.copilot/skills/*/SKILL.md` | `.agents/skills/*/SKILL.md`, `.agents/skills.json` | `~/.gemini/config/skills/*/SKILL.md`, `~/.gemini/config/skills.json` |
| Reusable prompts | `.github/prompts/*.prompt.md` | — (or VS Code user prompts) | `.agents/skills/<name>/SKILL.md` | `~/.gemini/config/plugins/<p>/skills/<name>/SKILL.md` |
| Custom agents | `.github/agents/*.agent.md` | `~/.copilot/agents/*.agent.md` | `.agents/agents/<name>.md` | `~/.gemini/config/agents/<name>.md` or plugin `agents/` |
| Lifecycle hooks | `.github/hooks/*.json` | `~/.copilot/hooks/*.json` | `.agents/hooks.json` | plugin root `<p>/hooks.json` |
| MCP servers | `.mcp.json`, `.vscode/mcp.json` | `~/.copilot/mcp-config.json` | plugin `mcp_config.json` (no workspace MCP root in AGY docs) | `~/.gemini/config/mcp_config.json` or plugin `mcp_config.json` |
| Plugins | installed under `~/.copilot/installed-plugins/` | `~/.copilot/installed-plugins/` | `.agents/plugins/<p>/plugin.json`, `.agents/plugins.json` | `~/.gemini/config/plugins/<p>/plugin.json`, `~/.gemini/config/plugins.json` |

---

## 2. Share-First Decision Rules

1. **`AGENTS.md` is the canonical shared instruction file.** Both Copilot and
   AGY load it natively. Never duplicate its contents into `GEMINI.md` or
   `.agents/rules/`.
2. **Use `skills.json` before copying or linking skills.**
   - Workspace `<repo>/.agents/skills.json`:

     ```json
     {
       "entries": [
         { "path": ".github/skills" }
       ]
     }
     ```

     (Relative paths resolve against `<repo>` where `.agents/` lives.)
   - Global `~/.gemini/config/skills.json`:

     ```json
     {
       "entries": [
         { "path": "~/.agents/skills" }
       ]
     }
     ```

     Pair with `~/.copilot/skills` pointing to `~/.agents/skills` (junction on
     Windows, symlink on Unix). Both tools now read one folder on disk.
3. **Wrap shared rules with `@[label](path)` only if verified.** AGY expands
   `@[label](path)` includes when enforcing the 24,000-byte per-file rule cap.
   If a user prefers not to touch `.github/copilot-instructions.md`, test a
   small `.agents/rules/copilot-instructions.md` using `trigger: always_on` and
   an include; if the active AGY version does not resolve it cleanly, either
   consolidate into `AGENTS.md` or inline a concise copy.
4. **Wrap shared hook scripts instead of forking logic.** Keep guard rules in
   one script and put only I/O schema translation in a small AGY adapter.
5. **Group global converted artifacts into one plugin**
   (`~/.gemini/config/plugins/<plugin-name>/`) so the user can toggle or delete
   everything reversibly without scattering files across `~/.gemini/config/`.

---

## 3. Instructions & Rules Translation

### `*.instructions.md` → `.agents/rules/*.md`

| Copilot frontmatter | AGY frontmatter |
| --- | --- |
| `applyTo: "**"` or missing/always-on | `trigger: always_on` |
| `applyTo: "src/**/*.{ts,tsx}"` | `trigger: glob` + `globs: "**/src/**/*.ts, **/src/**/*.tsx"` |
| `description: "..."` (no `applyTo`) | `trigger: model_decision` + `description: "..."` |
| Neither | `trigger: manual` |

**Formatting rules (AGY silently drops malformed rules):**

- `trigger` must be exact lowercase snake_case: `always_on`, `glob`,
  `model_decision`, or `manual` (never `alwaysOn` or `modelDecision`).
- `globs` must be **one comma-separated string**:
  - Flatten YAML arrays.
  - Expand brace patterns (`**/*.{ts,tsx}` → `**/*.ts, **/*.tsx`).
  - Prefix workspace-relative paths with `**/` (`src/**/*.cs` → `**/src/**/*.cs`).
  - Quote the string if it starts with `*` so YAML does not treat `*` as an
    alias/anchor.
- `model_decision` requires a non-empty `description`.
- **Size limits:**
  - Per rule file: **24,000 bytes** max (truncated on line boundaries after
    expanding includes). Never truncate silently — split by topic or ask.
  - Aggregate always-on + global rules budget: **20,000 tokens** (over-budget
    rules demote to file-path pointers).
- Remove Copilot-only prose (e.g., "use the `powershell` tool" or VS Code Chat
  dropdown instructions) and report what you removed.

---

## 4. Skills Sharing & Frontmatter Compatibility

Keep skills valid in **both** Copilot's `skill.schema.json` and AGY:

| Key | Copilot FC schema | AGY | Shared recommendation |
| --- | --- | --- | --- |
| `name` | Required, kebab-case ≤ 64, equals folder name | Required, lowercase hyphenated, equals folder name | Always include, match folder name |
| `description` | Required, 10–1024 chars | Required (router trigger) | Always include; lead with WHAT + `USE FOR:` / `DO NOT USE FOR:` |
| `metadata.version` | Required for user-level skills (`~/.agents/skills`, `~/.copilot/skills`); optional repo-level | Ignored / allowed | Include semver for user-level skills |
| `user-invocable`, `disable-model-invocation`, `argument-hint`, `allowed-tools` | Optional Copilot harness keys | Ignored | Safe to keep for Copilot |
| Extra undocumented top-level keys | Rejected (`additionalProperties: false`) | Ignored | Do not add arbitrary top-level keys |

**Deduplication tip:** If `~/.gemini/config/skills.json` registers
`~/.agents/skills`, remove duplicate per-skill junctions in
`~/.gemini/config/skills/` only *after* verifying AGY discovers all skills via
`skills.json`. Never leave stale copied folders behind.

---

## 5. Prompt Files → Skills

Copilot `.github/prompts/<name>.prompt.md` files map to AGY skills at
`skills/<name>/SKILL.md` (workspace `.agents/skills/` or global plugin
`skills/`).

- Frontmatter: `name: <name>` (kebab-case matching folder) and a clear
  `description` (from the prompt's `description` or first line).
- Drop Copilot-only keys (`mode`, `agent`, `model`, `tools` if incompatible).
- Replace `${input:...}`, `${selection}`, `${file}`, `$ARGUMENTS` placeholders
  with plain instructions (e.g., "Apply this to the files or text the user
  specified.").
- Prefer pointing to an existing skill if the prompt only invokes a workflow
  that already exists as a skill.

---

## 6. Custom Agents Translation

Convert `*.agent.md` → `agents/<name>.md`.

**Required frontmatter:**

```yaml
---
name: <name>
description: <non-empty description>
subagent: true
mainAgent: true   # or false if intended strictly as a subagent
tools:
  - read_file
  - edit_file
  - write_file
  - run_command
  - manage_task
  - search_web
---
```

- Always emit `tools:` explicitly (omitting it falls back to a small read-only
  default set).
- **Tool name mapping:**

  | Copilot / VS Code tool alias | AGY native tool |
  | --- | --- |
  | `read`, `view`, `readFile`, `search`, `findFiles`, `grep`, `glob`, `codebase` | `read_file` |
  | `edit`, `editFiles`, `replace` | `edit_file` |
  | `write`, `createFile`, `new` | `write_file` |
  | `execute`, `runInTerminal`, `terminal`, `powershell`, `bash`, `shell` | `run_command`, `manage_task` |
  | `fetch`, `websearch`, `web` | `search_web` |
  | `<mcp-server>/<tool>` | Keep only if the same MCP server is configured in AGY; otherwise drop and report |

- Drop Copilot-only keys (`model`, `handoffs`, `target`, `infer`, `color`,
  inline `mcp-servers` — move inline `mcp-servers` into `mcp_config.json` with
  user confirmation!).
- Prefix `name` (e.g. `copilot-reviewer`) if it clashes with AGY built-in agents
  (`self`, `research`, `browser`, `image-generator`).

---

## 7. Lifecycle Hooks Translation

Copilot and AGY hook contracts differ — **keep policy logic in one script** and
put a thin adapter in front of it.

### Event & Key Mapping

| Copilot (`hooks.json`) | AGY (`hooks.json`) | Structure |
| --- | --- | --- |
| `preToolUse` | `PreToolUse` | Grouped (`matcher` + `hooks`) |
| `postToolUse` | `PostToolUse` | Grouped (`matcher` + `hooks`) |
| `sessionStart` | `SessionStart` | Flat array of handlers |
| `userPromptSubmitted` | `PreInvocation` | Flat array (note: fires before **every** model call — gate on `invocationNum == 0`!) |
| `agentStop` | `Stop` | Flat array |
| `errorOccurred` | — (no direct equivalent) | Skip & report |

### Tool Matcher Mapping

| Copilot matcher | AGY matcher |
| --- | --- |
| `^powershell$`, `^bash$`, `^shell$`, `^execute$` | `run_command` |
| `^edit$`, `^replace$` | `edit_file` |
| `^create$`, `^write$` | `write_file` |
| `^view$`, `^read$`, `^grep$` | `read_file` |
| `^create_session$` (Copilot-only) | Skip & report |

### Schema Differences (Critical)

- Copilot wrapper keys: `"version": 1`, `"hooks": { ... }`, `"powershell": "..."`,
  `"bash": "..."`, `"timeoutSec": 30`.
- AGY top-level keys are **hook names** mapping to events:

  ```json
  {
    "issue-filing-guard": {
      "PreToolUse": [
        {
          "matcher": "run_command",
          "hooks": [
            {
              "type": "command",
              "command": "pwsh -NoProfile -File ./hooks/agy-adapter.ps1",
              "timeout": 30
            }
          ]
        }
      ]
    }
  }
  ```

- AGY runs `"command"` via `sh -c` on Unix and `cmd /c` on Windows.
- Working directory of a hook is the directory containing `hooks.json`.
- **Plugin root rule:** in native AGY plugins, `hooks.json` **must** sit at
  `<plugin>/hooks.json` (not `hooks/hooks.json`).
- **Strict protojson output (camelCase only):**
  - `PreToolUse` input: `toolCall.name`, `toolCall.args.CommandLine`, `cwd`,
    `workspacePaths`, `hookEventName`, `stepIdx`.
  - `PreToolUse` output: exit `0` and print
    `{"decision": "allow"|"deny"|"ask"|"force_ask", "reason": "..."}`.
    Unknown top-level keys fail deserialization (user/workspace hooks fail open!).
  - `Stop` output: `{"decision": "continue", "reason": "..."}` to block stop;
    check `continuationActive` to prevent loops.
  - `PreInvocation` fires on every model call in a turn; gate turn-start logic
    on `invocationNum == 0`.
  - Only `type: "command"` is supported (no HTTP or prompt hooks).

---

## 8. MCP Server Schema Translation

Allowed AGY keys per server in `mcp_config.json`:
`command`, `args`, `env`, `cwd`, `url`, `headers`, `disabled`, `variables`.
Drop `type`, `timeout`, `trust`, `alwaysAllow`, `tools`.

| Source field | AGY field |
| --- | --- |
| `command`, `args`, `env`, `cwd` | Same (make `cwd` absolute; no variable expansion in `cwd`) |
| `url` or `serverUrl` (Streamable HTTP) | `url` |
| `headers` | `headers` |
| `"X": "${env:X}"` or `"X": "$X"` in stdio `env` | Drop (inherited automatically from OS env) |
| `${env:X}`, `$X`, `${X:-default}` elsewhere | Rewrite to `${X}` and declare `{"name": "X", "title": "...", "description": "..."}` in `variables` |
| `"type": "sse"` or URL ending in `/sse` | Unsupported natively — offer stdio bridge `npx -y mcp-remote <url>` |

**Secret safety & plugin state:**

- Never print token/API key values in chat; refer to key names only.
- Keep literal secrets in place in the user's local `mcp_config.json`.
- A plugin declaring any MCP `variables` starts **disabled** until the user
  fills them in on the plugin page and enables the plugin.
- If a server name collides with an existing AGY server, prefix it (e.g.
  `copilot-<name>`).

---

## 9. Non-Portable / Skip List

Do not attempt to auto-convert these — list them in Step 2 & Step 4 with a
one-line note:

- Copilot BYOK manifests (`~/.copilot/byok-profiles.json`, `model-allowlist.json`)
- Copilot CLI extensions (`@github/copilot-sdk/extension`, canvas UIs)
- Copilot hooks targeting Copilot-only tools or event payloads (e.g.
  `create_session`)
- Copilot installed plugins containing Copilot-specific extensions/hooks (port
  only their portable `skills/` via `plugins.json`/`skills.json` or selective
  copy if the user asks)
- VS Code `settings.json` keys (`github.copilot.*`, `chat.*`)

---

## 10. Windows Notes & Gotchas

- **Junctions > Symlinks on Windows:** `New-Item -ItemType Junction -Path <link> -Target <target>` works without Administrator rights or Developer Mode. Symlinks may fail with privilege errors.
- **Path casing & slashes:** Use forward slashes in JSON configs (`~/.agents/skills`, `.github/skills`).
- **PowerShell hooks:** AGY executes hooks with `cmd /c` on Windows. Prefer explicit `pwsh -NoProfile -File <path>` (check if `pwsh` vs `powershell` is installed) and keep paths relative to `hooks.json` or absolute with quotes.
- **Plugin manifest (`plugin.json`):** Only use documented fields (`name`, `displayName`, `version`, `description`, `author`, `homepage`, `repository`, `disabled`). Unknown fields are silently dropped.
