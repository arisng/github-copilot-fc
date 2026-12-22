#!/usr/bin/env python3
"""Build the Blazor skill index and coverage report.

Scans four skill sources (repo .github/skills/, user ~/.agents/skills,
installed Copilot plugins under ~/.copilot/installed-plugins — e.g.
dotnet-blazor:* from dotnet-agent-skills and ab-* from the AgentBlazor
plugin — and extra session skills supplied as JSON). Only Blazor-relevant
skills enter the index: those explicitly mapped via overrides or whose
name/description matches a blazor_marker in taxonomy.json; everything
else is excluded (counted in the JSON, hidden from the markdown).
Classifies each skill against the Blazor aspect taxonomy, scans the repo
for aspect signals, and writes to <skill>/index/:

  skill-index.json      machine-readable index
  skill-index.md        human-readable skill catalog
  coverage-report.md    per-aspect coverage with missing-skill advice

Usage:
  python build_skill_index.py [--repo-root PATH] [--plugins-json PATH]
                              [--plugins-root PATH | --no-plugins-root]
                              [--out DIR] [--user-skills-dir PATH]

Plugins JSON format (fallback for session-only skills not on disk):
[{"name": "...", "description": "..."}]
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

SKIP_DIRS = {"bin", "obj", ".git", ".task", "node_modules", ".vs", ".idea", "publish", "artifacts"}
SCAN_SUFFIXES = {".csproj", ".cs", ".razor", ".yml", ".yaml", ".css"}
MAX_FILE_BYTES = 1_000_000
MAX_SIGNAL_FILES = 5  # per aspect, in the markdown report

# A skill is only fuzzy-classified if its name/description contains at least
# one of these .NET/web anchor terms; prevents unrelated skills (git, brand,
# docs...) from matching generic aspect keywords. Extend when adopting a new
# ecosystem. Exact skill_overrides bypass this guard.
ANCHORS = (
    "blazor", "razor", ".net", "dotnet", "asp.net", "c#", "csharp", "wasm",
    "webassembly", "mudblazor", "bunit", "xunit", "nunit", "mstest", "nuget",
    "aspire", "signalr", "agentblazor", "entity framework", "ef core",
    "tailwind", "docker", "kubernetes", "azure", "javascript", "typescript",
    "html", "css", "api", "web api", "webapp",
)
_WORD_KW = re.compile(r"^[a-z0-9]+$")


def load_taxonomy(script_dir: Path) -> dict:
    path = script_dir / "taxonomy.json"
    if not path.exists():
        sys.exit(f"taxonomy.json not found next to script: {path}")
    return json.loads(path.read_text(encoding="utf-8"))


def find_repo_root(start: Path) -> Path:
    for cand in (start, *start.parents):
        if (cand / ".git").exists() or (cand / "Taskfile.yml").exists():
            return cand
    return start


def _frontmatter_value(fm: str, key: str) -> str:
    """Extract a scalar or folded/literal (>, |) YAML value from frontmatter."""
    m = re.search(rf"^{key}:\s*(.*)$", fm, re.M)
    if not m:
        return ""
    inline = m.group(1).strip().strip("\"'")
    if inline in (">", ">-", "|", "|-"):
        # Folded/literal scalar: collect following indented lines; blank lines
        # are part of the block, a non-indented line (e.g. ---) ends it.
        rest = fm[m.end():].splitlines()
        collected: list[str] = []
        for line in rest:
            if not line.strip():
                collected.append("")
                continue
            if not line[:1].isspace():
                break
            collected.append(line.strip())
        return " ".join(collected).strip().strip("\"'")
    return inline


def parse_frontmatter(skill_md: Path) -> tuple[str, str]:
    try:
        text = skill_md.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return skill_md.parent.name, ""
    m = re.match(r"^---\s*\n(.*?)\n---", text, re.DOTALL)
    if not m:
        return skill_md.parent.name, ""
    fm = m.group(1)
    name = _frontmatter_value(fm, "name") or skill_md.parent.name
    desc = _frontmatter_value(fm, "description")
    return name, desc


def collect_dir_skills(skills_dir: Path, source: str, repo_root: Path) -> list[dict]:
    out: list[dict] = []
    if not skills_dir.is_dir():
        return out
    for skill_md in sorted(skills_dir.glob("*/SKILL.md")):
        name, desc = parse_frontmatter(skill_md)
        try:
            location = str(skill_md.parent.relative_to(repo_root).as_posix())
        except ValueError:
            location = str(skill_md.parent)
        out.append({"name": name, "description": desc, "source": source, "location": location})
    return out


def collect_plugin_skills(plugins_json: Path | None) -> list[dict]:
    if plugins_json is None:
        return []
    if not plugins_json.exists():
        print(f"warning: plugins json not found: {plugins_json}", file=sys.stderr)
        return []
    data = json.loads(plugins_json.read_text(encoding="utf-8"))
    return [
        {"name": e.get("name", ""), "description": e.get("description", ""), "source": "plugin", "location": "session plugin"}
        for e in data
        if e.get("name")
    ]


def collect_installed_plugin_skills(plugins_root: Path) -> list[dict]:
    """Scan installed Copilot plugins for `skills/<name>/SKILL.md` directories.

    Finds e.g. dotnet-agent-skills/dotnet-blazor/skills/* (the dotnet-blazor:*
    session skills) and agentblazor/agentblazor-skills/skills/ab-*.
    """
    out: list[dict] = []
    if not plugins_root.is_dir():
        return out
    for plugin_dir in sorted(plugins_root.iterdir()):
        if not plugin_dir.is_dir():
            continue
        queue: list[tuple[Path, int]] = [(plugin_dir, 0)]
        while queue:
            d, depth = queue.pop(0)
            if depth > 4:
                continue
            try:
                children = sorted(d.iterdir())
            except OSError:
                continue
            for c in children:
                if not c.is_dir() or c.name in SKIP_DIRS:
                    continue
                if c.name.startswith(".") and c.name != ".github":
                    continue
                if c.name == "skills":
                    for skill_md in sorted(c.glob("*/SKILL.md")):
                        name, desc = parse_frontmatter(skill_md)
                        try:
                            loc = str(skill_md.parent.relative_to(plugins_root).as_posix())
                        except ValueError:
                            loc = str(skill_md.parent)
                        out.append({"name": name, "description": desc, "source": "plugin", "location": loc})
                else:
                    queue.append((c, depth + 1))
    return out


def _keyword_count(kw: str, text: str) -> int:
    """Count keyword hits with word-boundary matching to avoid 'ui' in 'guide'."""
    if _WORD_KW.match(kw):
        return len(re.findall(rf"\b{re.escape(kw)}\b", text))
    return text.count(kw)


def _prefix_override(name: str, prefix_overrides: dict) -> list[str] | None:
    for prefix, aspects_list in prefix_overrides.items():
        if name.startswith(prefix):
            return aspects_list
    return None


def is_blazor_relevant(skill: dict, markers: list[str], overrides: dict, prefix_overrides: dict) -> bool:
    """Membership gate: only Blazor-relevant skills enter the index.

    Relevant = explicitly mapped (exact or prefix override) OR name/description
    matches a Blazor marker. Everything else discovered on disk is excluded
    (still counted in skill-index.json under excluded_skills).
    """
    if skill["name"] in overrides or _prefix_override(skill["name"], prefix_overrides):
        return True
    probe = f"{skill['name'].lower()} {skill['description'].lower()}"
    return any(_keyword_count(m, probe) for m in markers)


def _annotation_for(name: str, annotations: dict) -> str:
    """Exact-name match wins; otherwise longest matching prefix key ends with '-'."""
    if name in annotations:
        return annotations[name]
    best_key = ""
    for key in annotations:
        if key.endswith("-") and name.startswith(key) and len(key) > len(best_key):
            best_key = key
    return annotations.get(best_key, "") if best_key else ""


def classify(skill: dict, aspects: list[dict], overrides: dict, prefix_overrides: dict | None = None) -> tuple[str | None, list[str], float]:
    """Return (primary_aspect, all_aspects, confidence)."""
    name = skill["name"].lower()
    desc = skill["description"].lower()
    aspect_ids = {x["id"] for x in aspects}
    override_hits = overrides.get(skill["name"])
    if override_hits is None and prefix_overrides:
        override_hits = _prefix_override(skill["name"], prefix_overrides)
    if override_hits:
        hits = [a for a in override_hits if a in aspect_ids]
        if hits:
            return hits[0], hits, 1.0
    # Anchor gate: only fuzzy-classify skills that look .NET/web related.
    probe = f"{name} {desc}"
    if not any(_keyword_count(a, probe) for a in ANCHORS):
        return None, [], 0.0
    scores: dict[str, float] = {}
    for a in aspects:
        s = 0.0
        for kw in a.get("skill_keywords", []):
            kw = kw.lower()
            if _keyword_count(kw, name):
                s += 3
            elif _keyword_count(kw, desc):
                s += 1
        if s:
            scores[a["id"]] = s
    if not scores:
        return None, [], 0.0
    best = max(scores.values())
    top = sorted(aid for aid, s in scores.items() if s == best)
    # Secondary memberships must clear max(2, half the primary's score):
    # one incidental description keyword must not claim aspect coverage.
    floor = max(2, -(-best // 2))
    kept = sorted(aid for aid, s in scores.items() if s == best or s >= floor)
    return top[0], kept, min(1.0, best / 6.0)


def iter_repo_files(root: Path):
    for p in root.rglob("*"):
        if not p.is_file():
            continue
        if any(part in SKIP_DIRS for part in p.parts):
            continue
        if p.suffix.lower() in SCAN_SUFFIXES or p.name.startswith("Dockerfile"):
            yield p


def scan_repo(root: Path, aspects: list[dict]) -> dict[str, list[str]]:
    found: dict[str, list[str]] = {a["id"]: [] for a in aspects}
    for f in iter_repo_files(root):
        try:
            if f.stat().st_size > MAX_FILE_BYTES:
                continue
            text = f.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        rel = f.relative_to(root).as_posix()
        low = text.lower()
        for a in aspects:
            for sig in a.get("repo_signals", []):
                if sig.lower() in low:
                    found[a["id"]].append(f"{rel} [{sig}]")
    return found


def gap_advice(aspect: dict) -> str:
    rec = aspect.get("recommend", "either")
    name = aspect["id"]
    if rec == "repo":
        return f"Implement a repo-level skill under `.github/skills/` (e.g. `.github/skills/{name}/`) capturing this project's conventions."
    if rec == "user":
        return f"Install a user-level skill under `~/.agents/skills/` covering {aspect['name'].lower()} general technique."
    return (f"Implement a repo-level skill under `.github/skills/` for project conventions, or install a user-level "
            f"skill for general {aspect['name'].lower()} technique.")


def main() -> None:
    script_dir = Path(__file__).resolve().parent
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo-root", type=Path, default=None, help="Repository root (default: auto-detect from cwd)")
    ap.add_argument("--plugins-json", type=Path, default=None, help="Extra session plugin skills as [{name, description}] JSON")
    ap.add_argument("--plugins-root", type=Path, default=Path.home() / ".copilot" / "installed-plugins",
                    help="Installed Copilot plugins directory scanned for skills/ dirs (dotnet-blazor:*, ab-*, ...)")
    ap.add_argument("--no-plugins-root", action="store_true", help="Skip scanning installed plugins on disk")
    ap.add_argument("--include-all", action="store_true",
                    help="Index every discovered skill, not just Blazor-relevant ones (debugging)")
    ap.add_argument("--out", type=Path, default=script_dir.parent / "index", help="Output directory")
    ap.add_argument("--user-skills-dir", type=Path, default=Path.home() / ".agents" / "skills", help="User-level skills directory")
    args = ap.parse_args()

    repo_root = find_repo_root((args.repo_root or Path.cwd()).resolve())
    taxonomy = load_taxonomy(script_dir)
    aspects: list[dict] = taxonomy["aspects"]
    overrides: dict[str, list[str]] = taxonomy.get("skill_overrides", {})
    prefix_overrides: dict[str, list[str]] = taxonomy.get("skill_prefix_overrides", {})
    annotations: dict[str, str] = taxonomy.get("skill_annotations", {})
    markers: list[str] = [m.lower() for m in taxonomy.get("blazor_markers", [])]

    skills = []
    skills += collect_dir_skills(repo_root / ".github" / "skills", "repo", repo_root)
    skills += collect_dir_skills(args.user_skills_dir, "user", repo_root)
    if not args.no_plugins_root:
        skills += collect_installed_plugin_skills(args.plugins_root)
    skills += collect_plugin_skills(args.plugins_json)

    # Dedupe by name: repo/user beat plugin; earlier plugin sources (disk scan,
    # which has real locations) beat the session-json fallback.
    seen: dict[str, str] = {}
    deduped: list[dict] = []
    for sk in skills:
        if sk["name"] in seen:
            prio = {"repo": 0, "user": 1, "plugin": 2}
            if prio[sk["source"]] < prio[seen[sk["name"]]]:
                deduped = [x for x in deduped if x["name"] != sk["name"]]
                deduped.append(sk)
                seen[sk["name"]] = sk["source"]
            continue
        seen[sk["name"]] = sk["source"]
        deduped.append(sk)
    skills = deduped

    # Blazor-relevance gate: drop skills that are neither explicitly mapped
    # nor mention a Blazor marker; keep an auditable excluded list.
    if args.include_all:
        excluded: list[dict] = []
    else:
        included, excluded = [], []
        for sk in skills:
            (included if is_blazor_relevant(sk, markers, overrides, prefix_overrides) else excluded).append(sk)
        skills = included

    for sk in skills:
        sk["annotation"] = _annotation_for(sk["name"], annotations)
        if sk["name"] in taxonomy.get("ignore_skills", []):
            sk["primary_aspect"], sk["aspects"], sk["confidence"] = None, [], 0.0
            continue
        primary, all_hits, conf = classify(sk, aspects, overrides, prefix_overrides)
        sk["primary_aspect"] = primary
        sk["aspects"] = all_hits
        sk["confidence"] = round(conf, 2)

    signals = scan_repo(repo_root, aspects)

    now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    by_aspect: dict[str, list[dict]] = {a["id"]: [] for a in aspects}
    unclassified: list[dict] = []
    for sk in skills:
        if sk["primary_aspect"]:
            for aid in sk["aspects"]:
                by_aspect[aid].append(sk)
        else:
            unclassified.append(sk)

    coverage_rows = []
    gaps = []
    for a in aspects:
        applicable = bool(signals[a["id"]])
        covered = sorted(by_aspect[a["id"]], key=lambda s: (-s["confidence"], s["source"], s["name"]))
        if not applicable:
            status = "n/a"
        elif covered:
            status = "covered"
        else:
            status = "GAP"
            gaps.append(a)
        coverage_rows.append({
            "aspect": a["id"], "name": a["name"], "phase": a["phase"],
            "applicable": applicable, "status": status,
            "covered_by": [s["name"] for s in covered],
            "signal_files": signals[a["id"]][:MAX_SIGNAL_FILES],
            "signal_count": len(signals[a["id"]]),
        })

    out_dir: Path = args.out
    out_dir.mkdir(parents=True, exist_ok=True)

    index = {
        "generated": now,
        "repo_root": str(repo_root),
        "skill_count": len(skills),
        "skills": skills,
        "coverage": coverage_rows,
        "gaps": [a["id"] for a in gaps],
        "unclassified": [s["name"] for s in unclassified],
        "excluded_count": len(excluded),
        "excluded_skills": [{"name": s["name"], "source": s["source"]} for s in excluded],
    }
    (out_dir / "skill-index.json").write_text(json.dumps(index, indent=2), encoding="utf-8")

    # skill-index.md
    lines = ["# Blazor skill index", "", f"Generated {now} from repo `{repo_root}`.",
             f"Only Blazor-relevant skills are listed ({len(excluded)} non-Blazor excluded; "
             f"see skill-index.json or rerun with --include-all).", ""]
    lines.append("| Skill | Source | Location | Primary aspect | Confidence | Intent | Description |")
    lines.append("|---|---|---|---|---|---|---|")
    for sk in sorted(skills, key=lambda s: (s["source"], s["name"])):
        desc = sk["description"][:100] + ("..." if len(sk["description"]) > 100 else "")
        intent = sk.get("annotation", "") or "—"
        lines.append(f"| {sk['name']} | {sk['source']} | {sk['location']} | {sk['primary_aspect'] or '—'} | {sk['confidence']:.2f} | {intent} | {desc} |")
    if unclassified:
        lines += ["", "Unclassified (add keywords in taxonomy.json or an override): " +
                  ", ".join(s["name"] for s in unclassified)]
    (out_dir / "skill-index.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    # coverage-report.md
    applicable_n = sum(1 for r in coverage_rows if r["applicable"])
    covered_n = sum(1 for r in coverage_rows if r["status"] == "covered")
    c = ["# Blazor skill coverage report", "", f"Generated {now}.", "",
         f"**{len(skills)} skills indexed** · **{applicable_n} applicable aspects** · "
         f"**{covered_n} covered** · **{len(gaps)} gaps**", "",
         "| Aspect | Applicable | Status | Covered by | Signals (sample) |",
         "|---|---|---|---|---|"]
    for r in sorted(coverage_rows, key=lambda r: r["phase"]):
        # List every covering skill — a "(+N more)" cap hides exactly the
        # skills a human is auditing for completeness.
        cov = ", ".join(r["covered_by"]) if r["covered_by"] else "—"
        sig = ", ".join(r["signal_files"][:3]) if r["signal_files"] else "—"
        c.append(f"| {r['name']} | {'yes' if r['applicable'] else 'no'} | {r['status']} | {cov} | {sig} |")
    c += ["", "## Gaps — skills to implement or install", ""]
    if gaps:
        for a in gaps:
            c.append(f"- **{a['name']}** (`{a['id']}`): {gap_advice(a)}")
    else:
        c.append("No gaps: every applicable aspect has at least one matching skill.")
    c += ["", "## Not applicable (aspect not detected in this repo)", ""]
    na = [r["name"] for r in coverage_rows if not r["applicable"]]
    c.append(", ".join(na) if na else "—")
    (out_dir / "coverage-report.md").write_text("\n".join(c) + "\n", encoding="utf-8")

    print(f"Indexed {len(skills)} Blazor-relevant skills ({len(skills) - len(unclassified)} classified, "
          f"{len(excluded)} non-Blazor excluded).")
    print(f"Aspects: {applicable_n} applicable, {covered_n} covered, {len(gaps)} gaps.")
    if gaps:
        print("Gaps: " + ", ".join(a["id"] for a in gaps))
    print(f"Output: {out_dir}")


if __name__ == "__main__":
    main()
