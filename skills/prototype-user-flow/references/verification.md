# Prototype Conventions and Sweep Contract

Cross-cutting rules distilled from real prototype review rounds. They apply to
any repository using this skill; the repo owns the concrete files and commands
(`tools/sweep-variants.mjs`, `assets/proto-*.css`, and so on), while the rules
below define what "done" means.

## Preference axes are variants too

A screen-state variant (`populated`, `empty`, `error`) models data. A
**preference axis** models a user setting that changes rendering across many
screens: row density (`rich` / `medium` / `lean`), text size, contrast, theme.

- Give the axis named variants (`density-rich`, `density-medium`, `density-lean`)
  on **every** screen that renders the affected surface, so each value stays
  deep-linkable and visible in the variant HUD.
- Define the accepted values, defaults, and labels in one shared place.
- Resolve density/axis in one fixed order everywhere:
  URL override (`?density=`) or axis variant (`density-*`) -> saved preference
  -> default. Never let a page fall back straight to the default when a
  preference is stored.
- The sweep derives the axis screens from the manifest (for example, screens
  that declare both `density-rich` and `density-lean`), opens each screen under
  the saved `rich` and `lean` preferences without a URL override, and fails when
  the rendered HTML is identical or the rich text is not longer than lean.
  A new screen can therefore never silently miss the convention.

## Scope switches swap every page, not only lists

When a prototype has a global scope selector (lifeline, workspace, tenant,
role), switching it must swap the fixture set on **every reachable page**,
including detail pages, breadcrumbs, and empty states - a list page that swaps
while its detail page keeps the shared fixture is the common miss. Test the
switch on both a list and a detail route.

## Mobile emulation is not a viewport width

The VS Code integrated browser's mobile emulation can report a mobile user agent
and touch points while `(pointer: fine)` still matches. A phone shell gated on
`(pointer: coarse)` therefore renders the desktop layout.

- Derive one class from the user agent (for example `html.is-mobile`) in the
  shared script and gate the desktop shell on `html:not(.is-mobile)`. Cap the
  phone shell width (for example 480 px) so an emulated tablet viewport does not
  stretch it.
- Run the sweep in three passes: desktop width, phone width, and a **mobile-UA
  pass** (mobile user agent, fine pointer, wide viewport). The mobile-UA pass
  asserts the phone shell class, a shell no wider than the cap, and no
  horizontal overflow.
- The desktop "no window scrollbar beside the shell" check is desktop-only; the
  phone layout intentionally scrolls the window.

## The variant HUD and annotations

Prototype-only chrome must never leak into the prototype content.

- Every page loads the variant HUD: a floating button (draggable, snapped to
  the left or right edge, position persisted) that opens a scrollable bottom
  sheet listing the current page's screens and variants with the current one
  highlighted.
- The HUD reads the generated `map.json`; never maintain a second hand-written
  variant list. A manifest edit without regenerating the map silently leaves
  the HUD stale.
- Author prototype notes in a `.anno` block. The HUD moves that block into the
  bottom sheet, so no annotation is visible in page flow.
- The sweep fails a variant when the HUD toggle is missing or a `.anno` element
  is laid out outside the HUD sheet.

## Fixtures: clone per variant and keep them honest

- Derive a variant from another by cloning its mutable arrays and nested
  objects (`actions`, `history`, `quote`, ...). Shared references let one
  variant's interaction mutate another variant's data.
- Key fixtures by `<screen>-<variant>`; a variant that only changes an axis
  (`density-rich`) reuses the base fixture and varies the renderer.
- Cross-check every fixture against the contract the page claims: counts,
  flags, and status labels must agree with the flow narrative.

## Touch-first controls

A native checkbox or radio rendered at default size is not a touch target.
Use a full-width option card that wraps a visually hidden native input (keeping
semantics and keyboard support), with a custom switch or radio dot, a selected
border/tint, and a `:focus-visible` ring. A forced or locked state disables the
input and says why in the label.

## Serving: one listener, printed urls, stop task

`serve` and `stop` run `tools/serve.mjs` (copy the skill's `assets/serve.mjs`;
the repo owns that file and the tasks in `assets/taskfile-proto.yml`). The
helper is the contract, not a convenience:

- **One listener per port.** Before serving, stop every `python -m http.server`
  already listening on the port and wait for the port to free. Windows binds
  `http.server` with `SO_REUSEADDR`, so a stale server from an earlier session
  (another checkout, an evidence folder, a dead terminal) keeps its bind and
  joins the new server; requests then reach whichever socket wins, surfacing as
  `Empty reply from server` or, worse, a green run against another checkout's
  pages. A listener that is not a python http.server is reported and left
  running, and the task exits 1.
- **Copy-paste urls, loopback by default.** The default bind is `127.0.0.1`.
  `BIND=0.0.0.0` opts into LAN access and prints one `Phone/tablet` url per
  physical adapter (virtual adapters such as Hyper-V, WSL, VPN and Tailscale are
  skipped); a loopback-only run prints the local url and names the
  `BIND=0.0.0.0` opt-in instead of pretending a phone can reach it. Exposing the
  server serves an unauthenticated prototype to the whole network, so keep the
  loopback default and expose only while testing from a device.
- **Windows-only toast.** On Windows the helper raises a best-effort Windows
  toast carrying the url; a notification bridge such as KDE Connect can forward
  it to a phone. Toast failure is reported and never blocks serving. On macOS
  and Linux no toast code runs.
- **`stop` is required.** `stop` stops the same listener set from any terminal,
  is idempotent (`Port N is free.` or `No http.server is listening on port N.`,
  exit 0), and applies the same non-`http.server` guard.

## Variant sweep contract

The repository supplies the sweep runner (`tools/sweep-variants.mjs`); it is
the gate run before calling a change done. At minimum it asserts, per manifest
variant:

- no page errors or console errors; the screen host is not empty;
- no unresolved icon reference, no literal `undefined` / `NaN`;
- no `[hidden]` element still laid out, and no static id the page declares
  disappearing at runtime (a duplicated id silently drops a region);
- no horizontal overflow; on desktop, no window scrollbar beside the shell's
  own single scroll container;
- no colour literal inside an inline `style="..."` (it bypasses the token
  layer, so a theme change misses it);
- the HUD toggle exists and no annotation sits in page flow (see above);
- the mobile-UA pass keeps the phone shell (see above).

In addition, it walks list pagers (page-size change, page buttons, disabled
arrows), loads a saved preference and asserts both the `<html>` attribute and
its visible effect, and runs the preference-axis parity check above.

A passing sweep is necessary, not sufficient: page scripts render plausible
markup even when the wrong fixture, stale map, or wrong layout is shown. Verify
the real interaction you changed in a browser as well.

## Artifact capture

Generated artifacts (`map.json`, `index.html`, `.rendered/`, review images) are
derived and never hand-edited. Order after a manifest change: mutate ->
`validate` -> regenerate the map and hub -> `map:check`. A drift check needs a
capture stamp; when `capture` has never run, `artifacts:check` fails by design
until the first capture establishes the baseline.
