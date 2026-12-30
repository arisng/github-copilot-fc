#!/usr/bin/env python3
"""Verify that a repo's Taskfile wiring matches workflow.json.

The prototype workflow assumes the go-task CLI is installed on the machine and
that the repo exposes the prototype tasks through its root Taskfile.yml. This
checks the wiring instead of trusting it:

  1. workflow.json resolves (absent = defaults): in the single-app root, under
     prototypes/, or in every app declared by prototypes/manifest.json when
     layout is multi-app.
  2. When taskfile.enabled is true, the root Taskfile.yml includes the configured
     file, and that file exists and defines the required tasks.
  3. The binaries those tasks need are on PATH (task itself always, node for
     serve/stop via the serve.mjs helper, the sweep and the other node tasks,
     python for map:check's flow-map generator; openpencil only when it is
     enabled).

Usage (from the repo root, or anywhere with --root):
    python3 scripts/verify-taskfile.py [--root .] [--json]

Exit 0 when every check passes (or the taskfile is disabled), 1 on a failure.
It never edits anything: the fixes are printed as hints.
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from pathlib import Path
from typing import Any

WORKFLOW_FILE = "workflow.json"
WORKSPACE_MANIFEST = "prototypes/manifest.json"
TASKFILE = "Taskfile.yml"
DEFAULTS: dict[str, Any] = {"openpencil": False, "taskfile": {"enabled": True, "include": "./taskfiles/proto.yml"}}
# The tasks the prototype workflow relies on, and the binary each one needs.
REQUIRED_TASKS = {
    "serve": "node",
    "stop": "node",
    "sweep": "node",
}
OPTIONAL_TASKS = {
    "artifacts:check": "node",
    "map:check": "python",
    "capture": "node",
}
OPENPENCIL_TASKS = ("openpencil:lint",)


def _workflow_file(root: Path) -> Path:
    for candidate in (root / WORKFLOW_FILE, root / "prototypes" / WORKFLOW_FILE):
        if candidate.exists():
            return candidate
    return root / WORKFLOW_FILE


def load_workflow(root: Path) -> dict[str, Any]:
    path = _workflow_file(root)
    data: dict[str, Any] = {}
    if path.exists():
        data = json.loads(path.read_text(encoding="utf-8"))
    taskfile = {**DEFAULTS["taskfile"], **(data.get("taskfile") or {})}
    return {"openpencil": bool(data.get("openpencil", DEFAULTS["openpencil"])), "taskfile": taskfile}


def workflow_scopes(root: Path) -> list[tuple[str, dict[str, Any]]]:
    """Return (label, workflow) pairs for the single-app root or each multi-app app."""
    manifest = root / WORKSPACE_MANIFEST
    if manifest.exists():
        try:
            data = json.loads(manifest.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            data = {}
        if isinstance(data, dict) and data.get("layout") == "multi-app":
            scopes: list[tuple[str, dict[str, Any]]] = []
            for app in data.get("apps") or []:
                if not isinstance(app, dict):
                    continue
                rel = app.get("path") or app.get("slug")
                if not isinstance(rel, str) or not rel.strip():
                    continue
                scopes.append((rel, load_workflow(root / "prototypes" / rel)))
            if scopes:
                return scopes
    return [("", load_workflow(root))]


def included_files(taskfile_text: str) -> list[str]:
    """The paths under the Taskfile's `includes:` block (2-space indented keys)."""
    paths: list[str] = []
    in_includes = False
    for line in taskfile_text.splitlines():
        if re.match(r"^includes:\s*$", line):
            in_includes = True
            continue
        if in_includes:
            if line.strip() and not line.startswith((" ", "\t")):
                break  # the next top-level key ends the block
            m = re.match(r"^\s+[\w.-]+:\s*(\S+)\s*$", line)
            if m:
                paths.append(m.group(1).strip("'\""))
    return paths


def defined_tasks(taskfile_text: str) -> set[str]:
    """Task names declared under `tasks:` (namespace-prefixed when included)."""
    return set(re.findall(r"^\s{2}([A-Za-z0-9_:-]+):\s*$", taskfile_text, re.MULTILINE))


def verify(root: Path) -> tuple[list[str], list[str]]:
    failures: list[str] = []
    passes: list[str] = []
    scopes = workflow_scopes(root)
    multi = scopes[0][0] != ""
    for label, wf in scopes:
        prefix = f"[{label}] " if multi else ""
        passes.append(
            f"{prefix}workflow: openpencil={'on' if wf['openpencil'] else 'off'}, taskfile={wf['taskfile']}"
        )

    enabled = [(label, wf) for label, wf in scopes if wf["taskfile"]["enabled"]]
    if not enabled:
        passes.append("taskfile: disabled in the workflow manifest, nothing to verify")
        return passes, failures

    taskfile_path = root / TASKFILE
    if not taskfile_path.exists():
        failures.append(f"taskfile: {TASKFILE} is missing; create it or set taskfile.enabled=false")
        return passes, failures

    includes = included_files(taskfile_path.read_text(encoding="utf-8"))
    needed_includes: list[str] = []
    for _, wf in enabled:
        include = wf["taskfile"]["include"]
        if include not in needed_includes:
            needed_includes.append(include)

    tasks_by_include: dict[str, set[str]] = {}
    for include in needed_includes:
        if include not in includes:
            failures.append(
                f"taskfile: {TASKFILE} does not include {include} (found: {', '.join(includes) or 'none'})"
            )
            continue
        passes.append(f"taskfile: {TASKFILE} includes {include}")
        include_path = (root / include).resolve()
        if not include_path.exists():
            failures.append(f"taskfile: included file {include} does not exist")
            continue
        tasks = defined_tasks(include_path.read_text(encoding="utf-8"))
        tasks_by_include[include] = tasks
        before = len(failures)
        for name in REQUIRED_TASKS:
            if name not in tasks:
                failures.append(f"taskfile: {include} does not define the required task '{name}'")
        for name in OPTIONAL_TASKS:
            if name not in tasks:
                failures.append(
                    f"taskfile: {include} does not define the task '{name}' (expected for this setup)"
                )
        for _, wf in enabled:
            if wf["taskfile"]["include"] == include and wf["openpencil"]:
                for name in OPENPENCIL_TASKS:
                    if name not in tasks:
                        failures.append(
                            f"taskfile: {include} does not define the task '{name}' (expected for this setup)"
                        )
        if len(failures) == before:
            passes.append(f"taskfile: {len(tasks)} task(s) defined in {include}")

    # The binaries the defined tasks invoke, plus task itself.
    needed = {"task"}
    all_tasks = set().union(*tasks_by_include.values()) if tasks_by_include else set()
    for name, binary in list(REQUIRED_TASKS.items()) + list(OPTIONAL_TASKS.items()):
        if name in all_tasks:
            needed.add(binary)
    if any(wf["openpencil"] for _, wf in enabled):
        needed.add("openpencil")
    for binary in sorted(needed):
        found = shutil.which(binary)
        if found:
            passes.append(f"binary: {binary} -> {found}")
        else:
            failures.append(f"binary: {binary} is not on PATH")
    return passes, failures


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify the Taskfile wiring of the prototype workflow.")
    ap.add_argument("--root", default=".", help="Repository root (default: the current directory)")
    ap.add_argument("--json", action="store_true", help="Machine-readable summary")
    args = ap.parse_args()
    passes, failures = verify(Path(args.root).resolve())
    if args.json:
        print(json.dumps({"ok": not failures, "passes": passes, "failures": failures}, indent=2))
    else:
        for line in passes:
            print(f"OK   {line}")
        for line in failures:
            print(f"FAIL {line}")
        print("Taskfile wiring verified" if not failures else f"{len(failures)} problem(s); fix them and re-run")
    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(main())
