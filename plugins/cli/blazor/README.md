# blazor

A Copilot plugin for Blazor Web Apps that stays repo-agnostic. It learns a repository's layout from a generated `.blazor/manifest.json` instead of assuming one, then scaffolds, styles, organizes, and audits the project: the Tailwind build lands as a `task css` task, components follow the feature-first layout, and render-mode changes are checked against the page tree. BlazorBlueprint is the default component library; MudBlazor, Fluent UI, Radzen, or a generic Blazor app are opt-in through the manifest.

## Installation

Marketplace flow (the supported channel):

```bash
/plugin marketplace add arisng/codef-blazor
/plugin install blazor@codef-blazor
```

Equivalent from a shell:

```bash
copilot plugin marketplace add arisng/codef-blazor
copilot plugin install blazor@codef-blazor
```

Local development alternative (not for distribution - direct installs are deprecated and are copied into `~/.copilot/installed-plugins/_direct/`, so reinstall after every edit):

```bash
copilot plugin install ./plugins/blazor
```

## Quick start

1. Install the plugin and open a new Copilot session in your Blazor project.
2. In the target repo, ask: `Initialize the Blazor manifest, then scaffold a BlazorBlueprint project called Orders with InteractiveAuto render mode`.
3. The setup skill writes `.blazor/manifest.json` from the plugin template, creates the app, adds the Tailwind `css` task, fixes `@source`, and ends with a GREEN checklist report.

## How it works

Four skills load into the session:

- `blazorblueprint-project-setup` generates the repo manifest (`init_manifest.py`), runs the end-to-end scaffold, and validates it with a 41-item checklist (`check_setup_checklist.py`, text/markdown/JSON output). Checks that depend on a gate the manifest does not declare are skipped, not failed.
- `blazor-component-layout` enforces the feature-first `Features/` folder standard, bundling the layout checker and the standards document.
- `blazor-render-modes` picks and audits render modes and maps the page tree, bundling the render-mode checker and page map scripts.
- `blazor-skill-router` routes a Blazor task to the right skill and chains them for multi-step work.

No hooks and no MCP servers, so nothing runs local code or needs trust. The scripts are plain Python (no third-party dependencies) and run against the project in the current directory. Repo-specific facts come from `.blazor/manifest.json` (template: `templates/blazorblueprint.manifest.json`); without one, the scripts fall back to autodetection.

## Components

| Skill | Description |
| ----- | ----------- |
| `blazorblueprint-project-setup` | Scaffold a BB Blazor Web App, wire the Tailwind build, apply layout and render-mode standards, verify with the checklist |
| `blazor-component-layout` | Place, move, split, or promote `.razor` components under the `Features/` tree; includes the LAYOUT00x gate |
| `blazor-render-modes` | Choose, switch, or audit render modes; print the page tree and user journeys; check server/client wiring |
| `blazor-skill-router` | Route a Blazor task to the best skill or skill chain |

## License

MIT
