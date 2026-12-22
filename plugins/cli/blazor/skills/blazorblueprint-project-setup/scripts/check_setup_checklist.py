#!/usr/bin/env python3
"""Validate a BlazorBlueprint project setup against setup-checklist.json.

The checklist is the single source of truth: each item carries a machine
check that this script executes, or a manual note it only renders.

    python check_setup_checklist.py                  # every item
    python check_setup_checklist.py --level quick    # skip the slow gates
    python check_setup_checklist.py --format md      # readable checklist
    python check_setup_checklist.py --format json    # machine-readable report

Item-level check types: glob_exists, file_exists, file_contains,
file_not_contains, mtime_fresh, git_tracked, gitignored, sources_resolve,
source_covers, taskfile_task, regex_order, path_absent, paired_contains,
git_config, component_imports, command, manual.

Exit code: 0 when no item fails, 1 otherwise. Warnings (severity "warn")
are reported but never fail the run.

Placeholders resolved from the project root: {root} {host} {client}
{host_csproj}. The host is the project owning wwwroot/css/app-input.css;
the client is the sibling directory named <HostName>.Client.
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

LEVELS = ("quick", "gates", "manual")
SEVERITY_MARKS = {"error": "FAIL", "warn": "WARN"}


# --- project discovery ------------------------------------------------------


class Project:
    def __init__(self, root: Path, manifest=None):
        self.root = root
        self.manifest = manifest
        declared_host = manifest.path_value("host") if manifest else None
        if declared_host and declared_host.is_dir():
            self.host = declared_host
        else:
            candidates = sorted(
                p
                for p in root.rglob("app-input.css")
                if "bin" not in p.parts and "obj" not in p.parts and "node_modules" not in p.parts
            )
            if candidates:
                self.host = candidates[0].parents[2]
            else:
                # No Tailwind yet: fall back to the first web project so the
                # checklist can report the missing build instead of aborting.
                csprojs = sorted(
                    p
                    for p in root.glob("**/*.csproj")
                    if "bin" not in p.parts and "obj" not in p.parts
                )
                if not csprojs:
                    raise SystemExit(f"No Blazor project (.csproj or app-input.css) found under {root}")
                self.host = csprojs[0].parent
        csprojs = sorted(self.host.glob("*.csproj"))
        self.host_csproj = csprojs[0] if csprojs else self.host / "missing.csproj"
        declared_client = manifest.path_value("client") if manifest else None
        if declared_client and declared_client.is_dir():
            self.client = declared_client
        else:
            # The client project is named after the host project, not its folder,
            # and the template nests it inside the host folder (<Host>/<Name>.Client).
            client_name = f"{self.host_csproj.stem}.Client"
            nested = self.host / client_name
            self.client = nested if nested.is_dir() else self.host.parent / client_name

    def resolve(self, value: str):
        if not isinstance(value, str):
            return value
        for key, path in (
            ("{root}", self.root),
            ("{host_csproj}", self.host_csproj),
            ("{client}", self.client),
            ("{host}", self.host),
        ):
            value = value.replace(key, str(path))
        return value

    def path(self, value: str) -> Path:
        return Path(self.resolve(value))


# --- check implementations --------------------------------------------------
# Each returns (status, detail) where status is one of
# "pass", "fail", "warn", "manual".


def _read(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def _task_body(taskfile: Path, name: str) -> str | None:
    if not taskfile.exists():
        return None
    body, inside = [], False
    for line in _read(taskfile).splitlines():
        if re.match(rf"^  {re.escape(name)}:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^  \S", line):
            break
        if inside:
            body.append(line)
    return "\n".join(body) if body else None


def _git(project: Project, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", str(project.root), *args],
        capture_output=True,
        text=True,
        check=False,
    )


def check_glob_exists(project: Project, spec: dict) -> tuple[str, str]:
    matches = sorted(project.root.glob(project.resolve(spec["pattern"])))
    if matches:
        return "pass", f"{len(matches)} match(es), first: {matches[0].relative_to(project.root)}"
    return "fail", f"no path matches {spec['pattern']}"


def check_file_exists(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    return ("pass", f"{path} exists") if path.exists() else ("fail", f"missing {path}")


def check_file_contains(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    if re.search(spec["regex"], _read(path)):
        return "pass", f"/{spec['regex']}/ found in {path.name}"
    return "fail", f"/{spec['regex']}/ not found in {path.name}"


def check_file_not_contains(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    match = re.search(spec["regex"], _read(path))
    if match:
        return "fail", f"unexpected match {match.group(0)!r} in {path.name}"
    return "pass", f"no /{spec['regex']}/ in {path.name}"


def check_mtime_fresh(project: Project, spec: dict) -> tuple[str, str]:
    path, reference = project.path(spec["path"]), project.path(spec["reference"])
    if not path.exists():
        return "fail", f"missing {path} - run `task css`"
    if not reference.exists():
        return "warn", f"reference {reference} missing, freshness not checkable"
    if path.stat().st_mtime >= reference.stat().st_mtime:
        return "pass", f"{path.name} is newer than {reference.name}"
    return "fail", f"{path.name} is OLDER than {reference.name} - run `task css`"


def check_git_tracked(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    rel = path.relative_to(project.root).as_posix()
    result = _git(project, "ls-files", "--error-unmatch", rel)
    return ("pass", f"{rel} is tracked") if result.returncode == 0 else (
        "fail",
        f"{rel} is not tracked - commit the compiled CSS",
    )


def check_gitignored(project: Project, spec: dict) -> tuple[str, str]:
    # Directory-style patterns (node_modules/) only match with a trailing slash
    # when the directory does not exist yet, so try both forms.
    for candidate in (spec["path"], spec["path"].rstrip("/") + "/"):
        if _git(project, "check-ignore", "-q", candidate).returncode == 0:
            return "pass", f"{spec['path']} is ignored"
    return "fail", f"{spec['path']} is not gitignored"


def check_sources_resolve(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    broken = []
    for raw in re.findall(r"@source\s+\"([^\"]+)\"", _read(path)):
        target = (path.parent / raw).resolve()
        exists = (
            bool(list(target.parent.glob(target.name)))
            if any(ch in raw for ch in "*?[")
            else target.exists()
        )
        if not exists:
            broken.append(raw)
    if broken:
        return "fail", f"unresolved @source: {', '.join(broken)}"
    return "pass", "every @source resolves"


def check_source_covers(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    target = project.path(spec["target"]).resolve()
    for raw in re.findall(r"@source\s+\"([^\"]+)\"", _read(path)):
        resolved = (path.parent / raw).resolve()
        # The entry must live inside the client project (folder, file, or glob).
        if resolved == target or resolved.is_relative_to(target):
            return "pass", f"@source \"{raw}\" scans {target.name}"
    return "fail", f"no @source entry scans the client project ({target.name})"


def check_taskfile_task(project: Project, spec: dict) -> tuple[str, str]:
    body = _task_body(project.root / "Taskfile.yml", spec["task"])
    if body is None:
        return "fail", f"Taskfile has no `{spec['task']}` task"
    if "includes" in spec and spec["includes"] not in body:
        return "fail", f"`{spec['task']}` does not invoke {spec['includes']}"
    if "dir" in spec:
        expected = project.resolve(spec["dir"])
        match = re.search(r"^\s+dir:\s*(\S+)\s*$", body, re.MULTILINE)
        if not match:
            return "warn", f"`{spec['task']}` has no dir: - verify it runs in {expected}"
        declared = (project.root / match.group(1)).resolve()
        if declared != Path(expected).resolve():
            return "fail", f"`{spec['task']}` runs in {declared}, expected {expected}"
    return "pass", f"`{spec['task']}` task is wired"


def check_regex_order(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    text = _read(path)
    first, second = re.search(spec["first"], text), re.search(spec["second"], text)
    if not first or not second:
        missing = spec["first"] if not first else spec["second"]
        return "fail", f"/{missing}/ not found in {path.name}"
    if first.start() < second.start():
        return "pass", f"{spec['first']} loads before {spec['second']}"
    return "fail", f"{spec['second']} loads before {spec['first']}"


def check_path_absent(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    razor = list(path.rglob("*.razor")) if path.exists() else []
    if not path.exists():
        return "pass", f"{path.name}/ does not exist"
    return "fail", f"{path} exists with {len(razor)} razor file(s) - move them to Features/"


def check_paired_contains(project: Project, spec: dict) -> tuple[str, str]:
    path = project.path(spec["path"])
    if not path.exists():
        return "fail", f"missing {path}"
    text = _read(path)
    has_if, has_then = spec["if"] in text, spec["then"] in text
    if has_if and has_then:
        return "pass", f"{spec['if']} paired with {spec['then']}"
    if not has_if and not has_then:
        return "pass", f"neither {spec['if']} nor {spec['then']} (mode does not need WASM)"
    return "fail", f"{spec['if'] if has_if else spec['then']} is registered without its pair"


def check_git_config(project: Project, spec: dict) -> tuple[str, str]:
    result = _git(project, "config", "--get", spec["key"])
    value = result.stdout.strip()
    if result.returncode == 0 and value == spec["equals"]:
        return "pass", f"{spec['key']} = {value}"
    return "warn", f"{spec['key']} is {value or 'unset'}, expected {spec['equals']}"


def check_component_imports(project: Project, spec: dict) -> tuple[str, str]:
    base = project.path(spec["path"])
    missing = []
    for components in base.rglob("Features/**/Components"):
        if "bin" in components.parts or "obj" in components.parts:
            continue
        imports = components.parent / "_Imports.razor"
        namespace = f"{components.parent.name}.Components"
        if not imports.exists() or namespace not in _read(imports):
            missing.append(str(components.relative_to(base)))
    if missing:
        return "fail", f"feature _Imports.razor missing namespace for: {', '.join(missing)}"
    return "pass", "every Features/*/Components folder is imported"


def check_command(project: Project, spec: dict) -> tuple[str, str]:
    command = project.resolve(spec["command"])
    gate = spec.get("gate_name")
    manifest = project.manifest
    if gate and manifest:
        declared = manifest.gate(gate)
        if declared is None:
            return "skip", f"manifest declares no `{gate}` gate - skipped"
        command = declared
    try:
        result = subprocess.run(
            command,
            shell=True,
            cwd=project.root,
            capture_output=True,
            text=True,
            timeout=900,
        )
    except subprocess.TimeoutExpired:
        return "fail", f"timed out: {command}"
    if result.returncode == 0:
        return "pass", f"exit 0: {command}"
    tail = (result.stdout + result.stderr).strip().splitlines()[-3:]
    return "fail", f"exit {result.returncode}: {command} | {' / '.join(tail)}"


def check_manual(project: Project, spec: dict) -> tuple[str, str]:
    return "manual", spec.get("note", "review by hand")


CHECKS = {
    "glob_exists": check_glob_exists,
    "file_exists": check_file_exists,
    "file_contains": check_file_contains,
    "file_not_contains": check_file_not_contains,
    "mtime_fresh": check_mtime_fresh,
    "git_tracked": check_git_tracked,
    "gitignored": check_gitignored,
    "sources_resolve": check_sources_resolve,
    "source_covers": check_source_covers,
    "taskfile_task": check_taskfile_task,
    "regex_order": check_regex_order,
    "path_absent": check_path_absent,
    "paired_contains": check_paired_contains,
    "git_config": check_git_config,
    "component_imports": check_component_imports,
    "command": check_command,
    "manual": check_manual,
}


# --- reporting --------------------------------------------------------------

MARK = {"pass": "PASS", "fail": "FAIL", "warn": "WARN", "manual": "TODO", "skip": "SKIP"}


def run(project: Project, checklist: dict, level: str) -> list[dict]:
    order = LEVELS.index(level)
    results = []
    for item in checklist["items"]:
        base = {k: item[k] for k in ("id", "group", "aspect", "requirement", "gate")}
        if LEVELS.index(item["level"]) > order:
            results.append({**base, "status": "skip", "detail": f"level {item['level']} not requested"})
            continue
        kind = item["check"]["type"]
        status, detail = CHECKS[kind](project, item["check"])
        if item["check"]["type"] != "manual" and item.get("severity") == "warn" and status == "fail":
            status = "warn"
        results.append({**base, "status": status, "detail": detail})
    return results


def render_text(results: list[dict], groups: dict) -> None:
    current = None
    for result in results:
        if result["group"] != current:
            current = result["group"]
            print(f"\n[{current}] {groups[current]}")
        print(f"  {MARK[result['status']]:<4} {result['id']}  {result['aspect']}")
        if result["status"] in ("fail", "warn", "manual"):
            print(f"       {result['detail']}")


def render_markdown(results: list[dict], checklist: dict) -> None:
    groups = {group["id"]: group for group in checklist["groups"]}
    current = None
    for result in results:
        if result["group"] != current:
            current = result["group"]
            group = groups[current]
            print(f"\n## {group['id']} - {group['title']} ({group['step']})\n")
            print("| Done | ID | Aspect | Requirement | Gate |")
            print("|---|---|---|---|---|")
        mark = "x" if result["status"] == "pass" else " "
        print(
            f"| [{mark}] | {result['id']} | {result['aspect']} "
            f"| {result['requirement']} | {result['gate']} |"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default=".")
    parser.add_argument("--project-root", default=None, help="Project scanned by the checklist (default: --root)")
    parser.add_argument("--manifest", default=None, help=".blazor/manifest.json (default: auto-discovered)")
    parser.add_argument("--checklist", default=None)
    parser.add_argument("--level", choices=LEVELS, default="gates")
    parser.add_argument("--format", choices=("text", "md", "json"), default="text")
    args = parser.parse_args()

    project_root = Path(args.project_root or args.root).resolve()
    manifest = None
    manifest_path = Path(args.manifest) if args.manifest else project_root / ".blazor" / "manifest.json"
    if manifest_path.is_file():
        from blazor_manifest import Manifest

        manifest = Manifest(json.loads(manifest_path.read_text(encoding="utf-8")), manifest_path)
        for stale in manifest.stale_entries():
            print(f"[warn] stale manifest entry: {stale}")
    project = Project(project_root, manifest)
    checklist_path = (
        Path(args.checklist)
        if args.checklist
        else Path(__file__).resolve().parent.parent / "references" / "setup-checklist.json"
    )
    checklist = json.loads(checklist_path.read_text(encoding="utf-8"))
    results = run(project, checklist, args.level)

    if args.format == "json":
        print(json.dumps(results, indent=2))
    elif args.format == "md":
        render_markdown(results, checklist)
    else:
        groups = {group["id"]: f"{group['title']} ({group['step']})" for group in checklist["groups"]}
        print(f"Project: host={project.host} client={project.client}")
        render_text(results, groups)

    counts = {status: sum(1 for r in results if r["status"] == status) for status in MARK}
    fails = counts["fail"]
    print(
        f"\nPASS {counts['pass']}  FAIL {fails}  WARN {counts['warn']}  "
        f"TODO {counts['manual']}  SKIP {counts['skip']}"
    )
    print("VERDICT:", "GREEN" if fails == 0 else "RED")
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
