#!/usr/bin/env python3
"""Generate or refresh a repo-level .blazor/manifest.json from the plugin template.

The plugin owns the template; the consumer repo owns the generated manifest and
may edit it freely (repo-specific wiring, extra gates, page map paths).

    python init_manifest.py                 # autodetect and write .blazor/manifest.json
    python init_manifest.py --root PATH     # target another repo
    python init_manifest.py --stdout       # print without writing
    python init_manifest.py --force        # overwrite an existing manifest

Autodetection fills what it can prove from the repo (host/client projects,
Tailwind input/output, Taskfile gates, marker attributes, feature roots) and
leaves the rest at template defaults for the user to complete.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

TEMPLATE_REL = Path("templates") / "blazorblueprint.manifest.json"
GATE_TASKS = ("build", "test", "lint", "lint-components", "lint-python", "css")


def template_path() -> Path:
    """The template ships at <plugin root>/templates/ (skills/<one level>/scripts/)."""
    for parent in Path(__file__).resolve().parents:
        candidate = parent / TEMPLATE_REL
        if candidate.is_file():
            return candidate
    raise SystemExit(f"Template not found: {TEMPLATE_REL}")


def find_host(root: Path) -> Path | None:
    candidates = sorted(
        p
        for p in root.rglob("app-input.css")
        if "bin" not in p.parts and "obj" not in p.parts and "node_modules" not in p.parts
    )
    if candidates:
        return candidates[0].parents[2]
    csprojs = sorted(
        p for p in root.glob("**/*.csproj") if "bin" not in p.parts and "obj" not in p.parts
    )
    return csprojs[0].parent if csprojs else None


def find_client(root: Path, host: Path | None) -> Path | None:
    if host is None:
        return None
    csprojs = sorted(host.glob("*.csproj"))
    if not csprojs:
        return None
    name = f"{csprojs[0].stem}.Client"
    for candidate in (host / name, host.parent / name):
        if candidate.is_dir():
            return candidate
    return None


def detect_component_library(host: Path | None) -> str:
    if host is None:
        return "generic"
    csprojs = sorted(host.glob("*.csproj"))
    text = csprojs[0].read_text(encoding="utf-8") if csprojs else ""
    if "BlazorBlueprint" in text:
        return "blazorblueprint"
    for name in ("MudBlazor", "Microsoft.FluentUI", "Radzen"):
        if name.lower() in text.lower():
            return {"MudBlazor": "mudblazor", "Microsoft.FluentUI": "fluentui"}.get(name, "radzen")
    return "generic"


def detect_gates(root: Path) -> dict:
    taskfile = root / "Taskfile.yml"
    if not taskfile.exists():
        return {}
    text = taskfile.read_text(encoding="utf-8")
    gates = {}
    for name in GATE_TASKS:
        if re.search(rf"^  {re.escape(name)}:\s*$", text, re.MULTILINE):
            gates[name] = f"task {name}"
    return gates


def detect_attributes(root: Path) -> dict:
    found = {}
    for key, marker in (("server_pinned", "ServerPinnedAttribute"), ("server_only", "ServerOnlyAttribute")):
        if any(root.rglob(f"{marker}.cs")):
            found[key] = marker
    return found


def detect_features_roots(host: Path | None, client: Path | None) -> list[str]:
    roots = []
    for project in (client, host):
        if project and (project / "Features").is_dir():
            roots.append((project / "Features").relative_to(project.parents[1]).as_posix())
    return roots


def detect_tailwind(host: Path | None) -> dict:
    if host is None:
        return {}
    input_css = host / "wwwroot" / "css" / "app-input.css"
    output_css = host / "wwwroot" / "css" / "app.css"
    tailwind = {}
    if input_css.exists():
        tailwind["input"] = input_css.relative_to(host.parents[1]).as_posix()
    if output_css.exists():
        tailwind["output"] = output_css.relative_to(host.parents[1]).as_posix()
    return tailwind


def detect_page_map(root: Path) -> str | None:
    matches = sorted(p for p in root.rglob("page-map.json") if "bin" not in p.parts)
    return matches[0].relative_to(root).as_posix() if matches else None


def build_manifest(root: Path) -> dict:
    template = json.loads(template_path().read_text(encoding="utf-8"))
    host = find_host(root)
    client = find_client(root, host)
    manifest = template

    def rel(path: Path | None) -> str | None:
        return path.relative_to(root).as_posix() if path else None

    manifest["project"]["name"] = root.name
    manifest["project"]["host"] = rel(host)
    manifest["project"]["client"] = rel(client)
    manifest["componentLibrary"]["name"] = detect_component_library(host)
    manifest["paths"]["host"] = rel(host)
    manifest["paths"]["client"] = rel(client)
    manifest["paths"]["features_roots"] = detect_features_roots(host, client)
    manifest["paths"]["tailwind"] = detect_tailwind(host)
    manifest["gates"] = detect_gates(root)
    manifest["attributes"] = detect_attributes(root)
    page_map = detect_page_map(root)
    if page_map:
        manifest["render_modes"]["page_map"] = page_map
    return manifest


def prune_empty(node):
    """Drop null/empty detection results so the template defaults survive."""
    if isinstance(node, dict):
        return {k: prune_empty(v) for k, v in node.items() if v not in (None, "", [], {})}
    return node


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=".")
    parser.add_argument("--stdout", action="store_true", help="Print instead of writing")
    parser.add_argument("--force", action="store_true", help="Overwrite an existing manifest")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    target = root / ".blazor" / "manifest.json"
    if target.exists() and not args.force and not args.stdout:
        print(f"Manifest already exists: {target} (use --force to overwrite)", file=sys.stderr)
        return 1

    manifest = prune_empty(build_manifest(root))
    text = json.dumps(manifest, indent=2) + "\n"
    if args.stdout:
        print(text, end="")
        return 0
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding="utf-8", newline="\n")
    print(f"Wrote {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
