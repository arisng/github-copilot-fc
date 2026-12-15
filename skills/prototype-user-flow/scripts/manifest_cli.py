#!/usr/bin/env python3
"""Deterministic CLI for creating, mutating, and validating flow-manifest.json."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import tempfile
from pathlib import Path
from typing import Any

SCHEMA_VERSION = "1.0"
VALID_FIDELITIES = ("lofi", "mifi", "hifi")
VALID_VIEWPORTS = ("desktop", "mobile", "responsive")

ID_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*$")

COLLECTIONS = (
    "roles",
    "flows",
    "pages",
    "screens",
    "screen_variants",
    "components",
    "component_variants",
    "transitions",
)

REQUIRED_FIELDS: dict[str, tuple[str, ...]] = {
    "roles": ("id", "name"),
    "flows": ("id", "role_id", "name"),
    "pages": ("id", "flow_id", "route", "title"),
    "screens": ("id", "page_id", "name"),
    "screen_variants": ("id", "screen_id", "name"),
    "components": ("id", "screen_id", "name"),
    "component_variants": ("id", "component_id", "name"),
    "transitions": ("id", "from_screen_variant_id", "to_screen_variant_id", "trigger"),
}

# Optional free-text fields accepted by add-* commands (stored when provided).
OPTIONAL_FIELDS: dict[str, tuple[str, ...]] = {
    "pages": ("prototype",),
    "screens": ("prototype",),
    "screen_variants": ("fidelity",),
}

PARENT_REFS: dict[str, tuple[str, str, str]] = {
    "flows": ("role_id", "roles", "role"),
    "pages": ("flow_id", "flows", "flow"),
    "screens": ("page_id", "pages", "page"),
    "screen_variants": ("screen_id", "screens", "screen"),
    "components": ("screen_id", "screens", "screen"),
    "component_variants": ("component_id", "components", "component"),
}


def load_manifest(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise ValueError(f"Manifest not found: {path}")
    try:
        with path.open("r", encoding="utf-8") as fh:
            data = json.load(fh)
    except json.JSONDecodeError as exc:
        raise ValueError(f"Invalid JSON in {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError(f"Manifest root must be a JSON object: {path}")
    return data


def save_manifest(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(data, fh, indent=2, ensure_ascii=False)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def validate_id(value: str, kind: str) -> str:
    if not isinstance(value, str) or not ID_PATTERN.match(value):
        raise ValueError(f"{kind} id '{value}' must match {ID_PATTERN.pattern}")
    return value


def require_text(value: str, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{label} must be a non-empty string")
    return value


def get_collection(data: dict[str, Any], name: str) -> list[dict[str, Any]]:
    items = data.setdefault(name, [])
    if not isinstance(items, list):
        raise ValueError(f"Manifest field '{name}' must be a list")
    return items


def find_by_id(items: list[dict[str, Any]], item_id: str, kind: str) -> dict[str, Any]:
    for item in items:
        if isinstance(item, dict) and item.get("id") == item_id:
            return item
    raise ValueError(f"{kind} with id '{item_id}' not found")


def ensure_unique_id(items: list[dict[str, Any]], item_id: str, kind: str) -> None:
    if any(isinstance(item, dict) and item.get("id") == item_id for item in items):
        raise ValueError(f"{kind} with id '{item_id}' already exists")


def cmd_init(args: argparse.Namespace) -> int:
    path = Path(args.file)
    if path.exists() and not args.force:
        raise ValueError(f"Manifest already exists: {path} (use --force to overwrite)")
    manifest = {
        "schema_version": SCHEMA_VERSION,
        "title": args.title,
        "fidelity": args.fidelity,
        "viewport": args.viewport,
        "roles": [],
        "flows": [],
        "pages": [],
        "screens": [],
        "screen_variants": [],
        "components": [],
        "component_variants": [],
        "transitions": [],
    }
    save_manifest(path, manifest)
    print(f"Initialized {path} (fidelity={args.fidelity}, viewport={args.viewport})")
    return 0


def cmd_set_fidelity(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    current = data.get("fidelity")
    target = args.fidelity
    if current == target:
        print(f"Fidelity already '{target}' in {path}")
        return 0
    if not args.force:
        if current not in VALID_FIDELITIES:
            raise ValueError(f"Current fidelity {current!r} is invalid; pass --force to overwrite it")
        current_index = VALID_FIDELITIES.index(current)
        target_index = VALID_FIDELITIES.index(target)
        if target_index < current_index:
            raise ValueError(
                f"Cannot move fidelity backward from '{current}' to '{target}'; pass --force to override"
            )
        if target_index > current_index + 1:
            raise ValueError(
                f"Cannot skip fidelity stages from '{current}' to '{target}' "
                "(advance one stage at a time); pass --force to override"
            )
    data["fidelity"] = target
    save_manifest(path, data)
    print(f"Set fidelity to '{target}' in {path}")
    return 0


def cmd_add_role(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    roles = get_collection(data, "roles")
    validate_id(args.id, "Role")
    require_text(args.name, "Role name")
    ensure_unique_id(roles, args.id, "Role")
    roles.append({
        "id": args.id,
        "name": args.name,
        "summary": args.summary or "",
    })
    save_manifest(path, data)
    print(f"Added role '{args.id}' ({args.name})")
    return 0


def cmd_add_flow(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    roles = get_collection(data, "roles")
    flows = get_collection(data, "flows")
    validate_id(args.id, "Flow")
    require_text(args.name, "Flow name")
    find_by_id(roles, args.role, "Role")
    ensure_unique_id(flows, args.id, "Flow")
    flows.append({
        "id": args.id,
        "role_id": args.role,
        "name": args.name,
        "goal": args.goal or "",
    })
    save_manifest(path, data)
    print(f"Added flow '{args.id}' under role '{args.role}'")
    return 0


def cmd_add_page(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    flows = get_collection(data, "flows")
    pages = get_collection(data, "pages")
    validate_id(args.id, "Page")
    require_text(args.title, "Page title")
    require_text(args.route, "Page route")
    find_by_id(flows, args.flow, "Flow")
    ensure_unique_id(pages, args.id, "Page")
    pages.append({
        "id": args.id,
        "flow_id": args.flow,
        "route": args.route,
        "title": args.title,
        "prototype": args.prototype or "",
    })
    save_manifest(path, data)
    print(f"Added page '{args.id}' ({args.route}) under flow '{args.flow}'")
    return 0


def cmd_add_screen(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    pages = get_collection(data, "pages")
    screens = get_collection(data, "screens")
    validate_id(args.id, "Screen")
    require_text(args.name, "Screen name")
    find_by_id(pages, args.page, "Page")
    ensure_unique_id(screens, args.id, "Screen")
    screens.append({
        "id": args.id,
        "page_id": args.page,
        "name": args.name,
        "prototype": args.prototype or "",
        "anchor": args.anchor or "",
    })
    save_manifest(path, data)
    print(f"Added screen '{args.id}' under page '{args.page}'")
    return 0


def cmd_add_screen_variant(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    screens = get_collection(data, "screens")
    variants = get_collection(data, "screen_variants")
    validate_id(args.id, "ScreenVariant")
    require_text(args.name, "ScreenVariant name")
    find_by_id(screens, args.screen, "Screen")
    ensure_unique_id(variants, args.id, "ScreenVariant")
    variants.append({
        "id": args.id,
        "screen_id": args.screen,
        "name": args.name,
        "description": args.description or "",
        "fidelity": args.fidelity or "",
    })
    save_manifest(path, data)
    print(f"Added screen variant '{args.id}' ({args.name}) on screen '{args.screen}'")
    return 0


def cmd_add_component(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    screens = get_collection(data, "screens")
    components = get_collection(data, "components")
    validate_id(args.id, "Component")
    require_text(args.name, "Component name")
    find_by_id(screens, args.screen, "Screen")
    ensure_unique_id(components, args.id, "Component")
    components.append({
        "id": args.id,
        "screen_id": args.screen,
        "name": args.name,
    })
    save_manifest(path, data)
    print(f"Added component '{args.id}' on screen '{args.screen}'")
    return 0


def cmd_add_component_variant(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    components = get_collection(data, "components")
    variants = get_collection(data, "component_variants")
    validate_id(args.id, "ComponentVariant")
    require_text(args.name, "ComponentVariant name")
    find_by_id(components, args.component, "Component")
    ensure_unique_id(variants, args.id, "ComponentVariant")
    variants.append({
        "id": args.id,
        "component_id": args.component,
        "name": args.name,
        "state": args.state or "default",
    })
    save_manifest(path, data)
    print(f"Added component variant '{args.id}' ({args.name}) on component '{args.component}'")
    return 0


def cmd_add_transition(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    variants = get_collection(data, "screen_variants")
    transitions = get_collection(data, "transitions")
    validate_id(args.id, "Transition")
    require_text(args.trigger, "Transition trigger")
    find_by_id(variants, args.from_variant, "ScreenVariant")
    find_by_id(variants, args.to_variant, "ScreenVariant")
    ensure_unique_id(transitions, args.id, "Transition")
    transitions.append({
        "id": args.id,
        "from_screen_variant_id": args.from_variant,
        "to_screen_variant_id": args.to_variant,
        "trigger": args.trigger,
    })
    save_manifest(path, data)
    print(f"Added transition '{args.id}' ({args.from_variant} -> {args.to_variant} on '{args.trigger}')")
    return 0


def _is_nonempty_str(value: Any) -> bool:
    return isinstance(value, str) and value.strip() != ""


def validate_manifest(data: dict[str, Any]) -> list[str]:
    errors: list[str] = []

    if data.get("schema_version") != SCHEMA_VERSION:
        errors.append(
            f"schema_version must be '{SCHEMA_VERSION}', got {data.get('schema_version')!r}"
        )
    if data.get("fidelity") not in VALID_FIDELITIES:
        errors.append(f"Invalid fidelity: {data.get('fidelity')!r}")
    if data.get("viewport") not in VALID_VIEWPORTS:
        errors.append(f"Invalid viewport: {data.get('viewport')!r}")

    # A screen variant may override the manifest fidelity upward, never downward.
    rank = {name: index for index, name in enumerate(VALID_FIDELITIES)}
    default_rank = rank.get(data.get("fidelity"))
    raw_variants = data.get("screen_variants")
    if default_rank is not None and isinstance(raw_variants, list):
        for item in raw_variants:
            if not isinstance(item, dict):
                continue
            override = item.get("fidelity")
            if override in (None, ""):
                continue
            if override not in rank:
                errors.append(f"screen_variants '{item.get('id')}' has invalid fidelity {override!r}")
            elif rank[override] < default_rank:
                errors.append(
                    f"screen_variants '{item.get('id')}' fidelity '{override}' is lower than the manifest default '{data.get('fidelity')}'"
                )

    ids_by_collection: dict[str, set[str]] = {}
    for collection in COLLECTIONS:
        raw_items = data.get(collection)
        if not isinstance(raw_items, list):
            errors.append(f"Top-level field '{collection}' must be a list")
            ids_by_collection[collection] = set()
            continue

        seen: set[str] = set()
        for index, item in enumerate(raw_items):
            if not isinstance(item, dict):
                errors.append(f"{collection}[{index}] must be an object")
                continue

            label = f"{collection}[{index}]"
            item_id = item.get("id")
            if not _is_nonempty_str(item_id):
                errors.append(f"{label} is missing a non-empty string 'id'")
            else:
                label = f"{collection} '{item_id}'"
                if not ID_PATTERN.match(item_id):
                    errors.append(f"{label} has an invalid id; must match {ID_PATTERN.pattern}")
                if item_id in seen:
                    errors.append(f"Duplicate id '{item_id}' in '{collection}'")
                else:
                    seen.add(item_id)

            for field in REQUIRED_FIELDS[collection]:
                if field == "id":
                    continue
                if not _is_nonempty_str(item.get(field)):
                    errors.append(f"{label} is missing a non-empty string '{field}'")

        ids_by_collection[collection] = seen

    for collection, (ref_field, target_collection, target_kind) in PARENT_REFS.items():
        raw_items = data.get(collection)
        if not isinstance(raw_items, list):
            continue
        target_ids = ids_by_collection[target_collection]
        for item in raw_items:
            if not isinstance(item, dict):
                continue
            ref = item.get(ref_field)
            if _is_nonempty_str(ref) and ref not in target_ids:
                errors.append(
                    f"{collection} '{item.get('id')}' references missing {target_kind} '{ref}'"
                )

    transitions = data.get("transitions")
    if isinstance(transitions, list):
        svar_ids = ids_by_collection["screen_variants"]
        for tr in transitions:
            if not isinstance(tr, dict):
                continue
            tr_id = tr.get("id")
            from_id = tr.get("from_screen_variant_id")
            to_id = tr.get("to_screen_variant_id")
            if _is_nonempty_str(from_id) and from_id not in svar_ids:
                errors.append(
                    f"Transition '{tr_id}' references missing from_screen_variant '{from_id}'"
                )
            if _is_nonempty_str(to_id) and to_id not in svar_ids:
                errors.append(
                    f"Transition '{tr_id}' references missing to_screen_variant '{to_id}'"
                )

    return errors


def cmd_validate(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    errors = validate_manifest(data)

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    counts = {name: len(data.get(name, [])) for name in COLLECTIONS}
    print(
        f"Valid manifest: {counts['roles']} roles, {counts['flows']} flows, "
        f"{counts['pages']} pages, {counts['screens']} screens, "
        f"{counts['screen_variants']} screen_variants, {counts['components']} components, "
        f"{counts['component_variants']} component_variants, "
        f"{counts['transitions']} transitions"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Mutate and validate flow-manifest.json deterministically."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_init = sub.add_parser("init", help="Create a new flow-manifest.json")
    p_init.add_argument("--file", required=True)
    p_init.add_argument("--fidelity", choices=VALID_FIDELITIES, default="lofi")
    p_init.add_argument("--viewport", choices=VALID_VIEWPORTS, default="responsive")
    p_init.add_argument("--title", default="Prototype")
    p_init.add_argument("--force", action="store_true", help="Overwrite an existing manifest")
    p_init.set_defaults(func=cmd_init)

    p_fid = sub.add_parser("set-fidelity", help="Set active fidelity stage")
    p_fid.add_argument("--file", required=True)
    p_fid.add_argument("--fidelity", choices=VALID_FIDELITIES, required=True)
    p_fid.add_argument(
        "--force",
        action="store_true",
        help="Allow skipping a stage or moving backward",
    )
    p_fid.set_defaults(func=cmd_set_fidelity)

    p_role = sub.add_parser("add-role", help="Add a user role")
    p_role.add_argument("--file", required=True)
    p_role.add_argument("--id", required=True)
    p_role.add_argument("--name", required=True)
    p_role.add_argument("--summary", default="")
    p_role.set_defaults(func=cmd_add_role)

    p_flow = sub.add_parser("add-flow", help="Add a user flow")
    p_flow.add_argument("--file", required=True)
    p_flow.add_argument("--id", required=True)
    p_flow.add_argument("--role", required=True)
    p_flow.add_argument("--name", required=True)
    p_flow.add_argument("--goal", default="")
    p_flow.set_defaults(func=cmd_add_flow)

    p_page = sub.add_parser("add-page", help="Add a page")
    p_page.add_argument("--file", required=True)
    p_page.add_argument("--id", required=True)
    p_page.add_argument("--flow", required=True)
    p_page.add_argument("--route", required=True)
    p_page.add_argument("--title", required=True)
    p_page.add_argument("--prototype", default="", help="Path to the HTML prototype implementing this page")
    p_page.set_defaults(func=cmd_add_page)

    p_scr = sub.add_parser("add-screen", help="Add a screen")
    p_scr.add_argument("--file", required=True)
    p_scr.add_argument("--id", required=True)
    p_scr.add_argument("--page", required=True)
    p_scr.add_argument("--name", required=True)
    p_scr.add_argument("--prototype", default="", help="Path to the HTML prototype implementing this screen")
    p_scr.add_argument("--anchor", default="", help="Deep-link anchor inside the prototype (e.g. screen=edit)")
    p_scr.set_defaults(func=cmd_add_screen)

    p_sv = sub.add_parser("add-screen-variant", help="Add a screen variant")
    p_sv.add_argument("--file", required=True)
    p_sv.add_argument("--id", required=True)
    p_sv.add_argument("--screen", required=True)
    p_sv.add_argument("--name", required=True)
    p_sv.add_argument("--description", default="")
    p_sv.add_argument("--fidelity", choices=VALID_FIDELITIES, default="", help="Override the manifest fidelity (may only be higher)")
    p_sv.set_defaults(func=cmd_add_screen_variant)

    p_comp = sub.add_parser("add-component", help="Add a component")
    p_comp.add_argument("--file", required=True)
    p_comp.add_argument("--id", required=True)
    p_comp.add_argument("--screen", required=True)
    p_comp.add_argument("--name", required=True)
    p_comp.set_defaults(func=cmd_add_component)

    p_cv = sub.add_parser("add-component-variant", help="Add a component variant")
    p_cv.add_argument("--file", required=True)
    p_cv.add_argument("--id", required=True)
    p_cv.add_argument("--component", required=True)
    p_cv.add_argument("--name", required=True)
    p_cv.add_argument("--state", default="default")
    p_cv.set_defaults(func=cmd_add_component_variant)

    p_tr = sub.add_parser("add-transition", help="Add a screen variant transition")
    p_tr.add_argument("--file", required=True)
    p_tr.add_argument("--id", required=True)
    p_tr.add_argument("--from-variant", required=True)
    p_tr.add_argument("--to-variant", required=True)
    p_tr.add_argument("--trigger", required=True)
    p_tr.set_defaults(func=cmd_add_transition)

    p_val = sub.add_parser("validate", help="Validate referential integrity of flow-manifest.json")
    p_val.add_argument("--file", required=True)
    p_val.set_defaults(func=cmd_validate)

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    try:
        return args.func(args)
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
