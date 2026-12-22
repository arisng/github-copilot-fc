#!/usr/bin/env python3
"""Verify the Tailwind build wiring of a BlazorBlueprint project.

A BlazorBlueprint template project ships a hand-written Tailwind input
(wwwroot/css/app-input.css) and a generated wwwroot/css/app.css, but no build
step that regenerates the output. This checker reports the integration points
that are wired, missing, or stale so the setup procedure can be verified
instead of eyeballed.

Exit code: 0 when every required point is wired and the output is fresh,
1 when anything is missing or stale.

Usage:
    python check_tailwind_setup.py [--root PATH] [--input REL] [--output REL]
"""

import argparse
import re
import sys
from pathlib import Path


def find_project(root: Path) -> Path:
    """Return the Blazor host project directory (the one holding wwwroot/)."""
    candidates = sorted(
        p for p in root.rglob("app-input.css") if "bin" not in p.parts and "obj" not in p.parts
    )
    if not candidates:
        raise SystemExit(f"No app-input.css found under {root}")
    # app-input.css lives in <project>/wwwroot/css; prefer the shallowest match.
    return candidates[0].parents[2]


def source_targets(input_css: Path) -> list[tuple[str, Path, bool]]:
    """Resolve every @source entry to (raw, resolved, exists).

    Entries may be a folder, a single file, or a glob such as ``*.razor``;
    a glob is checked by expanding it against its parent directory.
    """
    targets = []
    for match in re.finditer(r"@source\s+\"([^\"]+)\"", input_css.read_text(encoding="utf-8")):
        raw = match.group(1)
        resolved = (input_css.parent / raw).resolve()
        if any(ch in raw for ch in "*?["):
            exists = bool(list(resolved.parent.glob(resolved.name)))
        else:
            exists = resolved.exists()
        targets.append((raw, resolved, exists))
    return targets


def taskfile_task(taskfile: Path, name: str) -> str | None:
    """Return the body of a Taskfile task, or None when the task is absent."""
    if not taskfile.exists():
        return None
    text = taskfile.read_text(encoding="utf-8")
    lines = text.splitlines()
    body, inside = [], False
    for line in lines:
        if re.match(rf"^  {re.escape(name)}:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^  \S", line):
            break
        if inside:
            body.append(line)
    return "\n".join(body) if body else None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".")
    parser.add_argument("--input", default="wwwroot/css/app-input.css")
    parser.add_argument("--output", default="wwwroot/css/app.css")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    project = find_project(root)
    input_css = project / args.input
    output_css = project / args.output
    taskfile = root / "Taskfile.yml"

    problems, ok = [], []

    if output_css.exists() and output_css.stat().st_mtime >= input_css.stat().st_mtime:
        ok.append("app.css is up to date with app-input.css")
    elif output_css.exists():
        problems.append("app.css is OLDER than app-input.css - run `task css`")
    else:
        problems.append(f"missing build output {output_css.relative_to(root)} - run `task css`")

    for raw, target, exists in source_targets(input_css):
        if exists:
            ok.append(f"@source ok: {raw} -> {target}")
        else:
            problems.append(f"@source points at a missing path: {raw} -> {target}")

    css_task = taskfile_task(taskfile, "css")
    if css_task is None:
        problems.append("Taskfile has no `css` task - the Tailwind build is not wired")
    elif "tailwindcss" not in css_task:
        problems.append("Taskfile `css` task exists but does not invoke the tailwindcss CLI")
    else:
        ok.append("Taskfile `css` task invokes the tailwindcss CLI")

    for line in ok:
        print(f"  OK   {line}")
    for line in problems:
        print(f"  FAIL {line}")

    print("VERDICT:", "GREEN" if not problems else "RED")
    return 0 if not problems else 1


if __name__ == "__main__":
    sys.exit(main())
