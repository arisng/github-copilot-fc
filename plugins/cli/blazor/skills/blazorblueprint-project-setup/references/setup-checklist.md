# Setup checklist

An explicit inventory of everything this skill touches, in two forms that
share one source of truth:

- [setup-checklist.json](setup-checklist.json) - each item with an ID, aspect,
  requirement, gate, and a machine check.
- [../scripts/check_setup_checklist.py](../scripts/check_setup_checklist.py) -
  runs those checks and reports PASS/FAIL/WARN/TODO per item.

## Run it

```sh
python .github/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py
python .github/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py --level quick
python .github/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py --format md
python .github/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py --format json
```

Options:

- `--root PATH` - project root (default `.`)
- `--level quick|gates|manual` - `quick` skips the slow build/test gates,
  `gates` (default) adds them, `manual` also renders the human-review items
- `--format text|md|json` - console report, a checklist table, or raw results
- `--checklist PATH` - use a different checklist file
- `--manifest PATH` - a specific .blazor/manifest.json (default: auto-discovered); the manifest supplies host/client paths, gate commands, and the page map, and gate items it does not declare are SKIP

Exit code is 0 only when no item fails. Items with `severity: warn` never
fail the run. A `manual` item is printed as TODO for a human and is never
auto-passed.

## Levels and gates

| Level | Meaning |
|---|---|
| quick | Fast file and structure checks |
| gates | Adds commands: `dotnet build`, `task build`, `task test`, `task lint`, `task lint-python`, the render-mode illustrations |
| manual | Human judgement items (showcase curation, regeneration discipline, page-exception reasons) |

| Gate | Tool |
|---|---|
| check_setup_checklist | this script |
| task lint-components / task build / task test / task lint / task lint-python | repo gates |
| dotnet build | scaffold sanity |
| blazor-render-modes | `check_render_modes.py`, `page_map.py` (illustrations, not gates) |
| git config core.hooksPath .githooks | one-time clone setup |

## Groups

| Group | Step | Covered by |
|---|---|---|
| SC Scaffold | 1 | host/client projects, .NET 10, BB packages, showcase, first build |
| TW Tailwind build | 2 | output exists/fresh/committed, @source resolves/covers, Taskfile task, node_modules ignored, stylesheet linked and ordered |
| CL Component layout | 3 | no Pages/, landing page, feature imports, layout gate, hook, re-run css |
| RM Render modes | 4 | Routes + HeadOutlet mode, server/WASM wiring pairs, client DI, illustrations, exceptions |
| VF Verification gates | 5 | build, test, format, Python lint |

## Adding an item

1. Append an object to `items` in [setup-checklist.json](setup-checklist.json)
   with a unique `id` (`<group>-NN`), the `group`, `aspect`, `requirement`,
   `level`, `gate`, and a `check`.
2. Pick a `check.type` already implemented in the script (`file_contains`,
   `sources_resolve`, `taskfile_task`, `command`, `manual`, ...). To add a new
   type, implement a `check_<type>` function and register it in `CHECKS`.
3. Run the script at `--level quick` first, then `--level gates`.
