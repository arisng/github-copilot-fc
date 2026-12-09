# Grounding Sources for the Tools Inventory

The `copilot-tools-inventory-refresh` skill verifies `tools/inventory.yaml` against every Copilot runtime, using independent grounding sources per runtime. A refresh consults both the documentation and, where the runtime is reachable, live introspection.

## 0. The runtimes and their keys

| Runtime | Inventory key | Grounding |
|---|---|---|
| GitHub Copilot CLI | `cli` | Docs + local `copilot` binary |
| VS Code extension host | `vscode` | VS Code docs; a live editor session |
| Agent Host (Agents window / Copilot SDK harness) | `agent_host` | VS Code Agents docs; a live Agents window session |
| GitHub Copilot app | `cli` (shares the CLI vocabulary; differences in `notes`) | Copilot app docs |
| GitHub.com cloud agent | `github_copilot` | Custom-agents configuration docs |

Keep the terms distinct: the **Agents window** is a client that displays sessions, the **Agent Host** is the process that owns and runs them, and the **extension host** is the separate process that runs editor extensions (the **Local** harness path). The **Copilot app** is a desktop client of the same Agent Host / SDK stack, and `github_copilot` is the cloud agent on github.com.

## 1. Official Documentation

| Source | URL | Runtime | What to extract |
|--------|-----|---------|-----------------|
| GitHub Copilot CLI command reference | <https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference> | `cli`, `github_copilot` | Command-line commands, flags, and the **Tool availability values** section (concrete built-in tool names accepted by `--available-tools` / `--excluded-tools`) |
| Custom agents configuration | <https://docs.github.com/en/copilot/reference/custom-agents-configuration> | `github_copilot`, `cli` | Agent `tools:` frontmatter aliases and MCP namespace conventions |
| Customization cheat sheet | <https://docs.github.com/en/copilot/reference/customization-cheat-sheet> | all | Cross-cutting alias/spelling quick reference |
| CLI plugin reference | <https://docs.github.com/en/copilot/reference/cli-plugin-reference> | `cli` | Plugin-bundled tool/MCP surface |
| VS Code Agent Host architecture | <https://code.visualstudio.com/docs/agents/concepts/agent-host> | `agent_host`, `vscode` | Process boundaries: client vs harness vs Agent Host vs extension host, the Local harness, session ownership |
| VS Code agent harnesses | <https://code.visualstudio.com/docs/agents/run/agent-harnesses> | `agent_host` | The Copilot, Claude, and Codex harnesses and their tool vocabularies |
| VS Code tools | <https://code.visualstudio.com/docs/agents/run/tools> | `agent_host`, `vscode` | Which tools a session can use, and how clients contribute them |
| VS Code manage sessions | <https://code.visualstudio.com/docs/agents/run/sessions/manage-sessions> | `agent_host` | Session and nested-chat behavior |
| Copilot app documentation | <https://docs.github.com/en/copilot> | `cli` (app) | The desktop app's surface; compare against the CLI vocabulary |
| Overview of customizing Copilot CLI | <https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/quickstart-for-customizing> | `cli` | High-level customization surface |

Fetch via `web_fetch`. Note the command-reference page is long (about 1.9M characters) and embeds its tables as escaped HTML; use `start_index` pagination to reach the "Tool availability values" section.

## 2. Local Introspection

Run these commands and capture output:

```powershell
copilot version          # -> cli_version metadata
copilot --help           # flags including --available-tools / --excluded-tools / --allow-tool / --deny-tool
copilot plugins list     # discovered MCP servers, skills, plugins, LSPs
code --version           # -> vscode_version metadata (when VS Code is installed)
```

Optionally, inside an interactive session: `/env` lists loaded instructions, MCP servers, skills, agents, hooks, plugins, LSPs, and extensions; inside an Agents window session the session-management tools are visible directly. Capture a runtime's version only from that runtime; never seed another runtime's key with the CLI version.

## 3. Workspace Corpus (removed 2026-11)

The former `.docs/reference/copilot/cli/` corpus was removed in the 2026-11 workspace cleanup, and `tools/vscode/toolsets/` went with it. Grounding now comes from section 1 (official docs for every runtime), section 2 (live output where a runtime is reachable), and this skill's `references/`.

## 4. Known Deliberate Nuances (do not "fix" these away)

- **Alias vs concrete built-in split**: `official_alias` in the YAML is the *conceptual* cross-runtime alias (e.g. `execute`, `read`, `agent`), which differs from the CLI-frontmatter alias set (`bash`, `view`, `edit`, `search`). Preserve both.
- **`create`**: valid as a concrete CLI built-in (`cli-file-write-family`), NOT valid as an agent `tools:` alias.
- **Client vs host**: the Agents window is an Agent Host *client*; do not move Agent Host tools into the `vscode` extension-host entries just because the window is in VS Code.
- **Local harness**: a session on the extension host (the Local harness, or a pre-Agent-Host session) is `vscode`, not `agent_host`.
- **App shares the CLI vocabulary**: the Copilot app's tools are recorded under `cli`; put app-only differences in `notes`.
- **`runtime-dependent` / `(closest)` / `runtime-specific`** encodings: see the "Value Encoding Rules" in `SKILL.md`.
- **Curation over adoption**: the inventory lists *important* tools, not the entire live tool surface. The drift report proposes additions; the author decides.
