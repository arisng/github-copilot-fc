---
name: copilot-session-management
description: 'Manage GitHub Copilot Agents window sessions and their nested chats from an agent: create, list, inspect, message, steer, move, rename, archive, and delete sessions. Requires the Agents window session-management tools (Agent Host); other runtimes lack them. USE FOR: creating a nested session or an independent session; listing sessions with filters; reading another session or chat transcript; sending, replacing, or cancelling a cross-session message; steering a running chat; moving or promoting a nested chat; archiving or deleting a chat or session; organizing the Sessions list view. DO NOT USE FOR: authoring agent or skill files (use copilot-cli-agent-customization); spawning a separate Copilot CLI process (use copilot-cli-subsession); general coding.'
metadata:
  author: arisng
  version: 0.2.1
  status: candidate
---

# Copilot Session Management

Operate the session-management tool group the Agent Host provides in the Agents window. These tools act on sessions, not files, and are registered by the host, so no agent `tools:` frontmatter can grant or revoke them.

## Runtime support

This skill is **Agents window only**, at the moment. Its tools are host-provided by the Agent Host's harnesses (Copilot, Claude, and the experimental Codex integration) and have no equivalent in the VS Code extension host's Local harness, in Copilot CLI, or in the GitHub.com cloud agent. In Copilot CLI the closest capability is spawning a separate `copilot` process (see `copilot-cli-subsession`).

If the tools are absent, the skill cannot act. Check availability first (for example, a `list_sessions` call) and say so rather than inventing a workaround. Some tools are also individually gated: `move_session` needs the `chat.agentHost.moveChats.enabled` setting (default off) and the provider's `multipleChats` capability, and creation and messaging are throttled by the `chat.agentHost.agentOrchestrationLimits` setting (default on).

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
| `model` | no | Must be an available model id or name for the provider. The served set is owned by the `copilot-byok` skill's machine-level manifest at `$COPILOT_HOME/llm-providers.json` (default `~/.copilot/llm-providers.json`): `model.default` plus each active provider's `model.providers[].models[]` id. The harness-reported id wins when the two differ |
| `workspace` | no | Folder path; must exist |
| `worktree` | no | Boolean; requires `workspace`, and a Git folder with at least one commit |

- The custom agent, reasoning effort, and skills are **not** creation parameters; set them in the chat UI afterwards, or steer the chat.
- **Depend on `copilot-byok` for the model set.** Before passing `model`, read `$COPILOT_HOME/llm-providers.json` (owned by [`copilot-byok`](../copilot-byok/SKILL.md)); use `model.default` or an id from an **active** provider. If the manifest is missing or empty, run `copilot-byok`'s guided `ask_user` setup procedure in this context, then continue. If the user declines setup, continue with an explicit warning and no model recommendation.
- **Choose a supported `model`.** A model id the target provider does not serve fails the opening turn (`model_not_supported`, see [Pitfalls](#pitfalls)); the manifest above is where the served set is declared.
- **Agent mode is not a parameter either, but it is inherited:** a nested chat created from an Autopilot parent came up in Autopilot (observed in the Agents window UI). Mode is not exposed to any session tool, so it cannot be read or set from an agent; to run a nested chat unattended, put the parent in Autopilot first.
- Unknown keys are **silently ignored** (no error), so a typo in an optional parameter fails quietly. Verify with `list_sessions` after creating.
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
// Nested, shared workspace, explicit model
{ "relationship": "currentSession", "title": "review-auth-flow",
  "prompt": "Review the authentication flow in src/auth. Read-only: do not modify files. Report findings with severity.",
  "model": "<available model id>", "workspace": "c:/Workplace/Agents/github-copilot-fc", "worktree": false }

// Nested quick chat with no workspace
{ "relationship": "currentSession", "title": "summarize-adr-notes",
  "prompt": "Summarize the trade-offs in the design notes and list open questions." }

// Independent session isolated in a new worktree
{ "relationship": "independent", "title": "issue-0103-isolated",
  "prompt": "Implement and test the fix for issue 0103. Run the smallest test command that covers it.",
  "workspace": "c:/Workplace/CodeF/rea-web-api", "worktree": true }
```

Or state it in plain language: "Start a nested session under this one titled review-auth-flow, read-only, to review the auth flow and report findings."

Prompt wording matters because there is no `sibling` relationship: say "nested under this one" for `currentSession`, and "independent" or "new top-level session" for `independent`. A bare "create a new agent session" is ambiguous.

### Activate a skill explicitly with a slash command

To pin a skill at creation, start `prompt` with a slash command and a **valid skill name**, followed by that skill's argument text:

```json
{
  "relationship": "currentSession",
  "title": "draw-retry-state-machine",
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
| Opening turn fails: `Execution failed: 400 The requested model is not supported.` (`errorCode: model_not_supported`) | The `model` passed at creation was not served by the target provider, so the first turn ran on a baseline model the endpoint rejects. The baseline differs per harness | Send the next prompt to continue: the chat switches to its configured model and resumes normally. The durable fix is choosing a supported model at creation, from the ids the provider actually serves |
| No model manifest at `$COPILOT_HOME/llm-providers.json` | The `copilot-byok` machine manifest was never set up on this machine | Run `copilot-byok`'s guided `ask_user` setup, then continue; if the user declines, proceed without model guidance |

## Verify

After any create or move, re-read with `list_sessions` (structure) and `get_session_context` (conversation). Skill activation is not visible in a transcript; confirm it in the target chat's UI.
