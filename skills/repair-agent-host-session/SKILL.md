---
name: repair-agent-host-session
description: "Repair VS Code Agents window sessions that fail to restore with the exact error 'session construction failed: Previously registered provider model ... is no longer registered' (GenericFailure) after a BYOK provider retires a model. Rewrites the withdrawn model id to a currently registered replacement across Agent Host SQLite state, Copilot CLI session events, and VS Code chat state, with timestamped backups and integrity checks; requires the withdrawn and replacement model ids as arguments. DO NOT USE FOR: ordinary errored chats, abandoned WIP follow-ups, missing session links, or other 'broken session' reports without that exact model-retirement error."
metadata:
  version: 1.1.3
  author: arisng
---

# Repair Agent Host Session

Fix sessions blocked by a withdrawn provider model without losing their conversation history or worktree changes.

## Arguments

Collect both model ids before acting; ask the user if either is unclear.

- **Missing (withdrawn) model**: exact id from the error, e.g. `opencodego/subq-savant-1.4-free`.
- **Replacement model**: a currently registered id on the same provider, e.g. `opencodego/hy4-flash`. Precedence: the healthy current session's `chats_v2.provider_data` (`model.id`) and its `session.resume`/`session.model_change` events; use `chat.currentLanguageModel.panel.agent-host-copilotcli` in `globalStorage/state.vscdb` only as fallback. Confirm with the user if several same-provider candidates remain.
- **Target session(s)**: one or more AHP session UUIDs (or `agent-host-session://` links) from the user's report, or `--all` to repair every session pinned to the withdrawn model.

The provider prefix of the missing model is authoritative; a bare model name inherits that provider.

## Inspect and determine the replacement model

Read-only `--inspect` reports every chat, SDK event file, mirror row, and remaining stale count for the target session (`VERDICT GREEN stale=0` when clean).

```powershell
pwsh ~/.agents/skills/repair-agent-host-session/scripts/repair_session_model.py --inspect --old-model <withdrawn-id> --session <uuid>
```

To list healthy models, pipe a single-quoted here-string to Python so PowerShell leaves the quotes intact:

```powershell
@'
import os, sqlite3, json
from pathlib import Path
p = Path(os.environ['APPDATA']) / 'Code - Insiders' / 'User' / 'globalStorage' / 'agent-host.db'
c = sqlite3.connect(p.as_uri() + '?mode=ro', uri=True)
print([json.loads(r[0])['model'] for r in c.execute('select provider_data from chats_v2 where provider_data like ? limit 10', ('%hy4%',))])
'@ | python -
```

Prefer the model currently selected in another healthy session on the same provider so token limits and `thinkingLevel` schema stay accurate.

## Run the repair

```powershell
python ~/.agents/skills/repair-agent-host-session/scripts/repair_session_model.py --session <uuid> --old-model <withdrawn-id> --new-model <replacement-id> --dry-run
python ~/.agents/skills/repair-agent-host-session/scripts/repair_session_model.py --session <uuid> --old-model <withdrawn-id> --new-model <replacement-id>
```

Repeat `--session` for several sessions, or use `--all` for every session registering the withdrawn model. Optional flags: `--thinking-level high` (default `high`), `--copilot-home <path>`, `--vscode-user-dir <path>`, `--inspect`.

Always run `--dry-run` first to confirm every chat and affected file; the dry-run counts all chats and SDKs owned by each target session. On success the script prints `VERDICT GREEN`, zero `REMAINING` counts, and the timestamped backup directory.

## What the script changes

| Store | Scope | Why |
|---|---|---|
| `agent-host.db` → `chats_v2.provider_data` | `model.id` on every chat of target sessions | Authoritative model registration read at session construction |
| `agent-host.db` → `session_chats`, `chat_row_mirror`, `session_state_values`, `metadata` legacy mirrors | Cached `model.id` and model configuration rows owned by target sessions | VS Code reads these mirrors alongside `chats_v2` |
| `~/.copilot/session-state/<sdk>/events.jsonl` | `selectedModel`, `newModel`, `previousModel`, `providerRouting.registeredModel` on `session.resume` and `session.model_change` only, for every SDK owned by target sessions | CLI replays these values when restoring a session |
| `workspaceStorage/*/state.vscdb` → `memento/interactive-session`, `chat.ChatSessionStore.index` | `selectedModel` and `modelConfiguration` on target session entries | VS Code chat input state |
| `globalStorage/state.vscdb` → `chat.modelConfiguration.panel.agent-host-copilotcli` and `chatLanguageModels.json` | Retires `<agent-host-copilotcli:old>` key, sets replacement thinking level | Stale per-model configuration |

Historical `assistant.message`, `tool.execution_*`, `session.usage_record`, and `session.shutdown` events are never rewritten. `chats_v2.metadata_hash` hashes `metadata` only, so `provider_data` edits do not invalidate it.

## Verify

1. Call `get_session_context` on the repaired AHP link (`agent-host-session://ahp-session/<uuid>`) and `list_sessions` with that link. The transcript and title must load with no `GenericFailure`, and the change count must be unchanged.
2. Confirm `VERDICT GREEN`, `integrity_check ok` for the modified SQLite databases, and `--inspect` reporting `VERDICT GREEN stale=0` for the target session. The script refuses `VERDICT GREEN` while any chat, mirror, or authoritative event field of a target session still registers the withdrawn model.
3. To roll back, copy the backed-up `agent-host.db` family (`agent-host.db`, `-wal`, `-shm`), the listed `events.jsonl`, and the `state.vscdb` / `chatLanguageModels.json` files from the printed backup directory back to their original paths.

## Guardrails

- Never edit `$COPILOT_HOME/model-allowlist.json` or `chatLanguageModels.json` model catalogs to re-add a withdrawn model; the endpoint no longer serves it.
- Back up the full `agent-host.db` WAL family before writing; the DB is WAL-mode and live VS Code holds it open.
- Keep `old-model` and `new-model` explicit arguments — never hard-code model ids in the skill or script.
