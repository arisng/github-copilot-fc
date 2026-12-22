#!/usr/bin/env python3
"""Enforce the Blazor component folder-structure standard.

Standard: docs/references/blazor_component_folder_structure_standards.md

Errors (fail the gate):

  LAYOUT001  A `Pages/` folder exists under src/. Retired: routable pages
             live in `Features/`.
  LAYOUT002  A routable page (`@page`) lives in a `Components/` folder.
  LAYOUT003  A component is referenced from a sibling or lower scope.
             Visibility is strictly top-down: a component defined at scope S
             is only usable at S or deeper.

Warnings (do not fail the gate unless --strict):

  LAYOUT101  A PascalCase tag does not resolve to a project component and is
             not a known framework/library tag (assumed external - review).
  LAYOUT102  A `Features/<Feature>/` directory has no `Index.razor`.

Usage:
    python scripts/check_component_layout.py [--root PATH] [--strict]

Exit codes: 0 = clean, 1 = errors (or warnings with --strict).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

# Razor framework/templating components and fragments whose tag name has no
# project definition. Library tags are recognised by prefix instead.
FRAMEWORK_TAGS = {
    "PageTitle", "HeadContent", "HeadOutlet", "NavLink", "RouteView",
    "LayoutView", "CascadingValue", "AuthorizeView", "AuthorizeRouteView",
    "EditForm", "InputText", "InputNumber", "InputDate", "InputSelect",
    "InputCheckbox", "InputRadio", "InputRadioGroup", "InputFile",
    "InputTextArea", "ValidationMessage", "ValidationSummary",
    "DataAnnotationsValidator", "Virtualize", "ErrorBoundary",
    "FocusOnNavigate", "DynamicComponent", "SectionOutlet", "SectionContent",
    "ChildContent", "RenderFragment", "QuickGrid", "ColumnTitle",
    "Router", "Found", "NotFound",
}

# Prefixes owned by the component libraries imported in _Imports.razor.
LIBRARY_PREFIXES = ("Bb", "Lucide")

TAG_RE = re.compile(r"<([A-Z][A-Za-z0-9_]*)\b")
PAGE_RE = re.compile(r"^\s*@page\b", re.MULTILINE)
FRAGMENT_RE = re.compile(r"RenderFragment(?:<[^>]*>)?\??\s+(\w+)")
TYPE_PARAM_RE = re.compile(r"@typeparam\s+(\w+)")
OPEN_TAG_RE = re.compile(r"<([A-Za-z][A-Za-z0-9_]*)\b")
CLOSE_TAG_RE = re.compile(r"</([A-Za-z][A-Za-z0-9_]*)\s*>")
SKIP_DIRS = {"bin", "obj", "node_modules", ".git"}


# --------------------------------------------------------------------------
# Razor parsing helpers
# --------------------------------------------------------------------------

def strip_razor_comments(text: str) -> str:
    return re.sub(r"@\*.*?\*@", "", text, flags=re.DOTALL)


def strip_code_blocks(text: str) -> str:
    """Blank @code / @functions blocks so C# generics are not read as tags."""
    out = []
    i = 0
    marker_re = re.compile(r"@(code|functions)\s*\{")
    while True:
        match = marker_re.search(text, i)
        if not match:
            out.append(text[i:])
            break
        out.append(text[i:match.start()])
        depth = 0
        j = match.end() - 1
        while j < len(text):
            if text[j] == "{":
                depth += 1
            elif text[j] == "}":
                depth -= 1
                if depth == 0:
                    j += 1
                    break
            j += 1
        out.append("\n")
        i = j
    return "".join(out)


def markup_of(text: str) -> str:
    return strip_code_blocks(strip_razor_comments(text))


# --------------------------------------------------------------------------
# Scope model
# --------------------------------------------------------------------------

def project_root_for(path: Path) -> Path | None:
    for parent in (path.parent, *path.parents):
        if any(parent.glob("*.csproj")):
            return parent
    return None


def scope_of(path: Path, project_root: Path) -> tuple[str, ...]:
    """Scope a file provides/consumes components at.

    `Features/A/Components/X.razor` provides at ("Features", "A").
    `Features/A/Page.razor` consumes at ("Features", "A").
    Anything outside `Features/` (Layout/, project root files such as
    App.razor/Routes.razor) is project-wide: an empty scope.
    """
    try:
        parts = list(path.relative_to(project_root).parts[:-1])
    except ValueError:
        return ()
    if "Components" in parts:
        parts = parts[: parts.index("Components")]
    if not parts or parts[0] != "Features":
        return ()
    return tuple(parts)


def scope_label(scope: tuple[str, ...]) -> str:
    return "/".join(scope) if scope else "(project-wide)"


class Component:
    __slots__ = ("name", "path", "scope")

    def __init__(self, name: str, path: Path, scope: tuple[str, ...]) -> None:
        self.name = name
        self.path = path
        self.scope = scope

    def visible_from(self, consumer_scope: tuple[str, ...]) -> bool:
        if not self.scope:
            return True  # project-wide component
        if len(self.scope) > len(consumer_scope):
            return False  # defined deeper than the consumer
        return consumer_scope[: len(self.scope)] == self.scope


# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------

def iter_razor(root: Path):
    for path in sorted(root.glob("src/**/*.razor")):
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        yield path


def build_index(root: Path) -> dict[str, list[Component]]:
    index: dict[str, list[Component]] = {}
    for path in iter_razor(root):
        project_root = project_root_for(path)
        if project_root is None:
            continue
        component = Component(path.stem, path, scope_of(path, project_root))
        index.setdefault(path.stem, []).append(component)
    return index


def check_pages_folder(root: Path) -> list[str]:
    errors = []
    for path in sorted(root.glob("src/**/Pages")):
        if path.is_dir() and not any(p in SKIP_DIRS for p in path.parts):
            errors.append(
                f"LAYOUT001 {path.relative_to(root).as_posix()}/ - the 'Pages' "
                "folder is retired; routable pages live in 'Features'."
            )
    return errors


def check_routable_pages_not_in_components(root: Path) -> list[str]:
    errors = []
    for path in iter_razor(root):
        if "Components" not in path.parts:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if PAGE_RE.search(text):
            errors.append(
                f"LAYOUT002 {path.relative_to(root).as_posix()} - a routable "
                "page cannot live in a Components/ folder; place it beside "
                "Index.razor at the feature level."
            )
    return errors


def collect_slot_tags(root: Path) -> set[str]:
    """Tags used as child-content slots (they have a closing tag).

    In Blazor a library component declares its slots as `RenderFragment`
    parameters consumed in markup (`<Icon>…</Icon>`, `<Columns>…</Columns>`).
    Project components are resolved from the index first, so skipping these
    cannot hide a real sibling/downward violation.
    """
    opened: set[str] = set()
    closed: set[str] = set()
    for path in iter_razor(root):
        text = markup_of(path.read_text(encoding="utf-8", errors="replace"))
        opened.update(OPEN_TAG_RE.findall(text))
        closed.update(CLOSE_TAG_RE.findall(text))
    return opened & closed


def check_visibility(
    root: Path, index: dict[str, list[Component]]
) -> tuple[list[str], list[str]]:
    errors, warnings = [], []
    slot_tags = collect_slot_tags(root)
    for path in iter_razor(root):
        if path.stem.endswith("_Imports"):
            continue
        project_root = project_root_for(path)
        if project_root is None:
            continue

        text = path.read_text(encoding="utf-8", errors="replace")
        own_names = {path.stem}
        own_names.update(FRAGMENT_RE.findall(text))
        own_names.update(TYPE_PARAM_RE.findall(text))

        consumer_scope = scope_of(path, project_root)
        relative = path.relative_to(root).as_posix()

        for match in TAG_RE.finditer(markup_of(text)):
            tag = match.group(1)
            if tag in own_names:
                continue
            providers = index.get(tag)
            if not providers:
                if tag in FRAMEWORK_TAGS or tag.startswith(LIBRARY_PREFIXES):
                    continue
                if tag in slot_tags:
                    continue
                warnings.append(
                    f"LAYOUT101 {relative} - <{tag}> does not resolve to a "
                    "project component (assumed framework/library tag)."
                )
                continue

            if any(provider.visible_from(consumer_scope) for provider in providers):
                continue

            provider = providers[0]
            errors.append(
                f"LAYOUT003 {relative} - <{tag}> is defined at "
                f"'{scope_label(provider.scope)}' "
                f"({provider.path.relative_to(root).as_posix()}) but used from "
                f"'{scope_label(consumer_scope)}'. Visibility is top-down only: "
                "promote the component to the nearest common ancestor's "
                "Components/ folder."
            )
    return errors, warnings


def feature_roots(root: Path) -> list[Path]:
    """Feature roots from .blazor/manifest.json, else every src/*/Features."""
    try:
        from blazor_manifest import load
    except ImportError:
        load = None
    manifest = load(root) if load else None
    if manifest:
        declared = [manifest.root / p for p in (manifest.get("paths.features_roots") or [])]
        found = [p for p in declared if p.is_dir()]
        if found:
            return sorted(found)
    return sorted(root.glob("src/*/Features"))


def check_feature_index(root: Path) -> list[str]:
    warnings = []
    for features in feature_roots(root):
        if not features.is_dir() or any(p in SKIP_DIRS for p in features.parts):
            continue
        for entry in sorted(p for p in features.iterdir() if p.is_dir()):
            if entry.name == "Components":
                continue  # shared primitives, not a feature
            if any(entry.glob("*.razor")) and not (entry / "Index.razor").is_file():
                warnings.append(
                    f"LAYOUT102 {entry.relative_to(root).as_posix()}/ - no "
                    "Index.razor; the feature has no primary landing page."
                )
    return warnings


# --------------------------------------------------------------------------
# Entry point
# --------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Repository root (default: inferred from script location)",
    )
    parser.add_argument("--strict", action="store_true",
                        help="Treat warnings as failures.")
    args = parser.parse_args()
    root: Path = args.root.resolve()

    if not (root / "Taskfile.yml").is_file() and not (root / ".blazor" / "manifest.json").is_file():
        print(f"[error] {root} does not look like a project root (no Taskfile.yml or .blazor/manifest.json)")
        return 1

    index = build_index(root)

    visibility_errors, warnings = check_visibility(root, index)
    errors = (
        check_pages_folder(root)
        + check_routable_pages_not_in_components(root)
        + visibility_errors
    )
    warnings += check_feature_index(root)

    for warning in warnings:
        print(f"[warn] {warning}")
    for error in errors:
        print(f"[FAIL] {error}")

    if errors or (args.strict and warnings):
        print(
            f"\nComponent layout check failed: {len(errors)} error(s), "
            f"{len(warnings)} warning(s). See "
            "docs/references/blazor_component_folder_structure_standards.md"
        )
        return 1

    print(f"[ok] Component layout: 0 error(s), {len(warnings)} warning(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
