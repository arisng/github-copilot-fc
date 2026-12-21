# Workspace Manifest (`prototypes/manifest.json`)

`prototypes/` is the repo-root home of the prototype artifacts. A repo with one
app keeps the skill files directly under `prototypes/`; a repo that carries
several apps (for example several Playground applications in one monorepo)
nests one self-contained folder per app and declares the layout in
`prototypes/manifest.json`.

`design-system/` uses the same workspace-manifest convention and the same
top-level envelope, so one reader handles either home.

## Shape

```json
{
  "schema_version": "1.0",
  "layout": "multi-app",
  "apps": [
    { "slug": "playground-lifeline-v2", "name": "Lifeline V2 · Participant journey" }
  ]
}
```

| Key | Type | Default | Meaning |
|---|---|---|---|
| `schema_version` | string | required once the file exists | `"1.0"` |
| `layout` | string | `"single-app"` | `"single-app"` or `"multi-app"` |
| `apps` | array | `[]` | App scopes; required (non-empty) when `layout` is `multi-app` |
| `apps[].slug` | string | required | Kebab-case folder slug (`^[a-z0-9][a-z0-9-]*$`) |
| `apps[].name` | string | required | Human-readable app name |
| `apps[].path` | string | `slug` | Relative folder under `prototypes/`; must stay inside it |

An absent manifest, or `"layout": "single-app"`, means the native flat shape:
`flows.json`, `workflow.json`, `map.json`, `pages/`, `flows/`, `assets/`, and
`index.html` live directly under `prototypes/`.

## Multi-app Layout

```text
prototypes/
  manifest.json
  playground-lifeline-v2/
    flows.json
    workflow.json
    map.json
    index.html
    glossary.md
    assets/
    flows/
    pages/
    tools/
  another-app/
    ...
```

Each app folder is self-contained: prototype paths inside its `flows.json`, its
tools, and its hub links are relative to that folder. Pass `--file
prototypes/<app-slug>/flows.json` to every `manifest_cli.py` command, and put
`workflow.json` beside it.

## App vs Variant Vocabulary

| Term | Meaning |
|---|---|
| **app** | One application scope declared in the workspace manifest: a prototype folder under `prototypes/` and (later) one app scope under `design-system/`. |
| **variant** | One design-system package under an app: one `ui-ux-pro-max` project package (`MASTER.md` folder) with a single slug. |
| **project-slug** | `ui-ux-pro-max`'s own folder name; it is the variant slug. |

A single-app repo collapses the two: the app scope is implicit and the variant
slug is the project slug. In a multi-app repo the same app slug appears in both
`prototypes/manifest.json` and `design-system/manifest.json`.

## Validate

```bash
python3 scripts/manifest_cli.py validate-workspace --root prototypes
```

The check reads `manifest.json` (absent or `single-app` passes), enforces the
envelope, unique kebab-case slugs, and — for `multi-app` — that every declared
app folder exists and holds a `flows.json`; an undeclared app folder that holds
a `flows.json` is reported too. It never edits anything.

## Growing the Manifest

`apps[]` entries accept home-specific keys beyond `slug`, `name`, and `path`.
`design-system/manifest.json` uses them to record each app's variants and an
optional `prototype` path linking a variant to its prototype scope.
