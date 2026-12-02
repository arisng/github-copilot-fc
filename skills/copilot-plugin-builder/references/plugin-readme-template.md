# Plugin README Template

Consumer-facing README skeleton for a shipped plugin. Copy the template below into the
plugin's `README.md`, replace every `<placeholder>` slot, and keep all six sections —
the submission review grades against it (see
[submission-review.md](submission-review.md) → README quality). Delete component tables
the plugin does not ship.

````markdown
# <plugin-name>

<One-paragraph pitch: what the plugin does, who it is for, and the outcome it produces — two or three sentences, not a feature list.>

## Installation

Marketplace flow (the supported channel):

```bash
/plugin marketplace add <marketplace-repo>
/plugin install <plugin-name>@<marketplace-name>
```

Equivalent from a shell:

```bash
copilot plugin marketplace add <marketplace-repo>
copilot plugin install <plugin-name>@<marketplace-name>
```

Local development alternative (not for distribution — direct installs are deprecated and
are copied into `~/.copilot/installed-plugins/_direct/`, so reinstall after every edit):

```bash
copilot plugin install <path>
```

## Quick start

1. <Install the plugin and open a new Copilot session.>
2. <One command or prompt that demonstrates the core value.>
3. <The result the user should see.>

## How it works

<Short paragraph: which components load, what they call, and any prerequisites (runtime, credentials, files). Bullets welcome for multi-step flows. State the trust requirement if the plugin ships hooks — hooks only run in a trusted working directory.>

## Components

One table per component type shipped; delete the rest.

| Skill | Description |
| ----- | ----------- |
| `<skill-name>` | <what it does and when to use it> |

| Command | Description |
| ------- | ----------- |
| `/<command-name>` | <what it runs> |

| Agent | Description |
| ----- | ----------- |
| `<agent-name>` | <scope and tool access> |

| Hook | Event | Description |
| ---- | ----- | ----------- |
| `<script>` | `<event>` | <why it fires> |

| MCP server | Description |
| ---------- | ----------- |
| `<server-name>` | <tools it provides> |

## License

MIT — see [LICENSE](../../LICENSE) in the repository.

<!-- A release bundle has no ../../LICENSE two levels up. Ship a LICENSE inside the
     bundle, or keep a plain "MIT" statement without the relative link. -->
````

Slots used above: `<marketplace-repo>`, `<marketplace-name>`, `<plugin-name>`, `<path>`,
`<skill-name>`, `<command-name>`, `<agent-name>`, `<script>`, `<event>`,
`<server-name>` — replace every one; the submission review fails on leftover `<...>`.
