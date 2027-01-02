#!/usr/bin/env python3
"""Deterministic CLI for creating, mutating, and validating flows.json."""

from __future__ import annotations

import argparse
import hashlib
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

# The design-system lock binding (optional in flows.json; set with
# set-design-system when the mifi design system is promoted).
DESIGN_SYSTEM_KEYS = (
    "app",
    "appSlug",
    "variant",
    "baseline",
    "tokens",
    "tokensSha256",
    "fidelity",
)
DESIGN_SYSTEM_FIDELITIES = ("mifi", "hifi")
HEX_SHA256 = re.compile(r"^[0-9a-f]{64}$")
ABSOLUTE_PATH = re.compile(r"^(?:[A-Za-z]:|[\\/])")

# The workspace layout manifest (prototypes/manifest.json; design-system uses
# the same envelope).
WORKSPACE_SCHEMA_VERSION = "1.0"
VALID_LAYOUTS = ("single-app", "multi-app")
APP_SLUG_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]*$")

# The app-level workflow manifest (workflow.json) is separate from the
# IA manifest above: it records how the prototype workflow runs in this app
# (which optional tools are in play), not what the prototype contains. It starts
# with one switch and grows a key at a time as the workflow gains options.
WORKFLOW_SCHEMA_VERSION = "1.0"
WORKFLOW_AUDIENCES = ("developer", "non-dev")
WORKFLOW_DEFAULTS: dict[str, Any] = {
    "audience": "developer",
    "openpencil": False,
    "taskfile": {"enabled": True, "include": "./taskfiles/proto.yml"},
}
# Each configurable key: its allowed values (None = any bool/string) and its shape.
WORKFLOW_KEYS: dict[str, Any] = {
    "audience": {
        "type": "enum",
        "choices": WORKFLOW_AUDIENCES,
        "help": "Who the prototype is for: developer (default) or non-dev (task surface and OpenPencil off)",
    },
    "openpencil": {"type": "bool", "help": "Use the OpenPencil visual checkpoint (off by default)"},
    "taskfile": {"type": "object", "help": "Taskfile wiring: {\"enabled\": bool, \"include\": path}"},
}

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

    if "design_system" in data:
        errors.extend(validate_design_system(data.get("design_system")))

    return errors


def validate_design_system(block: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(block, dict):
        return ["'design_system' must be an object"]
    for key in DESIGN_SYSTEM_KEYS:
        value = block.get(key)
        if not _is_nonempty_str(value):
            errors.append(f"design_system is missing a non-empty string '{key}'")
    extra = set(block) - set(DESIGN_SYSTEM_KEYS)
    if extra:
        errors.append(f"design_system has unknown field(s): {', '.join(sorted(extra))}")
    sha = block.get("tokensSha256")
    if _is_nonempty_str(sha) and not HEX_SHA256.match(sha):
        errors.append("design_system 'tokensSha256' must be 64 lowercase hex characters")
    fidelity = block.get("fidelity")
    if _is_nonempty_str(fidelity) and fidelity not in DESIGN_SYSTEM_FIDELITIES:
        errors.append(
            f"design_system 'fidelity' must be one of {', '.join(DESIGN_SYSTEM_FIDELITIES)}, got {fidelity!r}"
        )
    for key in ("baseline", "tokens"):
        value = block.get(key)
        if _is_nonempty_str(value) and ABSOLUTE_PATH.match(value):
            errors.append(f"design_system '{key}' must be a repo-relative path, got {value!r}")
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


# ── design_system binding in flows.json ────────────────────────────────────
# Records the mifi design-system lock so drift is detectable. The CLI computes
# tokensSha256 from the promoted tokens file unless it is given explicitly.

def _ordered_manifest(data: dict[str, Any]) -> dict[str, Any]:
    ordered: dict[str, Any] = {}
    for key in ("schema_version", "title", "fidelity", "viewport", "design_system"):
        if key in data:
            ordered[key] = data[key]
    for key, value in data.items():
        if key not in ordered:
            ordered[key] = value
    return ordered


def cmd_set_design_system(args: argparse.Namespace) -> int:
    path = Path(args.file)
    data = load_manifest(path)
    tokens_sha = args.tokens_sha256
    if not tokens_sha:
        tokens_path = Path(args.tokens)
        if not tokens_path.exists():
            raise ValueError(
                f"Tokens file not found: {args.tokens} (run from the repo root or pass --tokens-sha256)"
            )
        tokens_sha = hashlib.sha256(tokens_path.read_bytes()).hexdigest()
    block = {
        "app": args.app,
        "appSlug": args.app_slug,
        "variant": args.variant,
        "baseline": args.baseline,
        "tokens": args.tokens,
        "tokensSha256": tokens_sha,
        "fidelity": args.fidelity,
    }
    errors = validate_design_system(block)
    if errors:
        raise ValueError("; ".join(errors))
    data["design_system"] = block
    data = _ordered_manifest(data)
    errors = validate_manifest(data)
    if errors:
        raise ValueError("; ".join(errors))
    save_manifest(path, data)
    print(
        f"Bound design system {args.app_slug}/{args.variant} (fidelity={args.fidelity}, "
        f"tokensSha256={tokens_sha[:12]}…) in {path}"
    )
    return 0


# ── prototypes/manifest.json (workspace layout) ────────────────────────────
# Shared envelope for the prototypes/ and design-system/ homes. Absent or
# "single-app" means the native flat shape; "multi-app" nests one folder per app.

def validate_workspace(data: dict[str, Any], root: Path | None = None) -> list[str]:
    errors: list[str] = []
    if data.get("schema_version") != WORKSPACE_SCHEMA_VERSION:
        errors.append(
            f"schema_version must be '{WORKSPACE_SCHEMA_VERSION}', got {data.get('schema_version')!r}"
        )
    layout = data.get("layout", "single-app")
    if layout not in VALID_LAYOUTS:
        errors.append(f"layout must be one of {', '.join(VALID_LAYOUTS)}, got {layout!r}")
        layout = "single-app"
    raw_apps = data.get("apps", [])
    if not isinstance(raw_apps, list):
        errors.append("'apps' must be a list")
        raw_apps = []
    if layout == "multi-app" and not raw_apps:
        errors.append("layout 'multi-app' requires a non-empty 'apps' list")

    seen: set[str] = set()
    declared: list[tuple[str, str]] = []
    for index, app in enumerate(raw_apps):
        if not isinstance(app, dict):
            errors.append(f"apps[{index}] must be an object")
            continue
        slug = app.get("slug")
        if not isinstance(slug, str) or not APP_SLUG_PATTERN.match(slug):
            errors.append(
                f"apps[{index}] 'slug' must be kebab-case matching {APP_SLUG_PATTERN.pattern}"
            )
        elif slug in seen:
            errors.append(f"Duplicate app slug '{slug}'")
        else:
            seen.add(slug)
        name = app.get("name")
        if not _is_nonempty_str(name):
            errors.append(f"apps[{index}] 'name' must be a non-empty string")
        rel = app.get("path", slug if isinstance(slug, str) else None)
        if rel is not None:
            if not _is_nonempty_str(rel):
                errors.append(f"apps[{index}] 'path' must be a non-empty string")
            else:
                rel_path = Path(rel)
                if rel_path.is_absolute() or ".." in rel_path.parts:
                    errors.append(f"apps[{index}] 'path' must stay inside the workspace root")
                elif isinstance(slug, str):
                    declared.append((slug, rel.replace("\\", "/").strip("/")))

    if layout == "multi-app" and root is not None and root.is_dir():
        for slug, rel in declared:
            folder = root / rel
            if not folder.is_dir():
                errors.append(f"app '{slug}' folder is missing: {root.name}/{rel}")
            elif not (folder / "flows.json").exists():
                errors.append(f"app '{slug}' folder has no flows.json: {root.name}/{rel}")
        declared_paths = {rel for _, rel in declared}
        for child in sorted(p for p in root.iterdir() if p.is_dir()):
            name = child.name
            if name in ("design-system",) or name in declared_paths:
                continue
            if (child / "flows.json").exists():
                errors.append(
                    f"undeclared app folder '{name}' holds a flows.json; "
                    "add it to manifest.json or set layout 'single-app'"
                )
    return errors


def cmd_validate_workspace(args: argparse.Namespace) -> int:
    if args.file:
        path = Path(args.file)
        root = path.parent
        if not path.exists():
            raise ValueError(f"Workspace manifest not found: {path}")
        data = load_manifest(path)
        note = ""
    else:
        root = Path(args.root)
        path = root / "manifest.json"
        if not path.exists():
            print(
                f"Valid workspace: no manifest.json under {root} (single-app flat layout)"
            )
            return 0
        data = load_manifest(path)
        note = ""
    errors = validate_workspace(data, root)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    layout = data.get("layout", "single-app")
    apps = data.get("apps", [])
    names = ", ".join(app.get("slug", "?") for app in apps if isinstance(app, dict))
    print(f"Valid workspace manifest{note}: layout={layout}, apps=[{names}]")
    return 0


# ── workflow.json ────────────────────────────────────────────────
# An app-level record of how the prototype workflow runs here. Absent means
# the defaults, so a repo that never opts in keeps working unchanged.

def resolve_workflow(data: dict[str, Any]) -> dict[str, Any]:
    """Return the effective workflow posture after applying the audience profile.

    The absent-key default is the developer posture (task surface and OpenPencil
    opt-ins as recorded). A non-dev audience always keeps the task surface and
    OpenPencil off, even when the capability keys are omitted.
    """
    audience = data.get("audience", WORKFLOW_DEFAULTS["audience"])
    taskfile = {**WORKFLOW_DEFAULTS["taskfile"], **(data.get("taskfile") or {})}
    openpencil = bool(data.get("openpencil", WORKFLOW_DEFAULTS["openpencil"]))
    if audience == "non-dev":
        taskfile["enabled"] = False
        openpencil = False
    return {"audience": audience, "openpencil": openpencil, "taskfile": taskfile}


def validate_workflow(data: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    if data.get("schema_version") != WORKFLOW_SCHEMA_VERSION:
        errors.append(
            f"schema_version must be '{WORKFLOW_SCHEMA_VERSION}', got {data.get('schema_version')!r}"
        )
    for key, rule in WORKFLOW_KEYS.items():
        if key not in data:
            continue
        value = data[key]
        if rule["type"] == "bool" and not isinstance(value, bool):
            errors.append(f"'{key}' must be true or false, got {value!r}")
        elif rule["type"] == "enum" and value not in rule["choices"]:
            errors.append(f"'{key}' must be one of {', '.join(rule['choices'])}, got {value!r}")
        elif rule["type"] == "object":
            if not isinstance(value, dict):
                errors.append(f"'{key}' must be an object, got {value!r}")
                continue
            extra = set(value) - {"enabled", "include"}
            if extra:
                errors.append(f"'{key}' has unknown field(s): {', '.join(sorted(extra))}")
            if "enabled" in value and not isinstance(value["enabled"], bool):
                errors.append(f"'{key}.enabled' must be true or false, got {value['enabled']!r}")
            if "include" in value and not (isinstance(value["include"], str) and value["include"].strip()):
                errors.append(f"'{key}.include' must be a non-empty string path")
    if data.get("audience") == "non-dev":
        if data.get("openpencil") is True:
            errors.append(
                "audience 'non-dev' keeps openpencil off; remove 'openpencil': true or set audience to 'developer'"
            )
        taskfile = data.get("taskfile")
        if isinstance(taskfile, dict) and taskfile.get("enabled") is True:
            errors.append(
                "audience 'non-dev' disables the task surface; remove 'taskfile.enabled': true or set audience to 'developer'"
            )
    return errors


def cmd_init_workflow(args: argparse.Namespace) -> int:
    path = Path(args.file)
    if path.exists() and not args.force:
        raise ValueError(f"Workflow manifest already exists: {path} (use --force to overwrite)")
    audience = args.audience or WORKFLOW_DEFAULTS["audience"]
    if audience == "non-dev" and args.openpencil:
        raise ValueError("--audience non-dev keeps OpenPencil off; drop --openpencil or use --audience developer")
    workflow: dict[str, Any] = {"schema_version": WORKFLOW_SCHEMA_VERSION}
    if audience != WORKFLOW_DEFAULTS["audience"]:
        workflow["audience"] = audience
    if args.openpencil:
        workflow["openpencil"] = True
    if audience == "non-dev":
        workflow["taskfile"] = {
            "enabled": False,
            "include": args.taskfile_include or WORKFLOW_DEFAULTS["taskfile"]["include"],
        }
    elif args.taskfile_include:
        workflow["taskfile"] = {"enabled": not args.no_taskfile, "include": args.taskfile_include}
    errors = validate_workflow(workflow)
    if errors:
        raise ValueError("; ".join(errors))
    save_manifest(path, workflow)
    resolved = resolve_workflow(workflow)
    print(
        f"Initialized {path} (audience={resolved['audience']}, openpencil={'on' if resolved['openpencil'] else 'off'}, "
        f"taskfile={resolved['taskfile']})"
    )
    return 0


def cmd_set_workflow(args: argparse.Namespace) -> int:
    """Set one key. A dotted key reaches into an object ('taskfile.enabled')."""
    path = Path(args.file)
    data = load_manifest(path)
    parts = args.key.split(".")
    if parts[0] not in WORKFLOW_KEYS:
        raise ValueError(f"Unknown workflow key '{parts[0]}'; known: {', '.join(WORKFLOW_KEYS)}")
    rule = WORKFLOW_KEYS[parts[0]]
    raw = args.value
    if rule["type"] == "bool":
        if raw.lower() not in ("true", "false"):
            raise ValueError(f"'{parts[0]}' takes true or false, got {raw!r}")
        value: Any = raw.lower() == "true"
    elif rule["type"] == "enum":
        choices = rule["choices"]
        if raw not in choices:
            raise ValueError(f"'{parts[0]}' must be one of {', '.join(choices)}, got {raw!r}")
        value = raw
    elif len(parts) == 1:
        raise ValueError(f"'{parts[0]}' is an object; set one of its fields, e.g. --key {parts[0]}.enabled")
    else:
        # The only nested switch is an enabled-style boolean; any other field is text.
        if parts[-1] == "enabled":
            if raw.lower() not in ("true", "false"):
                raise ValueError(f"'{args.key}' takes true or false, got {raw!r}")
            value = raw.lower() == "true"
        else:
            value = raw
    default = WORKFLOW_DEFAULTS.get(parts[0])
    if len(parts) == 1:
        data[parts[0]] = value
    else:
        target = data.get(parts[0])
        if not isinstance(target, dict):
            target = dict(default) if isinstance(default, dict) else {}
            if parts[0] == "taskfile" and data.get("audience") == "non-dev":
                target["enabled"] = False
            data[parts[0]] = target
        target[".".join(parts[1:])] = value
    if len(parts) == 1 and parts[0] == "audience" and value == "non-dev":
        # Switching to the non-dev profile records the consumer posture durably.
        if "openpencil" in data:
            data["openpencil"] = False
        taskfile = data.get("taskfile")
        if isinstance(taskfile, dict):
            taskfile["enabled"] = False
        elif "taskfile" not in data:
            data["taskfile"] = {**WORKFLOW_DEFAULTS["taskfile"], "enabled": False}
    errors = validate_workflow(data)
    if errors:
        raise ValueError("; ".join(errors))
    save_manifest(path, data)
    print(f"Set {args.key}={value!r} in {path}")
    return 0


def cmd_validate_workflow(args: argparse.Namespace) -> int:
    """Validate a workflow manifest, or report the defaults when it is absent:
       a repo that never opted in is valid."""
    path = Path(args.file)
    if not path.exists():
        data = {"schema_version": WORKFLOW_SCHEMA_VERSION, **WORKFLOW_DEFAULTS}
        note = " (absent: using defaults)"
    else:
        data = load_manifest(path)
        note = ""
    errors = validate_workflow(data)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    resolved = resolve_workflow(data)
    print(
        f"Valid workflow manifest{note}: audience={resolved['audience']}, "
        f"openpencil={'on' if resolved['openpencil'] else 'off'}, taskfile={resolved['taskfile']}"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Mutate and validate flows.json deterministically."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_init = sub.add_parser("init", help="Create a new flows.json")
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

    p_val = sub.add_parser("validate", help="Validate referential integrity of flows.json")
    p_val.add_argument("--file", required=True)
    p_val.set_defaults(func=cmd_validate)

    p_ds = sub.add_parser("set-design-system", help="Record the design-system lock binding in flows.json")
    p_ds.add_argument("--file", required=True)
    p_ds.add_argument("--app", required=True, help="Human-readable app name (e.g. Playground.Lifeline.V2)")
    p_ds.add_argument("--app-slug", required=True, help="App folder slug in the workspace manifest")
    p_ds.add_argument("--variant", required=True, help="Design-system variant (project) slug")
    p_ds.add_argument("--baseline", required=True, help="Repo-relative path to the durable MASTER.md")
    p_ds.add_argument("--tokens", required=True, help="Repo-relative path to the durable tokens.json")
    p_ds.add_argument("--tokens-sha256", default="", help="Hex SHA-256 of tokens.json (computed from --tokens when omitted)")
    p_ds.add_argument("--fidelity", choices=DESIGN_SYSTEM_FIDELITIES, default="mifi", help="Stage at lock (default: mifi)")
    p_ds.set_defaults(func=cmd_set_design_system)

    p_ws = sub.add_parser("validate-workspace", help="Validate prototypes/manifest.json and its app folders")
    p_ws.add_argument("--root", default="prototypes", help="Workspace root holding manifest.json (default: prototypes)")
    p_ws.add_argument("--file", default="", help="Path to a manifest.json (overrides --root for the file location)")
    p_ws.set_defaults(func=cmd_validate_workspace)

    p_winit = sub.add_parser("init-workflow", help="Create workflow.json (repo-level workflow settings)")
    p_winit.add_argument("--file", default="workflow.json")
    p_winit.add_argument("--audience", choices=WORKFLOW_AUDIENCES, default=None, help="Target audience: developer (default) or non-dev (task surface and OpenPencil off)")
    p_winit.add_argument("--openpencil", action="store_true", help="Opt in to the OpenPencil visual checkpoint")
    p_winit.add_argument("--taskfile-include", default="./taskfiles/proto.yml", help="Taskfile included by the root Taskfile.yml")
    p_winit.add_argument("--no-taskfile", action="store_true", help="Record that this repo has no Taskfile wiring")
    p_winit.add_argument("--force", action="store_true", help="Overwrite an existing workflow manifest")
    p_winit.set_defaults(func=cmd_init_workflow)

    p_wset = sub.add_parser("set-workflow", help="Set one key of workflow.json")
    p_wset.add_argument("--file", default="workflow.json")
    p_wset.add_argument("--key", required=True, help="A key, or a dotted key such as taskfile.enabled")
    p_wset.add_argument("--value", required=True)
    p_wset.set_defaults(func=cmd_set_workflow)

    p_wval = sub.add_parser("validate-workflow", help="Validate workflow.json (absent = defaults)")
    p_wval.add_argument("--file", default="workflow.json")
    p_wval.set_defaults(func=cmd_validate_workflow)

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
