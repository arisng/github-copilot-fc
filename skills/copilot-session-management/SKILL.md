---
name: copilot-session-management
description: 'Manage GitHub Copilot Agents window sessions and their nested chats from an agent: create, list, inspect, message, steer, move, rename, archive, and delete sessions. Requires the Agents window session-management tools (Agent Host); other runtimes lack them. USE FOR: creating a nested session or an independent session; listing sessions with filters; reading another session or chat transcript; sending, replacing, or cancelling a cross-session message; steering a running chat; moving or promoting a nested chat; archiving or deleting a chat or session; organizing the Sessions list view. DO NOT USE FOR: authoring agent or skill files (use copilot-cli-agent-customization); spawning a separate Copilot CLI process (use copilot-cli-subsession); general coding.'
metadata:
  author: arisng
  version: 0.5.0
  status: candidate
---

# Copilot Session Management

Operate the session-management tool group the Agent Host provides in the Agents window. These tools act on sessions, not files, and are registered by the host, so no agent `tools:` frontmatter can grant or revoke them.

## Mandatory preflight

**Run this on every invocation, before calling any session-management tool (including `create_session`).** The `create_session` model guard is a `preToolUse` hook that denies a session created without an explicit model served by an active provider. A skill cannot intercept tool calls before the skill itself is loaded, so the first invocation of this skill runs the preflight before any create call, and the installed hook is the durable enforcement afterwards.

1. From this skill's installed folder, run:

   ```powershell
   pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Check
   ```

2. Act on the exit code:
   - **0** — guard is installed, current, registered, and the machine manifest has an active provider. Continue.
   - **1** — the guard file or its registration is `MISSING` or `STALE`: run `pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Apply`, report what was installed or repaired, then re-run `-Check` and continue only after exit 0.
   - **2** — input or dependency failure. If `$COPILOT_HOME/model-allowlist.json` is missing/unreadable or has no active provider, run the `copilot-byok` skill's guided `ask_user` setup first (it writes the manifest), then re-run `-Apply` and `-Check`. Other exit-2 causes (invalid `hooks.json`, missing bundled asset, bad arguments) are real errors: fix them and report the failure; do not call `create_session`.

   The preflight compares the installed guard file's content and its `hooks.json` registration every time, so no setup marker is needed: after `npx skills update`, an existing consumer repo with a missing or stale guard is detected and proactively repaired on its next skill invocation. Report what was installed or repaired, or that everything was already current.

3. **Never call `create_session` without an explicit `model`** served by an active provider in `$COPILOT_HOME/model-allowlist.json` (see [Create a session](#create-a-session)). The guard denies an omitted or unserved model before the request reaches the provider, and the deny reason names the manifest `model.default` to pass.

### Guard scopes and dependency

`ensure-session-model-guard.ps1` takes exactly one of `-Check` or `-Apply`, plus optional `-Scope Machine|Repo` (default `Machine`) and `-RepoRoot`:

- **Machine (default)** — installs `$COPILOT_HOME/hooks/create-session-model-guard.ps1` and merges a canonical `preToolUse` entry into `$COPILOT_HOME/hooks/hooks.json` whose `powershell` command runs `pwsh -NoProfile -File <absolute forward-slash path to the installed guard>` with `matcher: ^create_session$` and `timeoutSec: 30`. Use this for every session in every workspace.
- **Repo** — installs `<repo>/.github/hooks/create-session-model-guard.ps1` and merges the same canonical registration into `<repo>/.github/hooks/hooks.json` with repo-relative command `pwsh -NoProfile -File .github/hooks/create-session-model-guard.ps1`. Use `-RepoRoot <path>` when the current directory is not the repo root.

Both scopes preserve unrelated hooks and registrations and re-run idempotently. **Dependency is one-way:** this skill's guard and installer read the machine manifest owned by `copilot-byok` (`$COPILOT_HOME/model-allowlist.json`, default `~/.copilot/model-allowlist.json`); `copilot-byok` never depends on this skill. A missing manifest, unreadable JSON, or no active provider is reported as a dependency failure (exit 2) pointing at `copilot-byok`'s guided setup; complete that setup first.

**Self-migration from `llm-providers.json` (renamed 2026-12-29):** after `npx skills update`, a machine still holding only `$COPILOT_HOME/llm-providers.json` migrates automatically — this skill's installer (and the installed guard itself, on first `create_session`) renames it to `model-allowlist.json` when the new name is absent, never overwriting an existing file. No consumer-repo action is needed for the machine file. Sweep any repo-local references with `rg 'llm-providers'` and update survivors to `model-allowlist.json`; delete stale installed files under the old names (`assets/llm-providers.*`, `scripts/validate-llm-providers.py`) if an update left them behind.

## Runtime support

This skill is **Agents window only**, at the moment. Its tools are host-provided by the Agent Host's harnesses (Copilot, Claude, and the experimental Codex integration) and have no equivalent in the VS Code extension host's Local harness, in Copilot CLI, or in the GitHub.com cloud agent. In Copilot CLI the closest capability is spawning a separate `copilot` process (see `copilot-cli-subsession`).

If the tools are absent, the skill cannot act. Check availability with `tool_search_tool` first: a chat on the deferred tool surface (see [Deferred session tools](#deferred-session-tools)) cannot call `list_sessions` until a search activates it, so only report the tools truly absent when `tool_search_tool` finds none. Some tools are also individually gated: `move_session` needs the `chat.agentHost.moveChats.enabled` setting (default off) and the provider's `multipleChats` capability, and creation and messaging are throttled by the `chat.agentHost.agentOrchestrationLimits` setting (default on).

## Deferred session tools

The Agent Host decides a chat's tool surface when it launches the chat, and rebuilds it whenever the chat is resumed. Two shapes exist:

- **Deferred (generic) surface** — when the client forwards its tool-search capability, most tools are withheld behind `tool_search_tool`. The session-management tools (`list_sessions`, `create_session`, `send_message`, `get_session_context`, `get_current_session`, ...) are in that withheld set and become callable only after a `tool_search_tool` search activates them. Activated tools stay active, and each activation re-emits the tool baseline (the active list grows; it never shrinks within a chat).
- **Eager (full) surface** — a chat launched with no client tools attached, such as an independent `create_session`, gets every tool eagerly and has no `tool_search_tool`, so its first turns can call `list_sessions` directly.

**Resume rebuilds the surface.** A session that is shut down and later resumed — a wake from another chat's `send_message` does this — is rebuilt on the deferred surface even if it launched eager. Its earlier turns still show the direct calls; the resumed turns cannot repeat them until a search activates the tools.

**Failure shape to recognise:** calling a tool that is not in the currently active toolset returns an **empty assistant message** — no text, no tool call, and no error. Under autopilot each empty turn counts as a failed automatic continuation, and after five the session stops with `Autopilot stopped: it reached its limit of 5 automatic continuations before the task was marked complete.` The session looks silent, not errored.

**Rule:** after every resume, and before the first session-tool call of a chat, call `tool_search_tool` with a query naming the session tools. If one of them is absent from the active list, or an assistant turn comes back empty, call `tool_search_tool` — never retry an absent tool.

## MCP server enablement and lazy activation

Session-management tools do not enable or disable MCP servers: `create_session` and `send_message` have no MCP parameter, and an unknown key is ignored silently. Per-session enablement is an Agent Host client action (a toggle for that chat), stored as a `session`-scoped decision that outranks `workspace` and `global` decisions. No session-management tool writes it.

Workspace-level servers declared in `.mcp.json` (or `.github/mcp.json`) do not need to be globally disabled to protect model context. With `mcpToolRoutingEnabled` on (the default), each configured and enabled server gets a deferred `mcp_route_<server>_<hash>` proxy tool. On the deferred surface, its full tool schemas are not loaded up front; calling the proxy connects the server (including auth) and returns its tool names, after which `tool_search_tool` loads the schemas of only the tools the task needs. MCP server `instructions` are not injected by default.

Consequences for session orchestration:

- Prefer workspace-level enablement with narrow `tools` allowlists and deferred `mcp_route_*` activation over a global deny list with per-session exceptions.
- A globally disabled server has no `mcp_route_*` proxy. Enabling it for one session requires the client's per-session toggle, or `--enable-mcp-server=<name>` for one Copilot CLI run; a workspace `.mcp.json` cannot override a user-level disable.
- Activation is sticky within a chat: once a server's tool schemas are loaded via `tool_search_tool`, they remain active unless the session is resumed and its tool surface is rebuilt. Activate only the servers and tools the delegated task needs.

## Model

- A **session** is a card that groups one workspace, its changes, and its conversations.
- A **chat** is one conversation in a session. The main chat is `main: true`; **nested sessions** are peer chats listed in the parent's `chats` array.
- Nesting is **one level deep**. A nested chat cannot own chats of its own.
- Two link forms address a target, and they mean different things:

| Link | Targets |
|---|---|
| `agent-host-session://ahp-session/<session-id>` | The whole session (its main chat) |
| `agent-host-session://ahp-session/<session-id>?chat=<chat-id>` | One nested chat |

Get links from `list_sessions`; never hand-build them.

The two layers use different spellings for the same session:

- AHP channel URI (protocol): `ahp-session:/<uuid>` (single slash) and `ahp-chat:/<chat-id>`.
- Agent Host link (tools/UI): `agent-host-session://ahp-session/<uuid>`, optionally `?chat=<chat-id>`.

The id before `?chat=` is a session id; the id after it is a chat id from a different namespace. Do not try to match these ids against Copilot's on-disk records (see [Id namespaces](#id-namespaces)).

## Create a session

`create_session` is the only create path. Its parameters:

| Param | Required | Notes |
|---|---|---|
| `prompt` | yes | The chat's first message |
| `title` | no | Chat title, max 200 chars |
| `relationship` | no | `currentSession` (peer chat in this session, default) or `independent` (new top-level session). Any other value (`sibling`, …) is rejected with `Invalid create_session input: relationship must be "currentSession" or "independent"` |
| `model` | yes | Required by the installed guard (an omitted `model` is denied). Must be an available model id or name for the provider. The served set is owned by the `copilot-byok` skill's machine-level manifest at `$COPILOT_HOME/model-allowlist.json` (default `~/.copilot/model-allowlist.json`): `model.default` plus each active provider's `model.providers[].models[]` id. The harness-reported id wins when the two differ; the current template and machine use the provider slug `opencodego` (for example `opencodego/deepseek-v4.1-flash`) |
| `workspace` | no | Folder path; must exist |
| `worktree` | no | Boolean; requires `workspace`, and a Git folder with at least one commit |

- The custom agent, reasoning effort, and skills are **not** creation parameters; set them in the chat UI afterwards, or steer the chat.
- **Depend on `copilot-byok` for the model set.** Before passing `model`, read `$COPILOT_HOME/model-allowlist.json` (owned by [`copilot-byok`](../copilot-byok/SKILL.md)); use `model.default` or an id from an **active** provider. If the manifest is missing, unreadable, or has no active provider, run `copilot-byok`'s guided `ask_user` setup procedure first, then re-run the preflight. If the user declines setup, do not call `create_session`: the guard denies it (preflight exit 2) until the manifest exists. The dependency is one-way — `copilot-byok` never depends on this skill.
- **Always pass an explicit, served `model`.** Omitting `model` is denied by the installed guard before the request reaches the provider; a model id the target provider does not serve would fail the opening turn (`model_not_supported`, see [Pitfalls](#pitfalls)). The manifest above declares the served set: a model is accepted when its provider prefix matches an active provider id (for example `opencodego/...`) or its exact id is listed under an active provider. Use the harness-reported id (`opencodego/deepseek-v4.1-flash` is the current template/machine default); the CLI profile prefix `opencode-go-` is not a `create_session` model prefix.
- **Agent mode is not a parameter either, but it is inherited:** a nested chat created from an Autopilot parent came up in Autopilot (observed in the Agents window UI). Mode is not exposed to any session tool, so it cannot be read or set from an agent; to run a nested chat unattended, put the parent in Autopilot first.
- Unknown keys are **silently ignored** (no error), so a typo in an optional parameter fails quietly. Verify with `list_sessions` after creating.
- `relationship: independent` launches its chat on the **eager** tool surface (every tool present, no `tool_search_tool`); a later resume rebuilds that chat on the deferred surface (see [Deferred session tools](#deferred-session-tools)).
- To nest under a *different* session, create `independent`, then `move_session` it (see below).
- `relationship` and `workspace` are **independent axes**: either relationship can be workspace-bound or workspace-less (see [Workspace root](#workspace-root)).

### Workspace root

| `workspace` | `relationship: independent` | `relationship: currentSession` |
|---|---|---|
| omitted | Rooted in `~/.copilot/chats/<new-session-id>/` | Inherits the parent session's workspace |
| provided | Rooted in that folder | That folder (accepted; per-chat root override) |
| provided + `worktree: true` | Isolated Git worktree of that folder | Same, for the chat |

Pass `workspace` explicitly (and `worktree: false` when isolation is not wanted) whenever the working root matters. The `chats/` root for a workspace-less session is what makes a new conversation appear under `~/.copilot/chats/` instead of a project checkout.

### Id namespaces

The AHP ids in links are **not** the Copilot ids used on disk:

- `ahp-session:/<uuid>` / `ahp-chat:/<chat-id>` identify Agent Host objects.
- The Copilot harness persists each conversation separately, for example `~/.copilot/session-state/<conversation-uuid>/` (with `workspace.yaml`, `events.jsonl`) or `~/.copilot/chats/<id>/`.

A chat running on the Copilot harness can therefore show up as a native Copilot record while its AHP link carries a different id. Use `list_sessions` for Agent Host identity and `workspace.yaml` for Copilot identity; never join the two trees by id.

### Examples

```json
// Nested, shared workspace, explicit model (the current manifest default)
{ "relationship": "currentSession", "title": "review-auth-flow",
  "prompt": "Review the authentication flow in src/auth. Read-only: do not modify files. Report findings with severity.",
  "model": "opencodego/deepseek-v4.1-flash", "workspace": "c:/Workplace/Agents/github-copilot-fc", "worktree": false }

// Nested quick chat with no workspace
{ "relationship": "currentSession", "title": "summarize-adr-notes",
  "prompt": "Summarize the trade-offs in the design notes and list open questions.",
  "model": "opencodego/deepseek-v4.1-flash" }

// Independent session isolated in a new worktree
{ "relationship": "independent", "title": "issue-0103-isolated",
  "prompt": "Implement and test the fix for issue 0103. Run the smallest test command that covers it.",
  "model": "opencodego/deepseek-v4.1-flash",
  "workspace": "c:/Workplace/CodeF/rea-web-api", "worktree": true }
```

Every example carries an explicit `model`; substitute `model.default` or another id from an active provider in `$COPILOT_HOME/model-allowlist.json` when it differs.

Or state it in plain language: "Start a nested session under this one titled review-auth-flow, read-only, to review the auth flow and report findings."

Prompt wording matters because there is no `sibling` relationship: say "nested under this one" for `currentSession`, and "independent" or "new top-level session" for `independent`. A bare "create a new agent session" is ambiguous.

### Activate a skill explicitly with a slash command

To pin a skill at creation, start `prompt` with a slash command and a **valid skill name**, followed by that skill's argument text:

```json
{
  "relationship": "currentSession",
  "title": "draw-retry-state-machine",
  "model": "opencodego/deepseek-v4.1-flash",
  "prompt": "/d2 Draw the retry state machine for order fulfillment with guards. Return the .d2 source only."
}
```

The nested chat resolves the slash command as its first message, exactly as if typed in the UI, and activates the skill (confirmed by inspecting a `/d2` nested chat). Rules:

- **Slash command first.** The rest of `prompt` is passed as the command's argument; a `/name` anywhere else is ordinary text.
- **Use a valid skill name.** An unknown name does not activate anything; write skill names exactly as installed (kebab-case, no `.` or path).
- **One command per prompt.** Chain further work in follow-up `send_message` calls.
- **Keep constraints in the same prompt** ("read-only", "do not modify files"), after the command.
- Without a slash command, a skill can still fire from its `description` matching, but that is not deterministic; the slash command is the explicit path.

Activation is not visible in a transcript, so confirm it in the target chat's UI if it matters.

`move_session` re-parents an existing session: `relationship: nested` with `into: <link>` nests it, `independent` promotes a nested chat to top-level. It is gated by the `chat.agentHost.moveChats.enabled` setting (default off), requires the provider's `multipleChats` capability, and is callable only from a top-level chat. A self-move applies at the end of the turn, so make it the last call.

## Communicate across sessions

`send_message` is the cross-session channel. Target a session or `?chat=` link.

- `delivery: queue` (default) adds a separate turn; `delivery: steer` injects into the active turn and cannot be replaced or cancelled afterwards.
- Each send returns a `messageId` and `revision`. `operation: replace` or `cancel` needs both, and works only while the message is still pending:

| Outcome | Result |
|---|---|
| Pending message | `cancelled` / replaced |
| Already running | `notReplaced` / `notCancelled` with `reason: processing` |
| Finished | `notCancelled` with `reason: completed` |

- Delivery is asynchronous. Read the other side with `get_session_context`, which also lists `messagesSentByMe` with their status.
- An unknown session link is rejected with `session must match the URI of a known session`.

## Inspect and discover

- `get_session_context(session, detail, transcriptLimit)` reads a transcript. Long replies come back `truncated`; page them with `responseTurnId` plus `responseOffset` until `truncated: false`. It shows messages, not loaded skills, so confirm a skill's activation in the target chat's UI rather than from its transcript.
- `list_sessions` accepts filters: `workspace`, `status`, `unread`, `withPullRequest`, `includeArchived`, `createdAfter`, `createdBefore`, or a single `session` link (which ignores the other filters). An unknown link returns an empty list, not an error.
- `list_sessions` on a session also returns its `chats`, each with `title`, `openLink`, and status (`idle`, `idle,archived`, `inProgress`).
- `readSessionsList` reads the Sessions list presentation (grouping, sorting, filters, sections such as `pinned`, `inbox:working`, `archived`, with capping and `omittedSessions`).
- `organizeSessionsList` changes that presentation (group, pin, filter, collapse) without touching sessions.

### Resolving a copied chat link

A user-supplied `vscode-insiders://agents/agent-host-session/ahp-session/<session-id>/chat/<chat-id>` link is a VS Code deep link, not an accepted tool URI. Both `list_sessions(session=...)` (empty list) and `get_session_context(session=...)` (`session must match the URI of a known session`) reject it.

1. Strip `/chat/<chat-id>` and rewrite the prefix to `agent-host-session://ahp-session/<session-id>` — that parent session link works with both tools.
2. Call `get_current_session` first when the link may be the current session or one of its nested chats: it returns the parent `openLink` plus every `chats[].openLink` in one small payload, avoiding an unfiltered `list_sessions` dump (hundreds of KB when many sessions exist).
3. Only call unfiltered `list_sessions` when the target is not the current session; prefer `status`, `workspace`, or `createdAfter` filters to bound the response.
4. From the parent session's `chats` array, match `?chat=<chat-id>` to the requested chat and use that exact `openLink` for `get_session_context`, `send_message`, `rename_chat`, or `archive_chat`.

Large tool outputs saved to a temp file: project the JSON with Python (`json.load` + the fields you need) rather than `Get-Content -Raw` or repeated `view` calls, and prefer `detail='summary'` with a bounded `transcriptLimit` on `get_session_context`.

## Lifecycle and guards

- `rename_chat` renames one chat; chat titles are independent of the session title.
- `archive_chat` takes a chat link (one chat) or a main session link (the whole session). Archiving a worktree session commits and removes its worktree.
- `delete_session` is permanent and removes associated worktrees.
- Both refuse the chat or session they run in: `refusing to archive the chat this tool runs in`, `refusing to delete the current session`.

## Pitfalls

| Symptom | Cause | Fix |
|---|---|---|
| Optional parameter had no effect | Unknown key ignored silently | Use a supported parameter; verify with `list_sessions` |
| New session is top-level, not nested | Used `independent` | Use `currentSession`, or nest with `move_session` |
| `Invalid create_session input: relationship must be ...` | Used an unsupported value such as `sibling` | Use `currentSession` or `independent` |
| New chat appeared under `~/.copilot/chats/` | `independent` with no `workspace` | Pass `workspace` to root it in the project |
| `move_session` missing | `chat.agentHost.moveChats.enabled` is off | Turn the setting on |
| "must use the same agent" | Different harnesses | Move only into a session with the same agent |
| Move refused | Session has nested chats, is archived, or is changing workspace | Move chats individually or unarchive first |
| Cannot replace or cancel | Message already running or done | Send a new steering message instead |
| Skill did not activate | Slash command not first, or an invalid skill name | Put `/skill-name` first with the exact installed name |
| Opening turn fails: `Execution failed: 400 The requested model is not supported.` (`errorCode: model_not_supported`) | The guard was bypassed or disabled (preflight skipped, hook removed, or guard failed open), so `create_session` ran with an omitted or unserved `model` and the first turn booted on the harness baseline model the provider rejects | This is now prevented by the installed guard, which denies the call before the request reaches the provider and names the manifest `model.default` to pass. Run the preflight and pass an explicit served model. If it still happens, "Continue WIP" (send the next prompt) is only a recovery safety net after a guard failure: the chat switches to its configured model and resumes normally |
| Guard denies `create_session`: "has no model argument" or "not served by an active provider" | `model` was omitted, or came from an inactive/unlisted provider in `$COPILOT_HOME/model-allowlist.json` | Pass the suggested `model.default` or another id from an active provider; re-run the preflight (`-Check`, then `-Apply` if needed) so the installed copy and registration are current |
| No model manifest at `$COPILOT_HOME/model-allowlist.json` | The `copilot-byok` machine manifest was never set up on this machine | Run `copilot-byok`'s guided `ask_user` setup first, then re-run `ensure-session-model-guard.ps1 -Apply` and `-Check`. Until it exists the guard denies `create_session` (preflight exit 2); do not proceed without the manifest |
| `list_sessions` / `send_message` / `create_session` absent from the active list, or its call returns an empty assistant message | The chat is on the deferred tool surface (common after a resume woke it); the tool is merely deferred, not missing | Call `tool_search_tool` for the session tools, then call the tool; never retry an absent tool |
| Autopilot stopped with "it reached its limit of 5 automatic continuations" right after another chat's message woke the session | Each direct call to a deferred tool returned an empty turn, and five of them spent autopilot's continuation budget | Call `tool_search_tool` for the session tools and resume the task |
| No `mcp_route_*` proxy for a configured MCP server | Server is disabled in user or repository settings, or workspace MCP loading was skipped because the folder is untrusted; disabled servers get no proxy | Enable the server for this session in the client UI, via `--enable-mcp-server=<name>` for a CLI run, or in settings after trusting the folder; a workspace `.mcp.json` alone cannot override a user-level disable |
| MCP tool schemas accumulated in a delegated chat | A `mcp_route_*` proxy was called and its tools were loaded via `tool_search_tool`; activated tools stay active for that chat | Call route proxies and `tool_search_tool` only for the servers and tools the task needs, and narrow the server's `tools` allowlist |

## Verify

1. **Guard preflight:** `pwsh -NoProfile -File scripts/ensure-session-model-guard.ps1 -Check` exits 0 (run `-Apply` if 1). `-Apply` self-checks the installed copy with synthetic stdin payloads: an omitted `model` denies and `model.default` allows. Confirm the hook registration in `$COPILOT_HOME/hooks/hooks.json` (Machine) or `.github/hooks/hooks.json` (Repo): exactly one entry with `matcher: ^create_session$`, `timeoutSec: 30`, and the expected `powershell` command.
2. **After any create or move,** re-read with `list_sessions` (structure) and `get_session_context` (conversation), and confirm the new chat opened on the requested `model`. Skill activation is not visible in a transcript; confirm it in the target chat's UI.
3. **Guard refusal check (optional):** pipe `{"toolName":"create_session","toolArgs":{"prompt":"probe"}}` into the installed guard; it prints a deny verdict mentioning `model_not_supported` and the manifest `model.default`.
4. **After a resume:** `tool_search_tool` activates the session tools, and `list_sessions` then answers.
