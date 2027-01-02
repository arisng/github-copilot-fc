# Prototype Workflow Manifest

`workflow.json` records **how the prototype workflow runs in this
app**, not what the prototype contains. The IA data (roles, flows, pages,
screens, variants) stays in `flows.json`; this file only holds the
workflow's own options, so a repo can opt into or out of tooling without
touching the prototype structure.

It lives beside `flows.json` (normally `prototypes/`, or
`prototypes/<app-slug>/` in a multi-app workspace) and is optional:
**an absent file means the defaults**, so a repo that never opted in keeps
working unchanged.

## Shape

```json
{
  "schema_version": "1.0",
  "audience": "developer",
  "openpencil": false,
  "taskfile": { "enabled": true, "include": "./taskfiles/proto.yml" }
}
```

| Key | Type | Default | Meaning |
|---|---|---|---|
| `schema_version` | string | required once the file exists | `"1.0"` |
| `audience` | string | `developer` | Who the prototype is for: `developer` (developer-machine tooling assumed) or `non-dev` (consumer posture: task surface and OpenPencil off). |
| `openpencil` | boolean | `false` | Use the OpenPencil visual checkpoint (section 4 of the skill). Off means every OpenPencil step is skipped without ceremony. |
| `taskfile.enabled` | boolean | `true` (developer) / `false` (non-dev) | The repo exposes the prototype tasks through a Taskfile. |
| `taskfile.include` | string | `./taskfiles/proto.yml` | The file the root `Taskfile.yml` includes. |

Unknown keys are allowed, so a newer repo file still validates against an older
skill, and a key added later needs no migration.

## Audience profiles

`audience` records who the prototype is for so a consumer-targeted prototype
does not inherit developer defaults by accident. **The absent-key default is
`developer`, which is developer-centric by construction**: the task surface is
on and assumes `task`, `node` and Python on the machine. A consumer-targeted
prototype must set `audience` to `non-dev` explicitly; a one-off
`taskfile.enabled: false` flip is not a durable record of why.

| Audience | Task surface | OpenPencil | Hand-over |
|---|---|---|---|
| `developer` (default) | enabled unless `taskfile.enabled: false` | opt-in via `openpencil: true` | `task ...` tasks or direct commands |
| `non-dev` | always off | always off | direct `node ...` / `python3 ...` commands the agent runs; assume no `task` CLI on the consumer machine |

- `init-workflow --audience non-dev` records `audience: non-dev` with
  `taskfile.enabled: false` and OpenPencil off.
- `set-workflow --key audience --value non-dev` switches an existing manifest
  durably: it sets `openpencil` to `false` when present and `taskfile.enabled`
  to `false` while preserving `taskfile.include`.
- Explicitly enabling `openpencil` or `taskfile.enabled` under `non-dev` is
  refused with a validation error; switch back to `developer` first. Switching
  back does not re-enable tools by itself: opt back in with `set-workflow`.
- `verify_taskfile.py` resolves the same profile: a `non-dev` workflow exits 0
  through the disabled short-circuit without checking `task`, `node`, Python
  or OpenPencil binaries.

## Commands

```bash
python3 scripts/manifest_cli.py init-workflow --file workflow.json [--openpencil] [--audience developer|non-dev]
python3 scripts/manifest_cli.py set-workflow --file workflow.json --key audience --value non-dev
python3 scripts/manifest_cli.py set-workflow --file workflow.json --key taskfile.enabled --value false
python3 scripts/manifest_cli.py validate-workflow --file workflow.json
```

`set-workflow` takes a dotted key for a nested field (`taskfile.include`). A
wrong type, an unknown key, or a bare object key is refused with `ERROR:` on
stderr and a non-zero exit. `validate-workflow` prints the resolved posture
(`audience`, `openpencil`, `taskfile`).

## Growing the manifest

A new option is one entry in `WORKFLOW_KEYS` (its allowed values and shape) and
one entry in `WORKFLOW_DEFAULTS`, plus a row in the table above. The default must
preserve today's behaviour, so an existing repo never changes by upgrading.

## Taskfile wiring

With the resolved task surface enabled (the default `developer` audience and
`taskfile.enabled: true`), the root `Taskfile.yml` includes the configured file,
which defines the prototype tasks (`serve`, `stop`, `sweep`, `map:check`,
`artifacts:check`, `capture`, `check` as the combined map + artifacts gate, and
`openpencil:lint` when OpenPencil is on). `serve` and `stop` run
`tools/serve.mjs`, copied from the skill's `assets/serve.mjs` into the
prototype folder's `tools/` next to `sweep-variants.mjs`. `map:check` runs
`tools/generate_flow_map.py` through `tools/run-python.mjs`, copied from the
skill's `assets/run-python.mjs`, which tries `python3` then `python` on
macOS/Linux and `python` then `python3` on Windows. When OpenPencil is on,
`openpencil:lint` runs `tools/openpencil-lint.mjs`, copied from the skill's
`assets/openpencil-lint.mjs`, with Node on every platform (no PowerShell
dependency). The starter lives in the skill's `assets/taskfile-proto.yml`.
Verify the wiring, do not assume it:

```bash
python3 scripts/verify_taskfile.py --root .
```

It checks the include, the tasks and the binaries on PATH, and prints one
`OK`/`FAIL` line per check.
