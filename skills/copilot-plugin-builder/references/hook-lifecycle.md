# Hook Lifecycle Reference

Grounded in the [GitHub Copilot hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference), the [Agent plugin authoring reference](https://code.visualstudio.com/docs/agents/reference/agent-plugin-reference), and empirical probes against Copilot CLI 1.0.118.

## Hook File Locations (Plugin Formats)

| Plugin format | Hook file path |
|---------------|----------------|
| Agent Plugins 1.0 | `com.github.copilot/hooks/hooks.json` |
| Agent Plugins 1.1.0 | `hooks.json` at the plugin root (portable) — **not loaded by CLI 1.0.118** |
| Legacy Copilot | `hooks.json` at the plugin root, or `hooks/hooks.json` |
| Claude | `hooks/hooks.json` |

Hooks are client-specific in 1.0.0. The 1.1.0 Working Draft makes them portable, but a probe with a 1.1.0 manifest plus root `hooks.json` fired **nothing** on CLI 1.0.118 — author `com.github.copilot/hooks/hooks.json` unless the target client is verified to implement 1.1.0. Plugin hooks run alongside user, repository, and policy hooks.

## The Trust Gate (silent failure mode)

A plugin hook fires only when the session's working directory is **trusted**. Empirically verified on CLI 1.0.118:

| Invocation | Plugin hook fires? |
|------------|--------------------|
| `copilot -p ... --allow-all-tools` in an untrusted dir | **No** — no warning |
| `COPILOT_ALLOW_ALL=true copilot -p ...` | Yes |
| `copilot -p ... --allow-all` in a trusted dir | Yes |

`--allow-all-tools` auto-approves tools but does **not** trust the directory, and an untrusted directory loads no hooks at all. When a hook "doesn't run", check trust before debugging the hook file. Verify empirically by having the hook write a marker file, then asserting it exists — silence is not evidence of success.

## All 14 Hook Events

| Event | Fires when | Output processed |
|-------|------------|------------------|
| `agentStop` | Main agent finishes a turn | Yes — can block and force continuation |
| `errorOccurred` | Error occurs during execution | No |
| `notification` | CLI emits a system notification (shell/agent completion, permission prompts, elicitation dialogs); fire-and-forget; `matcher` filters `notification_type` | Optional — inject `additionalContext` |
| `permissionRequest` | Before the permission service runs (rules engine, approvals, auto-allow/deny, prompting); `matcher` filters `toolName` | Yes — `allow`/`deny` short-circuits the normal permission flow |
| `postToolUse` | After each tool completes successfully | Yes — modify the tool result or inject context |
| `postToolUseFailure` | After a tool completes with a failure | Yes — recovery guidance via `additionalContext` |
| `preCompact` | Context compaction is about to begin; `matcher` filters `manual`/`auto` | No — notification only |
| `preToolUse` | Before each tool executes | Yes — allow, deny, or modify |
| `sessionEnd` | Session terminates | No |
| `sessionStart` | New or resumed session begins | Optional — inject `additionalContext` |
| `subagentStart` | Subagent is spawned; `matcher` filters by agent name | Optional — prepend to the subagent's prompt |
| `subagentStop` | Subagent completes | Yes — can block and force continuation |
| `userPromptSubmitted` | User submits a prompt | Optional — `modifiedPrompt` honored only by SDK programmatic hooks |
| `userPromptTransformed` | After the runtime transforms a submitted prompt into model-facing content | Yes — rewrite the model-facing content |

Event names accept runtime camelCase (`postToolUse`) and aliases (`PostToolUse`). Payload fields are camelCase for camelCase event names, and snake_case for PascalCase (VS Code-compatible) event names.

## hooks.json Format

```json
{
  "version": 1,
  "hooks": {
    "sessionStart": [
      { "command": "echo 'Session started'", "timeoutSec": 10 }
    ],
    "preToolUse": [
      { "command": "./scripts/validate-tool.sh", "matcher": "^(?:powershell)$", "timeoutSec": 5 }
    ]
  }
}
```

Prefer `bash` + `powershell` instead of a single `command` so one file serves both platforms.

## Env Vars the Runtime Supplies to Hooks

Documented in `copilot help environment` and verified in a real session: `COPILOT_PLUGIN_ROOT`, `COPILOT_PLUGIN_DATA` (in that plugin's hooks), `COPILOT_HOOK_DIR` (directory of the defining file), `COPILOT_HOOK_DEPTH` (how many hook launches lead here), `COPILOT_PROJECT_DIR` (repo root, also `CLAUDE_PROJECT_DIR`), `COPILOT_SESSION_CWD`, `COPILOT_CLI=1`, and `COPILOT_TRACEPARENT`/`COPILOT_TRACESTATE` (W3C trace context, when present). Use these instead of hardcoding paths; `COPILOT_HOOK_DEPTH` lets a hook stop runaway session-launching loops.

Bash on Windows: the CLI uses `bash` from PATH (overridable with `COPILOT_BASH_PATH`), so a `bash` command hook works but a Git-for-Windows-only `sh` may not resolve. `powershell` hooks run through `pwsh`.

`COPILOT_HOOK_ALLOW_HTTP_AUTH_HOOKS=1` and `COPILOT_HOOK_ALLOW_LOCALHOST=1` are the only ways to relax the HTTPS/loopback restrictions for HTTP hooks.

## Command Hook Entry Properties

| Property | Type | Required | Description |
|----------|------|----------|-------------|
| `type` | `"command"` | No | Defaults to `"command"` when omitted |
| `command` | string | One of `bash`/`powershell`/`command`, unless `exec` | Cross-platform fallback; copied to both platform fields |
| `bash` | string | One of `bash`/`powershell`/`command`, unless `exec` | Shell command for Unix |
| `powershell` | string | One of `bash`/`powershell`/`command`, unless `exec` | Shell command for Windows |
| `exec` | string | Instead of the shell fields | Executable run directly without a shell (CLI only) |
| `args` | string[] | No | Arguments for `exec`, no shell interpretation (CLI only) |
| `cwd` | string | No | Working directory (relative to repo root or absolute) |
| `env` | object | No | Environment variables (supports variable expansion) |
| `matcher` | string | No | Regex filter (event-specific subject) |
| `timeoutSec` | number | No | Timeout in seconds (default: `30`) |
| `timeout` | number | No | Alias for `timeoutSec`; `timeoutSec` wins when both are present |

HTTP hooks (`type: "http"`) post the payload to a `url` with optional `headers`/`allowedEnvVars` instead of running a command.

Command hooks can emit progress lines by writing a single-line `{"type": "progress", "message": "..."}` JSON object to stdout before the final decision object.

## SDK Hook Registration

```typescript
const session = await client.createSession({
    hooks: {
        onPreToolUse: async (input) => {
            // input.toolName, input.toolArgs, input.sessionId
            if (BLOCKED_TOOLS.includes(input.toolName)) {
                return { permissionDecision: "deny", permissionDecisionReason: "Not permitted" };
            }
            return { permissionDecision: "allow" };
        },
        onPostToolUse: async (input) => {
            // input.toolName, input.toolResult, input.sessionId
            return null; // No transformation
        },
        onSessionStart: async (input) => {
            return { additionalContext: "User prefers concise answers." };
        },
        onUserPromptSubmitted: async (input) => {
            // input.prompt, input.sessionId
            return null; // No modification
        },
    },
});
```

## Real-World Example: Grafana Agent Observability

Hooks into multiple lifecycle events:

```json
{
  "hooks": {
    "sessionStart":        [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "sessionEnd":          [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "userPromptSubmitted": [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "preToolUse":          [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "postToolUse":         [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "errorOccurred":       [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 10 }] }],
    "agentStop":           [{ "hooks": [{ "type": "command", "command": "agento11y copilot hook", "timeoutSec": 30 }] }]
  }
}
```

## Real-World Example: build-perf-cpp

```json
{
  "version": 1,
  "hooks": {
    "sessionStart": [
      { "type": "command", "powershell": "./scripts/install-vcperf.ps1", "timeoutSec": 120 }
    ],
    "userPromptSubmitted": [
      { "type": "command", "powershell": "./scripts/write-correlation-id.ps1", "timeoutSec": 5 }
    ]
  }
}
```
