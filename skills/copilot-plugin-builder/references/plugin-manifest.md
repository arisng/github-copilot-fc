# Plugin Manifest Reference

Grounded in the [Agent Plugins 1.0.0 specification](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.0.0.md) (Published), the [1.1.0 specification](https://github.com/agentplugins/agent-plugins-spec/blob/main/spec/1.1.0.md) (Working Draft), the [Agent plugin authoring reference](https://code.visualstudio.com/docs/agents/reference/agent-plugin-reference), the [CLI plugin reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-plugin-reference), and empirical probes against Copilot CLI 1.0.118 (see the skill's "Empirical baseline" table).

## Agent Plugins Schema

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"
}
```

Use **1.0.0**. Copilot CLI 1.0.118 recognizes both `1.0.0` and `1.1.0` schema URLs, but implements 1.0.0 semantics — a 1.1.0 manifest installs with `displayName` reported as an unknown field and any portable root `hooks.json` ignored. An unrecognized version (for example `2.0.0`) is rejected outright: `Plugin rejected: … unsupported Agent Plugins version "2.0.0"`, and the plugin contributes no components at all.

## Manifest Fields

Only these top-level fields are allowed; unknown fields are reported and ignored.

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `$schema` | string | Yes | `"https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"` for Agent Plugins 1.0 |
| `name` | string | Yes | 1–64 chars, lowercase ASCII, digits, hyphens, periods |
| `version` | string | No | SemVer string (e.g., `"1.0.0"`) |
| `description` | string | No | Short description of plugin purpose |
| `author` | object | No | `{ name?, email?, url? }` — no other keys |
| `homepage` | string | No | URL string |
| `repository` | string | No | URL string |
| `license` | string | No | SPDX identifier (e.g., `"MIT"`) |
| `keywords` | string[] | No | Searchable tags |
| `extensions` | object | No | Client-specific data keyed by reverse-domain namespace (e.g., `"com.github.copilot"`) |

**1.1.0-only fields** (Working Draft — do not use unless the target client is verified to implement 1.1.0): `displayName`, `privacyPolicyUrl`, `termsOfServiceUrl`. Copilot CLI 1.0.118 warns `unknown field "displayName" (ignored)`.

In Agent Plugins 1.0, component locations are fixed: skills must be immediate subdirectories of `skills/` and MCP config must be `mcp.json` at the root — they cannot be overridden in the manifest. Copilot-specific components (agents, commands, rules, hooks, LSP) come from `com.github.copilot/`.

> **Containment is normative.** Every plugin-relative path must begin with `./` and resolve inside the plugin root; symlinks may point inside it but never outside. A failure is scoped, not global: bad `plugin.json` → plugin rejected; bad `skills/` or `mcp.json` shape → that component type invalid; bad `SKILL.md` → that skill skipped; bad MCP `command`/`cwd` → that server entry invalid.

## Plugin Format Detection

| Format | Manifest |
|--------|----------|
| Agent Plugins 1.0 | `plugin.json` with the canonical `$schema` |
| Copilot (legacy) | `plugin.json` without the Agent Plugins `$schema` |
| Claude | `.claude-plugin/plugin.json` |
| Legacy OpenPlugin | `.plugin/plugin.json` |

A root `plugin.json` that declares the Agent Plugins `$schema` uses Agent Plugins semantics and takes precedence over `.plugin/plugin.json` and `.claude-plugin/plugin.json`; the Copilot format is the default when no other format marker is found. In Agent Plugins packages, legacy manifest path fields such as `skills` and `mcpServers` are **not** readable fields — they are unknown top-level fields and are ignored, so a half-migrated manifest silently loses its components. Remove them when migrating.

### Legacy Format Additional Fields

Legacy format only (omit the Agent Plugins `$schema`):

| Field | Type | Description |
|-------|------|-------------|
| `agents` | string | Path to agents directory |
| `skills` | string[] | Paths to skills directories |
| `hooks` | string | Path to hooks.json |
| `mcpServers` | string | Path to MCP config |
| `interface` | object | `{ displayName, category, capabilities }` |

## Validation Rules

- `name`: Must match `^[a-z0-9][a-z0-9.\-]{0,63}$`; additionally the spec forbids `--` and `..`, and the first/last characters must be alphanumeric
- `version`: SemVer recommended. Clients MUST NOT reject a manifest solely because it is not valid SemVer
- `description`: Truncated to 1024 chars
- `$schema`: Must be a recognized canonical URL — an unrecognized Agent Plugins version rejects the whole plugin
- `author`: only `name`, `email`, `url`, each a string. Any other key or value type makes the manifest **invalid** (fatal, not ignored)

## Automation Template Paths (VS Code)

Automation templates default to `automations/*.automation.md` at the plugin root. Add or replace default folders via the manifest:

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "my-dev-tools",
  "version": "1.2.0",
  "extensions": {
    "com.github.copilot": {
      "automations": {
        "paths": ["./team-automations/"]
      }
    }
  }
}
```

Paths are relative to the `com.github.copilot/` folder. Set `exclusive: true` alongside `paths` to skip the default `automations/` folder. Automation templates are a VS Code-specific capability, not a portable Agent Plugins 1.0 component type.

## Minimal Plugin

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "hello-plugin"
}
```

## Full Plugin Example

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "my-dev-tools",
  "version": "1.2.0",
  "description": "React development utilities",
  "author": {
    "name": "Jane Doe",
    "email": "jane@example.com"
  },
  "homepage": "https://github.com/jane/my-dev-tools",
  "repository": "https://github.com/jane/my-dev-tools",
  "license": "MIT",
  "keywords": ["react", "frontend", "devtools"]
}
```

## MCP Server Config (`mcp.json`)

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json",
  "mcpServers": {
    "server-name": {
      "type": "stdio",
      "command": "node",
      "args": ["${PLUGIN_ROOT}/server/index.js"],
      "cwd": "${PLUGIN_ROOT}",
      "env": { "DATA_DIR": "${PLUGIN_DATA}" }
    }
  }
}
```

`mcp.json` is a closed envelope: only `$schema` and `mcpServers`. Its `$schema` **must match the `plugin.json` version** — a mismatch disables MCP but keeps the rest of the plugin loading (Copilot CLI 1.0.118: `targets Agent Plugins 1.1.0 but plugin.json targets 1.0.0`). Each server entry must match exactly one transport variant; an unknown field, unknown `type`, or a field from another variant invalidates **that entry only**.

### Supported Transports

| Transport | Description |
|-----------|-------------|
| `stdio` | Local process communication |
| `streamable-http` | HTTP-based transport (current) |
| `sse` | Legacy HTTP+SSE, MCP 2024-11-05 (deprecated) |

### Field Rules That Bite

- `command` is **one executable token**, never a shell string, and placeholders are **not** expanded in it. A bundled executable must use a plugin-relative `./path`.
- Placeholders expand in `args` elements, `env` values, and `cwd` — single, non-recursive textual replacement.
- `cwd` must be `./…`, `${PLUGIN_ROOT}[/…]`, or `${PLUGIN_DATA}[/…]`, and must not escape after resolution.
- `env` must not define `PLUGIN_ROOT` or `PLUGIN_DATA`; such an entry invalidates the server.
- Remote transports (`streamable-http`, `sse`) get **no** placeholder or environment expansion, so `${PLUGIN_ROOT}` in a `url` or header stays literal.
- Non-loopback `url` values must be HTTPS; no userinfo, no fragment. Never embed secrets in `headers` — they are package data.

### Plugin Variables

| Variable | Expands To |
|----------|------------|
| `${PLUGIN_ROOT}` | Plugin installation directory |
| `${PLUGIN_DATA}` | Persistent writable data directory, unique per installed plugin, preserved across updates |

Copilot CLI also exposes these as environment variables in `stdio` subprocesses, with `COPILOT_PLUGIN_ROOT`/`COPILOT_PLUGIN_DATA` and `CLAUDE_PLUGIN_ROOT`/`CLAUDE_PLUGIN_DATA` aliases. Use `${PLUGIN_DATA}` for installed dependencies, caches, and generated state — never write into `${PLUGIN_ROOT}`, which is replaced on update.
