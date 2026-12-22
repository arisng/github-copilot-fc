---
name: blazorblueprint-project-setup
description: 'Scaffold a BlazorBlueprint (BB) Blazor Web App end-to-end from the official `dotnet new blazorblueprint` template and wire the Tailwind build so it needs no manual setup: keep the template-generated wwwroot/css/app-input.css and app.css, add a Taskfile `css` task (npm --no-save tailwindcss @tailwindcss/cli + typography, npx tailwindcss -i ... -o ... --minify), fix the @source lines for a host + .Client two-project layout, gitignore node_modules, then apply the repo component-layout and render-mode standards and verify with scripts/check_tailwind_setup.py. Use when the user asks to scaffold, bootstrap, create, or set up a new BlazorBlueprint project or template app, add or repair the Tailwind build in a BB project, or make a fresh BB scaffold match this repo’s conventions.'
---

# Scaffold a BlazorBlueprint project

Create a Blazor Web App from the official template (BlazorBlueprint by default), then land the Tailwind
build so the next scaffold is styled without manual steps. Finish by applying
this repo's component-layout and render-mode standards.

Run the steps in order. Each step ends with a verification command - do not
continue on a red step.

## Repo map

| Path | Role |
|---|---|
| `Taskfile.yml` | `css` task owns the Tailwind build; `build`, `test`, `lint` are the .NET gates |
| `src/Blazor/wwwroot/css/app-input.css` | Tailwind v4 source: `@source`, `@theme`, `@custom-variant`, `@plugin`, `@utility` |
| `src/Blazor/wwwroot/css/app.css` | Compiled, minified output - committed, linked last in `App.razor` |
| `<plugin>/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py` | Runs every checklist item (PASS/FAIL/WARN/TODO) |
| `<plugin>/skills/blazorblueprint-project-setup/references/setup-checklist.json` | The checklist itself: every aspect this skill touches, with machine checks |
| `<plugin>/skills/blazor-component-layout/SKILL.md` | Enforced `Features/` folder standard |
| `<plugin>/skills/blazor-render-modes/SKILL.md` | Render-mode decision playbook and page map |

## Step 0 - Establish the repo manifest

Repo-specific facts live in `.blazor/manifest.json`, never in the skills. Before
scaffolding, generate it from the plugin template:

```sh
python <plugin>/skills/blazorblueprint-project-setup/scripts/init_manifest.py --root .
```

It autodetects the host/client projects, Tailwind input/output, Taskfile gates,
marker attributes, feature roots, and the page map, and writes
`.blazor/manifest.json`. Review it and fill the blanks: set
`componentLibrary.name` (`blazorblueprint` by default, or `mudblazor`,
`fluentui`, `radzen`, `generic`), add any gate the repo owns, and point
`render_modes.page_map` at the page map. The generated file belongs to the
repo - edit it freely; `init_manifest.py --force` regenerates from detection.

- `BLAZOR_MANIFEST` env var or `--manifest PATH` overrides discovery.
- When the manifest disagrees with detection, the manifest wins and stale
  entries are reported as warnings.
- No manifest at all is allowed: the scripts fall back to autodetection and
  skip manifest-only checks instead of failing.

## Grounding - component library docs

Before writing BB component markup, read the official docs, not memory:
`https://blazorblueprintui.com/llms/index.txt` resolves to `setup.txt` (full tag
list, `bb:` prefix, v3->v4 migration), `patterns.txt`, `services.txt`
(IPortalService, ToastService, DialogService, ThemeService, ...), `icons.txt`,
plus per-item files `components/<name>.txt`, `primitives/<name>.txt`, and
`blueprints/<category>.txt`. If a BlazorBlueprint MCP server is configured
(`.mcp.json` / `.vscode/mcp.json`), prefer `search_components` / `get_component` /
`get_patterns` / `get_blueprint` over guessing API surface. For other component
libraries (`componentLibrary.name` in the manifest), use that library's docs.

## Step 1 - Scaffold the project

Use the official template. Its options (verify with `dotnet new blazorblueprint --help`):

- `-F net10.0` - only framework; BB v4 requires .NET 10+
- `-R Auto|Server|WebAssembly` - render mode, default `Auto`
- `-I true|false` - include the showcase pages (default true; drop it for production)
- `-s` - skip restore
- `-n <Name>` / `-o <dir>` - project name and output folder

```sh
dotnet new blazorblueprint -n MyApp -R Auto -I false -o ./myapp
```

The template emits a two-project layout:

- `MyApp/` - host: `App.razor`, `Program.cs`, `wwwroot/` (css, images, themes)
- `MyApp.Client/` - `Pages/`, `Shared/`, `Routes.razor`, `_Imports.razor`

Verify: `dotnet build myapp/MyApp.csproj`.

## Step 2 - Wire the Tailwind build (the part the template leaves out)

The template ships `wwwroot/css/app-input.css` and `app.css` but no task that
regenerates the output. Add the `css` task to the project's `Taskfile.yml`:

```yaml
css:
  desc: Rebuild the Tailwind utilities in app.css from app-input.css
  dir: src/Blazor
  cmds:
    - npm install --no-save tailwindcss @tailwindcss/cli @tailwindcss/typography
    - npx tailwindcss -i wwwroot/css/app-input.css -o wwwroot/css/app.css --minify
```

Adjust `dir:` to the host project folder. Then:

1. Add `node_modules/` to `.gitignore` (the install is `--no-save`).
2. Keep `app.css` committed: CI and Docker builds never run Node.
3. Fix `@source` for the two-project layout. The template's defaults point at
   `../../Pages`, `../../Shared`, `../index.html` - wrong for a host that owns
   no pages. Set them relative to `app-input.css`:

```css
@source "../../../MyApp.Client/Pages";
@source "../../../MyApp.Client/Shared";
@source "../../../MyApp.Client/*.razor";
@source "../../App.razor";
```

Add one line per folder that contains Tailwind classes. Never point `@source`
at the BlazorBlueprint package.

1. Run `task css`, then confirm the output changed: `git status` must show
   `app.css` modified when markup changed.

Why this build exists at all: BB components are pre-styled with `bb:`-prefixed
utilities, but the app's own markup uses unprefixed utilities (`flex`,
`text-muted-foreground`, `sm:grid-cols-3`) that only a local Tailwind run
generates. Full detail: [references/tailwind-integration.md](references/tailwind-integration.md).

Verify with the checklist (it groups the Tailwind items as TW-01 to TW-16):

```sh
python <plugin>/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py --level quick --format md
```

Expect `VERDICT: GREEN`. Any `FAIL` line names the item and the missing
integration point. See [references/setup-checklist.md](references/setup-checklist.md)
for the full item inventory, levels, and how to add an item.

## Step 3 - Apply the component-layout standard

The template uses `Pages/` and `Shared/`; this repo requires feature-first
folders. Follow `<plugin>/skills/blazor-component-layout/SKILL.md`, then run
`python <plugin>/skills/blazor-component-layout/scripts/check_component_layout.py --root .` until it passes.

Summary of the target shape:

- `Features/Index.razor` is `/`; `Features/<Feature>/Index.razor` is the
  feature landing route; sibling routable pages sit beside it.
- Feature-scoped components go in `Features/<Feature>/Components/`.
- Visibility is top-down only: promote shared components to the nearest common
  ancestor, never cross-import from a sibling.
- No `Pages/` folder.

## Step 4 - Choose render modes

Follow `<plugin>/skills/blazor-render-modes/SKILL.md`. Keep the template's single
global mode (`InteractiveAuto`, `InteractiveServer`, or `InteractiveWebAssembly`)
and add per-page exceptions only with a reason. After any change run:

```sh
python <plugin>/skills/blazor-render-modes/scripts/check_render_modes.py
python <plugin>/skills/blazor-render-modes/scripts/page_map.py --tree
```

These are illustrations, not gates. The gates are `task build` (analyzers
RBM001-RBM004) and `task test` (architecture tests).

## Step 5 - Final verification

```sh
task build
task test
python <plugin>/skills/blazorblueprint-project-setup/scripts/check_setup_checklist.py --level gates
```

The checklist covers all five steps in one report: SC (scaffold), TW
(Tailwind), CL (component layout), RM (render modes), VF (verification gates).

## Pitfalls

- **Re-running `task css` after moving razor folders is mandatory** - stale
  `@source` lines silently purge utilities; the page renders unstyled, no error.
- **A running dev server locks `bin/Debug`** - use `CONFIG=Release` for build
  and test while `task run` is open.
- **Taskfile `sources:` must be plain-string globs** - go-task 3.54 silently
  yields an empty source set for `- path:` object entries, so the build never
  rebuilds.
- **Do not hardcode theme colors in components** - use the CSS variables
  (`bg-background`, `text-primary`) mapped in `@theme`.
