#!/usr/bin/env python3
"""Check that Blazor render-mode declarations and server wiring agree.

Scans this repository for the global mode (App.razor Routes/HeadOutlet),
per-page/per-component @rendermode usage, and the server Program.cs
AddInteractive* wiring, then reports inconsistencies.

Usage:
    python .github/skills/blazor-render-modes/scripts/check_render_modes.py [--root PATH]

ILLUSTRATION ONLY. This script cross-checks the wiring for READING, prints
what it found, and always exits 0 - it is not a gate. The gate is `task
build` (render-mode Roslyn analyzer, RBM001-RBM004) plus `task test`
(architecture tests). See SKILL.md's Validate workflow.
"""

from __future__ import annotations

import argparse
import re
from pathlib import Path

MODES = ("InteractiveServer", "InteractiveWebAssembly", "InteractiveAuto")
MODES_NEEDING_SERVER = {"InteractiveServer", "InteractiveAuto"}
MODES_NEEDING_WASM = {"InteractiveWebAssembly", "InteractiveAuto"}
STATIC_USING = "@using static Microsoft.AspNetCore.Components.Web.RenderMode"

TAG_RE = re.compile(r"<(Routes|HeadOutlet)\b[^>]*?>", re.DOTALL)
RENDERMODE_ATTR_RE = re.compile(r'@rendermode\s*=\s*"([^"]*)"')
RENDERMODE_DIRECTIVE_RE = re.compile(r"^\s*@rendermode\s+(\S+)", re.MULTILINE)
EXCLUDE_RE = re.compile(r"@attribute\s*\[ExcludeFromInteractiveRouting\]")


def modes_in(text: str) -> list[str]:
    return [m for m in MODES if m in text]


def find_file(root: Path, pattern: str, must_contain: str | None = None) -> Path | None:
    for path in sorted(root.glob(pattern)):
        if must_contain is None or must_contain in path.read_text(encoding="utf-8"):
            return path
    return None


def imports_cover_static_using(razor_file: Path, repo_root: Path) -> bool:
    """True if any _Imports.razor in the file's directory chain has the static using."""
    directory = razor_file.parent
    while True:
        imports = directory / "_Imports.razor"
        if imports.is_file() and STATIC_USING in imports.read_text(encoding="utf-8"):
            return True
        if directory == repo_root or directory.parent == directory:
            return False
        directory = directory.parent


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path.cwd(),
        help="Repository root (default: current directory)",
    )
    args = parser.parse_args()
    root: Path = args.root.resolve()

    errors: list[str] = []
    warnings: list[str] = []
    oks: list[str] = []

    app_razor = find_file(root, "src/**/App.razor", "<Routes")
    if app_razor is None:
        print(f"[note] No App.razor containing '<Routes' under {root}/src - nothing to draw")
        return 0

    app_text = app_razor.read_text(encoding="utf-8")

    # Global mode: parse Routes/HeadOutlet @rendermode attribute values
    attr_values: dict[str, str] = {}
    for match in TAG_RE.finditer(app_text):
        attr = RENDERMODE_ATTR_RE.search(match.group(0))
        if attr:
            attr_values[match.group(1)] = attr.group(1)

    routes_value = attr_values.get("Routes", "")
    head_value = attr_values.get("HeadOutlet", "")
    routes_modes = modes_in(routes_value)
    head_modes = modes_in(head_value)
    dynamic = routes_value.startswith("@")

    if dynamic:
        dynamic_modes = modes_in(app_text)
        if "AcceptsInteractiveRouting" in app_text:
            oks.append(
                "Dynamic PageRenderMode pattern on <Routes>/<HeadOutlet>"
                + (f" (default mode: {', '.join(dynamic_modes)})" if dynamic_modes else "")
            )
        else:
            warnings.append(
                "<Routes> uses a computed @rendermode but App.razor has no "
                "AcceptsInteractiveRouting logic - verify the pattern is intentional"
            )
        effective_modes = dynamic_modes
    elif routes_modes:
        oks.append(f"Global mode on <Routes>: {', '.join(routes_modes)}")
        effective_modes = routes_modes
    else:
        warnings.append(
            "No @rendermode on <Routes> in App.razor: app renders static SSR "
            "(fine if intentional)"
        )
        effective_modes = []

    # HeadOutlet parity (only meaningful for fixed modes)
    if routes_modes and not head_modes:
        warnings.append(
            "<HeadOutlet> has no @rendermode while <Routes> does: page titles/head "
            f'content stop updating after hydration. Mirror it: <HeadOutlet @rendermode="{routes_modes[0]}" />'
        )
    elif routes_modes and head_modes and routes_modes != head_modes:
        warnings.append(
            f"<HeadOutlet> mode {head_modes} differs from <Routes> {routes_modes}: keep them identical"
        )

    # Per-page / per-component usage
    page_modes: set[str] = set()
    short_form_files: list[Path] = []
    directive_files: list[Path] = []
    excluded_pages: list[Path] = []
    for razor in sorted(root.glob("src/**/*.razor")):
        if razor == app_razor:
            continue
        text = razor.read_text(encoding="utf-8")
        attr_values = [m.group(1) for m in RENDERMODE_ATTR_RE.finditer(text)]
        directive_values = [m.group(1) for m in RENDERMODE_DIRECTIVE_RE.finditer(text)]
        for value in attr_values + directive_values:
            page_modes.update(modes_in(value))
            if value in MODES:
                short_form_files.append(razor)
        if directive_values:
            directive_files.append(razor)
        if EXCLUDE_RE.search(text):
            excluded_pages.append(razor)

    if page_modes:
        oks.append(
            "Per-page/component @rendermode usage: "
            + ", ".join(sorted(page_modes))
            + f" ({len(set(short_form_files))} file(s)"
            + (f", {len(directive_files)} page-level directive(s)" if directive_files else "")
            + ")"
        )
        if effective_modes:
            warnings.append(
                "Per-page/component @rendermode is inert under the global mode on "
                "<Routes> (pages inherit the Router's mode; empirically verified). "
                "Use the ExcludeFromInteractiveRouting pattern for static pages, or "
                "remove the global mode to adopt per-page interactivity"
            )
    if excluded_pages:
        oks.append(
            "[ExcludeFromInteractiveRouting] pages: "
            + ", ".join(str(p.relative_to(root)) for p in excluded_pages)
        )

    # Short syntax needs the static RenderMode using
    flagged: set[Path] = set()
    for razor in short_form_files:
        if razor in flagged or imports_cover_static_using(razor, root):
            continue
        flagged.add(razor)
        warnings.append(
            f"{razor.relative_to(root)} uses bare '@rendermode <Mode>' syntax but no "
            f"_Imports.razor in its directory chain defines '{STATIC_USING}'"
        )

    # Server wiring
    program = find_file(root, "src/**/Program.cs", "MapRazorComponents")
    if program is None:
        errors.append(
            "No server Program.cs containing MapRazorComponents found under src/"
        )
        wiring: dict[str, dict[str, bool]] = {}
    else:
        ptext = program.read_text(encoding="utf-8")
        wiring = {
            "server": {
                "svc": bool(re.search(r"AddInteractiveServerComponents\s*\(", ptext)),
                "map": bool(re.search(r"AddInteractiveServerRenderMode\s*\(", ptext)),
            },
            "wasm": {
                "svc": bool(re.search(r"AddInteractiveWebAssemblyComponents\s*\(", ptext)),
                "map": bool(re.search(r"AddInteractiveWebAssemblyRenderMode\s*\(", ptext)),
            },
        }
        oks.append(f"Server wiring found in {program.relative_to(root)}")
        if not re.search(r"AddAdditionalAssemblies\s*\(", ptext) and any(
            root.glob("src/**/*.Client/**/*.razor")
        ):
            errors.append(
                f"{program.relative_to(root)} lacks AddAdditionalAssemblies(...) but "
                "Blazor.Client has .razor files - the router won't discover the pages"
            )

    used = set(effective_modes) | page_modes | set(head_modes)
    needed_server = bool(used & MODES_NEEDING_SERVER)
    needed_wasm = bool(used & MODES_NEEDING_WASM)
    if dynamic and "AcceptsInteractiveRouting" in app_text:
        needed_server = needed_server or wiring.get("server", {}).get("svc", False)
        needed_wasm = needed_wasm or wiring.get("wasm", {}).get("svc", False)

    labels = {"server": "Interactive Server", "wasm": "Interactive WebAssembly"}
    if program is not None:
        for key, needed in (("server", needed_server), ("wasm", needed_wasm)):
            pair = wiring.get(key, {})
            if pair.get("svc") != pair.get("map"):
                missing = (
                    "AddInteractive*RenderMode mapping call"
                    if pair.get("svc")
                    else "AddInteractive*Components service registration"
                )
                errors.append(
                    f"{labels[key]} wiring is half-present in {program.relative_to(root)} "
                    f"(missing the {missing})"
                )
            elif needed and not pair.get("svc"):
                errors.append(
                    f"{labels[key]} mode is used (App.razor or pages) but "
                    f"{program.relative_to(root)} lacks its service + mapping pair"
                )
            elif not needed and pair.get("svc"):
                warnings.append(
                    f"Mode-reduction cleanup: {labels[key]} wiring is unused - remove "
                    "its AddInteractive*Components and AddInteractive*RenderMode calls"
                )
            elif needed:
                oks.append(f"{labels[key]} wiring present and required")

    # Illustration only: report what was found and always exit 0. The gate is
    # the Roslyn analyzer (task build) plus the architecture tests (task test).
    for message in oks:
        print(f"[ok]    {message}")
    for message in warnings:
        print(f"[warn]  {message}")
    for message in errors:
        print(f"[note]  {message}")

    print(
        f"\nDone: {len(errors)} inconsistency note(s), "
        f"{len(warnings)} warning(s) - for reading only, not a gate"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
