---
name: repare-agent-host-session
description: "Repair VS Code Agents window sessions that fail to restore with 'session construction failed: Previously registered provider model ... is no longer registered' (GenericFailure). Rewrites the withdrawn model id to a currently registered replacement across Agent Host SQLite state, Copilot CLI session events, and VS Code chat state, with timestamped backups and integrity checks. Use when fixing one or all broken sessions after a BYOK provider retires a model; requires the withdrawn model id and replacement model id as arguments."
metadata:
  version: 1.0.0
  author: arisng
---

# Repare Agent Host Session

Fix sessions blocked by a withdrawn provider model without losing their conversation history or worktree changes.

## Arguments

Collect both model ids before acting; ask the user if either is unclear.

- **Missing (withdrawn) model**: exact id from the error, e.g. `opencodego/subq-savant-1.4-free`.
- **Replacement model**: a currently registered id on the same provider, e.g. `opencodego/hy4-flash`. Derive it from the healthy current session's `chats_v2.provider_data` (`model.id`), the CLI `session.start`/`session.model_change` events, or `chat.currentLanguageModel.panel.agent-host-copilotcli` in `globalStorage/state.vscdb`. Confirm with the user if several candidates exist.
- **Target session(s)**: one or more AHP session UUIDs (or `agent-host-session://` links) from the user's report, or `--all` to repair every session pinned to the withdrawn model.

The provider prefix of the missing model is authoritative; a bare model name inherits that provider.

## Determine the replacement model

```powershell
python -c "import os,sqlite3,json; from pathlib import Path; p=Path(os.environ['APPDATA'])/'Code - Insiders'/'User'/'globalStorage'/'agent-host.db'; c=sqlite3.connect(p.as_uri()+'?mode=ro',uri=True); print([json.loads(r[0])['model'] for r in c.execute('select provider_data from chats_v2 where provider_data like ? limit 10', ('%hy4%',))])"
```

Prefer the model currently selected in another healthy session on the same provider so token limits and `thinkingLevel` schema stay accurate.

## Run the repair

```powershell
python ~/.agents/skills/repare-agent-host-session/scripts/repair_session_model.py --session <uuid> --old-model <withdrawn-id> --new-model <replacement-id> --dry-run
python ~/.agents/skills/repare-agent-host-session/scripts/repair_session_model.py --session <uuid> --old-model <withdrawn-id> --new-model <replacement-id>
```

Repeat `--session` for several sessions, or use `--all` for every session registering the withdrawn model. Optional flags: `--thinking-level high` (default `high`), `--copilot-home <path>`, `--vscode-user-dir <path>`.

Always run `--dry-run` first to confirm the target sessions and affected files. On success the script prints `VERDICT GREEN` and the timestamped backup directory.

## What the script changes

| Store | Scope | Why |
|---|---|---|
| `agent-host.db` → `chats_v2.provider_data` | `model.id` on target sessions | Authoritative model registration read at session construction |
| `~/.copilot/session-state/<sdk>/events.jsonl` | `selectedModel`, `newModel`, `previousModel`, `providerRouting.registeredModel` on `session.resume` and `session.model_change` only | CLI replays these values when restoring a session |
| `workspaceStorage/*/state.vscdb` → `memento/interactive-session`, `chat.ChatSessionStore.index` | `selectedModel` and `modelConfiguration` on target session entries | VS Code chat input state |
| `globalStorage/state.vscdb` → `chat.modelConfiguration.panel.agent-host-copilotcli` and `chatLanguageModels.json` | Retires `<agent-host-copilotcli:old>` key, sets replacement thinking level | Stale per-model configuration |

Historical `assistant.message`, `tool.execution_*`, `session.usage_record`, and `session.shutdown` events are never rewritten. `chats_v2.metadata_hash` hashes `metadata` only, so `provider_data` edits do not invalidate it.

## Verify

1. Call `get_session_context` on the repaired AHP link (`agent-host-session://ahp-session/<uuid>`) and `list_sessions` with that link. The transcript and title must load with no `GenericFailure`, and the change count must be unchanged.
2. Confirm `VERDICT GREEN` and `integrity_check ok` for the modified SQLite databases.
3. To roll back, copy the backed-up `agent-host.db` family (`agent-host.db`, `-wal`, `-shm`), the listed `events.jsonl`, and the `state.vscdb` / `chatLanguageModels.json` files from the printed backup directory back to their original paths.

## Guardrails

- Never edit `$COPILOT_HOME/llm-providers.json` or `chatLanguageModels.json` model catalogs to re-add a withdrawn model; the endpoint no longer serves it.
- Back up the full `agent-host.db` WAL family before writing; the DB is WAL-mode and live VS Code holds it open.
- Keep `old-model` and `new-model` explicit arguments — never hard-code model ids in the skill or script.
