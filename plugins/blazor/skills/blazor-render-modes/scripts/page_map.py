#!/usr/bin/env python3
"""Illustrate every routable page and its effective render mode.

Discovers @page routes under src/, resolves each route's effective render
mode from App.razor (global mode, PageRenderMode path branches, static-SSR
exceptions), reads purposes and curated user journeys from page-map.json,
then prints a diagram:

  (default)  Mermaid flowchart of the whole page tree, every node labeled
             with its route AND effective render mode
  --flow     Mermaid flowchart per curated journey (or a subset by id)
  --tree     ASCII page tree (same data, monochrome form for terminals)
  --init     scaffold the page-map.json skeleton (refuses to overwrite)

This script ILLUSTRATES ONLY. It performs no validation, never sets a
non-zero exit code for drift, and is not a gate. Enforcement is the job of
the analyzer (src/Blazor.Analyzers) and the architecture tests
(tests/Blazor.Tests/Architecture); see SKILL.md's Validate workflow.

Usage:
    python .github/skills/blazor-render-modes/scripts/page_map.py [--root PATH] [--tree]
    python .github/skills/blazor-render-modes/scripts/page_map.py --flow [JOURNEY_ID ...]
    python .github/skills/blazor-render-modes/scripts/page_map.py --init [--force]

Exit codes: 0 always (illustration cannot fail), except --init refusing to
overwrite an existing manifest, and --flow with no journeys curated.
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

MODES = ("InteractiveServer", "InteractiveWebAssembly", "InteractiveAuto")

PAGE_ROUTE_RE = re.compile(r'^\s*@page\s+"([^"]+)"', re.MULTILINE)
DIRECTIVE_LINE_RE = re.compile(r"^\s*@rendermode[^\n]*", re.MULTILINE)
EXCLUDE_RE = re.compile(r"@attribute\s*\[ExcludeFromInteractiveRouting\]")
SERVER_PINNED_RE = re.compile(r"@attribute\s*\[ServerPinned\]")
PRERENDER_FALSE_RE = re.compile(r"prerender\s*:\s*false")

TAG_RE = re.compile(r"<Routes\b[^>]*?>", re.DOTALL)
RENDERMODE_ATTR_RE = re.compile(r'@rendermode\s*=\s*"([^"]*)"')
BRANCH_RE = re.compile(
    r'StartsWithSegments\(\s*"([^"]+)"\s*\)\s*\)\s*\{\s*return\s+(\w+)\s*;',
    re.DOTALL,
)
# Delegated pin: if (RenderModePolicy.IsServerPinnedSection(...)) { return Mode; }
POLICY_CALL_RE = re.compile(r"(\w+)\.IsServerPinnedSection\s*\(")
POLICY_RETURN_RE = re.compile(
    r"IsServerPinnedSection\s*\([^)]*\)\s*\)\s*\{\s*return\s+(\w+)\s*;", re.DOTALL
)
# Explicit attribute pin: GetMetadata<ServerPinnedAttribute>() in App.razor.
PINNED_ATTR_RE = re.compile(r"GetMetadata<\s*ServerPinnedAttribute\s*>")
PREFIX_CONST_RE = re.compile(r'const\s+string\s+\w+\s*=\s*"(/[^"]*)"')
FALLBACK_RE = re.compile(r"AcceptsInteractiveRouting\(\)\s*\?\s*(\w+)\s*:\s*null")

SERVER_PRERENDER_OFF_RE = re.compile(
    r"AddInteractiveServerRenderMode\s*\(\s*prerender\s*:\s*false"
)
WASM_PRERENDER_OFF_RE = re.compile(
    r"AddInteractiveWebAssemblyRenderMode\s*\(\s*prerender\s*:\s*false"
)

# Render mode -> Mermaid classDef name, plus the classDef body. Keeps every
# diagram node color-coded by mode at a glance.
MODE_CLASSES = {
    "InteractiveServer": "server",
    "InteractiveWebAssembly": "wasm",
    "InteractiveAuto": "auto",
    "Static SSR": "static",
}
MODE_STYLE_BODIES = {
    "server": "classDef server fill:#1e3a5f,stroke:#4a9eff,color:#fff",
    "wasm": "classDef wasm fill:#3a2f5f,stroke:#a78bfa,color:#fff",
    "auto": "classDef auto fill:#1f4436,stroke:#4ade80,color:#fff",
    "static": "classDef static fill:#3f3f46,stroke:#a1a1aa,color:#fff",
}


class Page:
    def __init__(self, file: Path, routes: list[str], text: str) -> None:
        self.file = file
        self.routes = routes
        self.excluded = bool(EXCLUDE_RE.search(text))
        self.server_pinned = bool(SERVER_PINNED_RE.search(text))
        directive = DIRECTIVE_LINE_RE.search(text)
        self.directive_line = directive.group(0) if directive else None
        self.directive_mode = (
            next((m for m in MODES if m in directive.group(0)), None)
            if directive
            else None
        )
        self.directive_prerender_off = (
            bool(PRERENDER_FALSE_RE.search(directive.group(0))) if directive else False
        )


class Policy:
    """Effective-mode policy parsed from App.razor."""

    def __init__(self) -> None:
        self.dynamic = False
        self.global_mode: str | None = None
        self.branches: list[tuple[str, str]] = []
        self.fallback_mode: str | None = None
        self.policy_class: str | None = None
        self.attribute_pin = False
        self.unparsed_branch = False


class Wiring:
    def __init__(self) -> None:
        self.server_prerender_off = False
        self.wasm_prerender_off = False


def find_file(root: Path, pattern: str, must_contain: str | None = None) -> Path | None:
    for path in sorted(root.glob(pattern)):
        if must_contain is None or must_contain in path.read_text(encoding="utf-8"):
            return path
    return None


def segment_match(route: str, prefix: str) -> bool:
    return route == prefix or route.startswith(prefix.rstrip("/") + "/")


def parse_policy(app_text: str, root: Path) -> Policy:
    policy = Policy()
    match = TAG_RE.search(app_text)
    if match is None:
        return policy
    attr = RENDERMODE_ATTR_RE.search(match.group(0))
    if attr is None:
        return policy  # no @rendermode on <Routes>: whole app is static SSR
    value = attr.group(1)
    if value.startswith("@"):
        policy.dynamic = True
        for branch in BRANCH_RE.finditer(app_text):
            policy.branches.append((branch.group(1), branch.group(2)))
        if not policy.branches:
            # Delegated pin (e.g. RenderModePolicy.IsServerPinnedSection):
            # mode comes from the return at the call site, prefixes from the
            # policy class's path constants.
            call = POLICY_CALL_RE.search(app_text)
            ret = POLICY_RETURN_RE.search(app_text)
            if call and ret:
                policy.policy_class = call.group(1)
                cs = find_file(root, f"src/**/{call.group(1)}.cs")
                if cs:
                    prefixes = PREFIX_CONST_RE.findall(
                        cs.read_text(encoding="utf-8")
                    )
                    policy.branches = [(p, ret.group(1)) for p in prefixes]
        if not policy.branches:
            # Explicit pin: GetMetadata<ServerPinnedAttribute>() in App.razor;
            # pinned pages are resolved per page via their @attribute.
            policy.attribute_pin = bool(PINNED_ATTR_RE.search(app_text))
        if not policy.branches and not policy.attribute_pin and (
            "StartsWithSegments" in app_text or "if (" in app_text
        ):
            # Conditional render logic neither pattern decoded: the tree
            # would silently mislabel routes, so always surface this.
            policy.unparsed_branch = True
        fallback = FALLBACK_RE.search(app_text)
        if fallback:
            policy.fallback_mode = fallback.group(1)
    else:
        policy.global_mode = next((m for m in MODES if m in value), None)
    return policy


def parse_wiring(root: Path) -> Wiring:
    wiring = Wiring()
    program = find_file(root, "src/**/Program.cs", "MapRazorComponents")
    if program:
        text = program.read_text(encoding="utf-8")
        wiring.server_prerender_off = bool(SERVER_PRERENDER_OFF_RE.search(text))
        wiring.wasm_prerender_off = bool(WASM_PRERENDER_OFF_RE.search(text))
    return wiring


def discover_pages(root: Path, app_razor: Path | None) -> list[Page]:
    pages: list[Page] = []
    for razor in sorted(root.glob("src/**/*.razor")):
        if razor == app_razor:
            continue
        text = razor.read_text(encoding="utf-8")
        routes = PAGE_ROUTE_RE.findall(text)
        if routes:
            pages.append(Page(razor, routes, text))
    return pages


def effective_mode(route: str, page: Page, policy: Policy) -> tuple[str, str]:
    """Return (mode label, how the mode was determined)."""
    if page.excluded:
        return "Static SSR", "ExcludeFromInteractiveRouting"
    if policy.dynamic:
        if page.directive_mode:
            return (
                policy.fallback_mode or "Static SSR",
                "global (page directive inert)",
            )
        for prefix, mode in policy.branches:
            if segment_match(route, prefix):
                via = f"branch {prefix}"
                if policy.policy_class:
                    via += f" ({policy.policy_class})"
                return mode, via
        if page.server_pinned:
            # Attribute pin on a page the path branch does not cover; the
            # App.razor endpoint-metadata check forces InteractiveServer.
            return "InteractiveServer", "ServerPinned attribute"
        if policy.fallback_mode:
            return policy.fallback_mode, "fallback"
        return "Static SSR", "fallback null (static)"
    if policy.global_mode:
        if page.directive_mode:
            return policy.global_mode, "global (page directive inert)"
        return policy.global_mode, "global"
    if page.directive_mode:
        return page.directive_mode, "page directive"
    return "Static SSR", "no global mode"


def prerender_label(
    mode: str, page: Page, wiring: Wiring, route: str
) -> str:
    if mode == "Static SSR":
        return "n/a"
    if page.directive_prerender_off:
        return "off (page)"
    if mode == "InteractiveServer" and wiring.server_prerender_off:
        return "off (wiring)"
    if mode == "InteractiveWebAssembly" and wiring.wasm_prerender_off:
        return "off (wiring)"
    if mode == "InteractiveAuto" and (
        wiring.server_prerender_off or wiring.wasm_prerender_off
    ):
        return "off (wiring)"
    return "on"


def load_manifest(path: Path) -> dict | None:
    if not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def manifest_purpose(manifest: dict | None, route: str) -> tuple[str, str]:
    """Return (purpose, audience): page entry wins over longest section prefix."""
    if not manifest:
        return "", ""
    page_entry = manifest.get("pages", {}).get(route)
    if page_entry:
        return page_entry.get("purpose", ""), page_entry.get("audience", "")
    best: dict | None = None
    best_len = -1
    for prefix, entry in manifest.get("sections", {}).items():
        if segment_match(route, prefix) and len(prefix) > best_len:
            best, best_len = entry, len(prefix)
    if best:
        return best.get("purpose", ""), best.get("audience", "")
    return "", ""


def describe_policy(policy: Policy) -> str:
    if policy.dynamic:
        desc = "dynamic PageRenderMode (branches: "
        desc += (
            ", ".join(f"{p} -> {m}" for p, m in policy.branches)
            if policy.branches
            else (
                "attribute pin via [ServerPinned]"
                if policy.attribute_pin
                else "none decoded"
            )
        )
        if policy.policy_class:
            desc += f"; pins from {policy.policy_class}.cs"
        desc += f"; fallback: {policy.fallback_mode or 'static SSR'})"
        return desc
    if policy.global_mode:
        return f"global {policy.global_mode}"
    return "static SSR (no @rendermode on <Routes>)"


def mode_class(mode: str) -> str:
    """Mermaid classDef name for a render mode (falls back to static)."""
    return MODE_CLASSES.get(mode, "static")


def emit_styles(emitted: set[str]) -> None:
    """Emit classDef bodies for the classes actually used in the diagram."""
    for cls in sorted(emitted):
        body = MODE_STYLE_BODIES.get(cls)
        if body:
            print(f"    {body}")


def collect_rows(
    pages: list[Page], policy: Policy, wiring: Wiring, manifest: dict | None
) -> list[tuple[str, Page, str, str, str, str]]:
    """(route, page, mode, via, purpose, audience) for every route, sorted."""
    rows: list[tuple[str, Page, str, str, str, str]] = []
    for page in pages:
        for route in page.routes:
            mode, via = effective_mode(route, page, policy)
            purpose, audience = manifest_purpose(manifest, route)
            rows.append((route, page, mode, via, purpose, audience))
    rows.sort(key=lambda r: r[0])
    return rows


def render_tree(
    rows: list[tuple[str, Page, str, str, str, str]],
    policy: Policy,
    wiring: Wiring,
) -> None:
    print(f"Page tree - effective render mode ({describe_policy(policy)})")
    print()

    # Build the route trie.
    trie: dict = {}
    for route, *_ in rows:
        node = trie
        for segment in [s for s in route.split("/") if s]:
            node = node.setdefault(segment, {})
    multi_files = {r[1].file for r in rows if len(r[1].routes) > 1}
    page_by_route = {r[0]: r for r in rows}

    def print_page(route: str, row, indent: str, connector: str, cont: str) -> None:
        _, page, mode, via, purpose, audience = row
        pre = prerender_label(mode, page, wiring, route)
        star = " *" if page.file in multi_files else ""
        meta = f"[{mode}; prerender: {pre}; via {via}]"
        label = purpose or "(no purpose - update page-map.json)"
        if audience:
            label += f" (for: {audience})"
        print(f"{indent}{connector}{route}{star}  {meta}")
        print(f"{indent}{cont}    {label}")

    def walk(subtree: dict, prefix: str, last_stack: list[bool]) -> None:
        keys = sorted(subtree)
        for i, key in enumerate(keys):
            is_last = i == len(keys) - 1
            route = f"/{prefix}{key}"
            connector = "`-- " if is_last else "|-- "
            indent = "".join("    " if last else "|   " for last in last_stack)
            cont = "    " if is_last else "|   "
            row = page_by_route.get(route)
            if row is not None:
                print_page(route, row, indent, connector, cont)
            else:
                print(f"{indent}{connector}{route}/  (section prefix)")
            walk(subtree[key], f"{prefix}{key}/", last_stack + [is_last])

    root_row = page_by_route.get("/")
    if root_row is not None:
        print_page("/", root_row, "", "", " ")
    walk(trie, "", [])
    if any(r[1].file in multi_files for r in rows):
        print()
        print("* multiple @page routes served by one component file")


def mermaid_node_id(route: str) -> str:
    """Stable, Mermaid-safe node id for a route."""
    cleaned = re.sub(r"[^A-Za-z0-9]", "_", route).strip("_")
    return f"n_{cleaned or 'root'}"


def _emit_node(row, indent: str, emitted: set[str]) -> str:
    route, _page, mode, _via, purpose, _audience = row
    node_id = mermaid_node_id(route)
    label = f"{route}<br/><b>{mode}</b>"
    if purpose:
        label += f"<br/>{purpose}"
    print(f'{indent}{node_id}["{label}"]')
    cls = mode_class(mode)
    print(f"{indent}class {node_id} {cls}")
    emitted.add(cls)
    return node_id


def render_page_map_mermaid(
    rows: list[tuple[str, Page, str, str, str, str]], policy: Policy
) -> None:
    """Whole app as one Mermaid flowchart: every node labeled with its mode."""
    print(f"Page map - effective render mode ({describe_policy(policy)})")
    print()
    print("```mermaid")
    print("flowchart TB")

    # One cluster per first path segment so the tree stays navigable.
    root_rows = [r for r in rows if r[0] == "/"]
    section_rows: dict[str, list] = {}
    for row in rows:
        route = row[0]
        if route == "/":
            continue
        parts = [s for s in route.split("/") if s]
        section_rows.setdefault(f"/{parts[0]}", []).append(row)

    emitted: set[str] = set()
    if root_rows:
        _emit_node(root_rows[0], "    ", emitted)

    for section, srows in sorted(section_rows.items()):
        # Prefix subgraph ids so they never collide with a node id
        # (mermaid_node_id("/admin") == mermaid_node_id("/admin/")).
        sid = f"sg_{mermaid_node_id(section)[2:]}"
        print(f'    subgraph {sid}["{section}/"]')
        print("        direction TB")
        for row in sorted(srows, key=lambda r: r[0]):
            _emit_node(row, "        ", emitted)
        print("    end")

    # Link each page to its section root (or the app root) so navigation
    # edges are explicit; cross-mode edges get a labeled arrow.
    for row in rows:
        route = row[0]
        if route == "/":
            continue
        parts = [s for s in route.split("/") if s]
        if len(parts) == 1:
            parent, child = "/", route
        else:
            parent, child = f"/{parts[0]}", route
        mode_parent = next((r[2] for r in rows if r[0] == parent), None)
        mode_child = row[2]
        pid, cid = mermaid_node_id(parent), mermaid_node_id(child)
        if mode_parent and mode_parent != mode_child:
            print(
                f"    {pid} --> |cross-mode: {mode_parent} -> {mode_child}| {cid}"
            )
        else:
            print(f"    {pid} --> {cid}")

    emit_styles(emitted)
    print("```")


def render_flow(
    manifest: dict | None,
    step_info: dict[str, tuple[str, str]],
    selected: list[str],
) -> None:
    if manifest is None:
        print("[note] No page-map.json manifest - journeys unavailable.")
        print("       Run with --init to scaffold one, then curate journeys.")
        return
    journeys = manifest.get("journeys", [])
    if selected:
        wanted = set(selected)
        journeys = [j for j in journeys if j.get("id") in wanted]
    if not journeys:
        print("[note] No journeys defined in page-map.json")
        return

    for journey in journeys:
        steps = journey.get("steps", [])
        missing = [s for s in steps if s not in step_info]
        print(f"## Journey: {journey.get('title', journey.get('id', '?'))}")
        print()
        if missing:
            print(f"[note] skipped unknown route(s): {', '.join(missing)}")
            print()
            continue
        print("```mermaid")
        print("flowchart LR")
        emitted: set[str] = set()
        for index, route in enumerate(steps):
            mode, purpose = step_info[route]
            node_id = f"j{index}"
            label = f'    {node_id}["{route}<br/><b>{mode}</b>'
            if purpose:
                label += f"<br/>{purpose}"
            print(label + '"]')
            cls = mode_class(mode)
            print(f"    class {node_id} {cls}")
            emitted.add(cls)
        for index in range(len(steps) - 1):
            a, b = steps[index], steps[index + 1]
            mode_a, mode_b = step_info[a][0], step_info[b][0]
            if mode_a != mode_b:
                print(
                    f"    j{index} --> |cross-mode: {mode_a} -> {mode_b}| "
                    f"j{index + 1}"
                )
            else:
                print(f"    j{index} --> j{index + 1}")
        emit_styles(emitted)
        print("```")
        print()


def write_init(root: Path, manifest_path: Path, pages: list[Page], force: bool) -> int:
    if manifest_path.exists() and not force:
        print(
            f"[error] {manifest_path.relative_to(root)} already exists "
            "(use --force to replace)"
        )
        return 1
    routes = sorted({route for page in pages for route in page.routes})
    sections: dict[str, dict[str, str]] = {}
    for route in routes:
        parts = [s for s in route.split("/") if s]
        if len(parts) > 1:
            sections.setdefault(f"/{parts[0]}", {"purpose": "", "audience": ""})
    manifest = {
        "sections": sections,
        "pages": {
            route: {"purpose": "", "audience": ""} for route in routes
        },
        "journeys": [],
    }
    manifest_path.write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    print(
        f"[ok] scaffolded {manifest_path.relative_to(root)} with "
        f"{len(routes)} page entr(ies). Fill purpose/audience, then "
        "define journeys (id, title, steps)."
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path.cwd(),
        help="Repository root (default: current directory)",
    )
    parser.add_argument(
        "--tree", action="store_true", help="ASCII page tree instead of Mermaid"
    )
    parser.add_argument(
        "--flow",
        nargs="*",
        metavar="JOURNEY_ID",
        help="Mermaid journey diagram(s); omit ids for all",
    )
    parser.add_argument(
        "--init", action="store_true", help="Scaffold page-map.json skeleton"
    )
    parser.add_argument(
        "--force", action="store_true", help="With --init: replace existing manifest"
    )
    args = parser.parse_args()
    root: Path = args.root.resolve()
    manifest_path = (
        Path(__file__).resolve().parents[1] / "page-map.json"
    )
    # A repo-level .blazor/manifest.json overrides where the page map lives.
    try:
        from blazor_manifest import load as load_repo_manifest
    except ImportError:
        load_repo_manifest = None
    repo_manifest = load_repo_manifest(root) if load_repo_manifest else None
    if repo_manifest and repo_manifest.get("render_modes.page_map"):
        manifest_path = (repo_manifest.root / repo_manifest.get("render_modes.page_map")).resolve()

    app_razor = find_file(root, "src/**/App.razor", "<Routes")
    if app_razor is None:
        print(f"[note] No App.razor containing '<Routes' under {root}/src")
        return 0
    policy = parse_policy(app_razor.read_text(encoding="utf-8"), root)
    wiring = parse_wiring(root)
    pages = discover_pages(root, app_razor)
    if not pages:
        print("[note] No routable pages (@page) discovered under src/")
        return 0

    if args.init:
        return write_init(root, manifest_path, pages, args.force)

    manifest = load_manifest(manifest_path)
    rows = collect_rows(pages, policy, wiring, manifest)

    if args.flow is not None:
        # Resolve per-route info once for diagram labels.
        step_info: dict[str, tuple[str, str]] = {}
        for route, _page, mode, _via, purpose, _audience in rows:
            step_info[route] = (mode, purpose)
        render_flow(manifest, step_info, args.flow)
    elif args.tree:
        render_tree(rows, policy, wiring)
    else:
        render_page_map_mermaid(rows, policy)

    if policy.unparsed_branch:
        print(
            "[note] App.razor PageRenderMode has conditional render logic the "
            "parser could not decode - modes shown may be incomplete"
        )
    if manifest is None:
        print(
            "[note] No page-map.json manifest - purposes/journeys unavailable. "
            "Run with --init to scaffold one"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
