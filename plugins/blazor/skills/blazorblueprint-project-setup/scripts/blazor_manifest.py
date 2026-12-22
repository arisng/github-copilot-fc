"""Shared reader for .blazor/manifest.json (Blazor plugin).

Every bundled skill and script reads its repo-specific facts from one
manifest instead of hardcoding a repository layout. Resolution order:

1. an explicit --manifest / manifest path,
2. $BLAZOR_MANIFEST,
3. .blazor/manifest.json found by walking up from the starting directory.

When no manifest exists, callers fall back to their own auto-detection and
the manifest-dependent checks are skipped (never failed). Unknown
componentLibrary values are treated as a generic Blazor app, so a new
library only needs a new section, not a new skill.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

MANIFEST_REL = Path(".blazor") / "manifest.json"
ENV_VAR = "BLAZOR_MANIFEST"

# Sections a manifest may carry. Missing sections fall back to defaults.
DEFAULTS = {
    "componentLibrary": {"name": "blazorblueprint"},
    "paths": {"features_roots": [], "tailwind": {}},
    "gates": {},
    "conventions": {"feature_first": True, "top_down_visibility": True},
    "attributes": {},
    "render_modes": {},
    "skills": {},
}


def find_manifest(start: Path | str = ".") -> Path | None:
    """Return the nearest manifest path from start upward, or None."""
    env = os.environ.get(ENV_VAR)
    if env:
        candidate = Path(env).expanduser()
        return candidate if candidate.exists() else None
    current = Path(start).resolve()
    for directory in (current, *current.parents):
        candidate = directory / MANIFEST_REL
        if candidate.is_file():
            return candidate
    return None


class Manifest:
    """Parsed manifest with defaults filled in."""

    def __init__(self, data: dict, path: Path | None = None):
        self.path = path
        self.root = path.parent.parent if path else None
        self.data = data

    def get(self, dotted: str, default=None):
        """Read a dotted key, e.g. get('paths.tailwind.input')."""
        node = self.data
        for key in dotted.split("."):
            if not isinstance(node, dict) or key not in node:
                return default
            node = node[key]
        return node

    def section(self, name: str) -> dict:
        value = self.data.get(name)
        return value if isinstance(value, dict) else DEFAULTS.get(name, {}).copy()

    @property
    def component_library(self) -> str:
        return self.get("componentLibrary.name", "blazorblueprint") or "blazorblueprint"

    @property
    def is_blueprint(self) -> bool:
        # Unknown libraries are generic: only BB-specific steps opt in.
        return self.component_library == "blazorblueprint"

    def path_value(self, key: str) -> Path | None:
        raw = self.get(f"paths.{key}")
        if not raw:
            return None
        candidate = Path(raw)
        return candidate if candidate.is_absolute() or self.root is None else self.root / candidate

    def gate(self, name: str) -> str | None:
        value = self.section("gates").get(name)
        return value if isinstance(value, str) else None

    def skill_enabled(self, name: str) -> bool:
        skills = self.section("skills")
        entry = skills.get(name)
        if isinstance(entry, dict):
            return bool(entry.get("enabled", True))
        return True

    def stale_entries(self) -> list[str]:
        """Manifest entries that no longer resolve. Warn, never fail."""
        if self.root is None:
            return []
        stale = []
        for key in ("host", "client"):
            value = self.path_value(key)
            if value is not None and not value.exists():
                stale.append(f"paths.{key} -> {value}")
        for name in self.section("gates"):
            command = self.gate(name)
            if command is None:
                stale.append(f"gates.{name} (not a command string)")
        tailwind = self.get("paths.tailwind.input")
        if tailwind and not (self.root / tailwind).exists():
            stale.append(f"paths.tailwind.input -> {tailwind}")
        return stale


def load(start: Path | str = ".", explicit: Path | None = None) -> Manifest | None:
    """Load the manifest for a repo, or None when there is none."""
    path = explicit or find_manifest(start)
    if path is None or not Path(path).is_file():
        return None
    return Manifest(json.loads(Path(path).read_text(encoding="utf-8")), Path(path))
