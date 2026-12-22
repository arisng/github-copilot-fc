# Tailwind build integration

Why a BlazorBlueprint project carries its own Tailwind build, and every place
that build has to be wired.

## Why the build exists

BlazorBlueprint's `blazorblueprint.css` is a **prebuilt** Tailwind stylesheet
and every utility it emits is prefixed `bb:`, so the library needs no Tailwind
setup of its own. The build in the app exists for the app's **own** markup:
unprefixed utilities such as `flex`, `text-muted-foreground`, `sm:grid-cols-3`
or `rounded-lg` are generated only by a local Tailwind run. The template ships
`wwwroot/css/app-input.css` (source) and `wwwroot/css/app.css` (compiled), but no
task that regenerates the latter.

Tailwind v4 is CSS-first: there is no `tailwind.config.js` and no
`package.json`. Configuration lives in `app-input.css` (`@import 'tailwindcss'`,
`@source`, `@theme`, `@custom-variant`, `@plugin`, `@utility`).

## Integration points

| # | Point | Required | Purpose |
|---|---|---|---|
| 1 | `src/.../wwwroot/css/app-input.css` | yes | The source. `@source` lines decide which razor folders get scanned. |
| 2 | `src/.../wwwroot/css/app.css` | yes | Compiled output, linked from `App.razor`. Commit it so the .NET build needs no Node. |
| 3 | `<link href="css/app.css">` last in `App.razor` | yes | The app stylesheet must load after theme + `blazorblueprint.css` so its utilities win on conflicts. |
| 4 | Taskfile `css` task | yes | `npm install --no-save tailwindcss @tailwindcss/cli @tailwindcss/typography` then `npx tailwindcss -i ... -o ... --minify`, with `dir: src/Blazor`. |
| 5 | `.gitignore` for `node_modules/` | yes | The CLI install is throwaway (`--no-save`), never commit it. |
| 6 | `task css` in the dev loop | manual | The build is not part of `task build`/`task watch`; run it after markup or `@source` changes. |
| 7 | CI check | optional | Add `python .../check_tailwind_setup.py` to fail when `app.css` is stale. Needs Node in the runner if you also rebuild. |
| 8 | pre-commit hook | optional | Run the same checker when `app-input.css` or a scanned `.razor` file is staged. |

## The `@source` trap

`@source` is the content scan. If a razor folder is moved or renamed and the
lines are not updated, the utilities used only there are **silently purged**
from `app.css` - the page still renders, just unstyled. The checker resolves
each `@source` target and fails when it does not exist.

Rules for `@source`:

- One line per folder holding Tailwind classes, written relative to
  `app-input.css`.
- In a two-project layout (`Host` + `Host.Client`), list the client project's
  folders (`../../../Host.Client/Features`, `.../Layout`, `.../*.razor`) as
  well as the host's own (`../../Features`, `../../Layout`, `../../App.razor`).
- Never add an `@source` pointing at the BlazorBlueprint package.

## Windows / Task quirks

- Task runs `cmds` through `sh`; `npm`/`npx` work but shell builtins differ.
- Taskfile `sources:` must stay plain-string globs (go-task 3.54 silently
  yields an empty source set for `- path:` object entries).
- Keep `app.css` committed: a CI or Docker build that never runs Node still
  gets a working stylesheet.
