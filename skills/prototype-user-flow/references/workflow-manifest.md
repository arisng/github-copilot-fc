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
  "openpencil": false,
  "taskfile": { "enabled": true, "include": "./taskfiles/proto.yml" }
}
```

| Key | Type | Default | Meaning |
|---|---|---|---|
| `schema_version` | string | required once the file exists | `"1.0"` |
| `openpencil` | boolean | `false` | Use the OpenPencil visual checkpoint (section 4 of the skill). Off means every OpenPencil step is skipped without ceremony. |
| `taskfile.enabled` | boolean | `true` | The repo exposes the prototype tasks through a Taskfile. |
| `taskfile.include` | string | `./taskfiles/proto.yml` | The file the root `Taskfile.yml` includes. |

Unknown keys are allowed, so a newer repo file still validates against an older
skill, and a key added later needs no migration.

## Commands

```bash
python3 scripts/manifest_cli.py init-workflow --file workflow.json [--openpencil]
python3 scripts/manifest_cli.py set-workflow --file workflow.json --key taskfile.enabled --value false
python3 scripts/manifest_cli.py validate-workflow --file workflow.json
```

`set-workflow` takes a dotted key for a nested field (`taskfile.include`). A
wrong type, an unknown key, or a bare object key is refused with `ERROR:` on
stderr and a non-zero exit.

## Growing the manifest

A new option is one entry in `WORKFLOW_KEYS` (its allowed values and shape) and
one entry in `WORKFLOW_DEFAULTS`, plus a row in the table above. The default must
preserve today's behaviour, so an existing repo never changes by upgrading.

## Taskfile wiring

With `taskfile.enabled`, the root `Taskfile.yml` includes the configured file,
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
