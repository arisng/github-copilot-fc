#!/usr/bin/env python3
"""Read-only audit of GitHub Copilot vs Antigravity (AGY) customizations.

Discovers workspace and global customizations, checks what is already shared,
flags byte-size/SSE/variable/collision gotchas, and never prints secret values.
Stdlib only; cross-platform (Windows, macOS, Linux).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import stat
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit, urlunsplit

RULE_BYTE_LIMIT = 24_000
BUILTIN_AGENT_NAMES = {"self", "research", "browser", "image-generator"}
VAR_PATTERN = re.compile(r"\$\{(?:env:)?([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}")
DOLLAR_VAR_PATTERN = re.compile(r"(?<!\$)\$([A-Za-z_][A-Za-z0-9_]*)")


def is_reparse_or_link(path: Path) -> bool:
    """Detect POSIX symlinks and Windows junctions/reparse points."""
    try:
        if path.is_symlink():
            return True
        st = os.stat(path, follow_symlinks=False)
        attrs = getattr(st, "st_file_attributes", 0)
        return bool(attrs & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x0400))
    except OSError:
        return False


def same_resolved_dir(a: Path, b: Path) -> bool:
    try:
        return os.path.normcase(os.path.realpath(a)) == os.path.normcase(os.path.realpath(b))
    except OSError:
        return False


def safe_exists(path: Path) -> bool:
    try:
        return path.exists() or is_reparse_or_link(path)
    except OSError:
        return False


def safe_iterdir(path: Path) -> list[Path]:
    try:
        return sorted(path.iterdir(), key=lambda p: p.name.lower())
    except OSError:
        return []


def safe_read_text(path: Path) -> tuple[str | None, str | None]:
    try:
        return path.read_text(encoding="utf-8", errors="replace"), None
    except OSError as exc:
        return None, str(exc)


def parse_frontmatter(text: str) -> dict[str, str]:
    """Minimal YAML frontmatter extractor for scalar summary fields."""
    if not text.startswith("---"):
        return {}
    lines = text.splitlines()
    end_idx = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end_idx = idx
            break
    if end_idx is None:
        return {}
    data: dict[str, str] = {}
    for line in lines[1:end_idx]:
        if ":" in line and not line.startswith((" ", "\t", "-")):
            key, val = line.split(":", 1)
            data[key.strip()] = val.strip().strip('"').strip("'")
    return data


def sanitize_url(raw: str) -> tuple[str, bool]:
    """Strip userinfo, query, and fragment so tokens in URLs are never printed."""
    try:
        parts = urlsplit(raw)
        host = parts.hostname or ""
        if parts.port:
            host = f"{host}:{parts.port}"
        clean = urlunsplit((parts.scheme, host, parts.path, "", ""))
        is_sse = parts.path.rstrip("/").lower().endswith("/sse")
        return clean, is_sse
    except ValueError:
        return "<unparseable-url>", False


def summarize_mcp_file(path: Path, source: str, scope: str) -> list[dict[str, Any]]:
    text, err = safe_read_text(path)
    if err is not None:
        return [{
            "scope": scope,
            "source": source,
            "path": str(path),
            "kind": "mcp",
            "name": path.name,
            "tier": "SKIP_OR_MANUAL",
            "notes": f"Unreadable: {err}",
        }]
    try:
        raw = json.loads(text or "{}")
    except json.JSONDecodeError as exc:
        return [{
            "scope": scope,
            "source": source,
            "path": str(path),
            "kind": "mcp",
            "name": path.name,
            "tier": "SKIP_OR_MANUAL",
            "notes": f"Invalid JSON: {exc}",
        }]
    servers = raw.get("mcpServers") or raw.get("servers") or {}
    if not isinstance(servers, dict):
        return []
    items: list[dict[str, Any]] = []
    for name, cfg in servers.items():
        if not isinstance(cfg, dict):
            continue
        notes: list[str] = []
        server_type = str(cfg.get("type", "")).lower()
        url_val = cfg.get("url") or cfg.get("serverUrl") or ""
        is_sse = server_type == "sse"
        if url_val:
            clean_url, url_is_sse = sanitize_url(str(url_val))
            is_sse = is_sse or url_is_sse
            notes.append(f"url={clean_url}")
        elif cfg.get("command"):
            notes.append(f"stdio:{cfg.get('command')}")
        env = cfg.get("env")
        if isinstance(env, dict) and env:
            notes.append(f"envKeys={','.join(sorted(env.keys()))}")
        headers = cfg.get("headers")
        if isinstance(headers, dict) and headers:
            notes.append(f"headerKeys={','.join(sorted(headers.keys()))}")
        # Check for placeholder variables without printing values
        vars_found: set[str] = set()
        blob = json.dumps(cfg)
        for match in VAR_PATTERN.finditer(blob):
            vars_found.add(match.group(1))
        for match in DOLLAR_VAR_PATTERN.finditer(blob):
            vars_found.add(match.group(1))
        if vars_found:
            notes.append(f"varRefs={','.join(sorted(vars_found))}")
        if server_type:
            notes.append(f"dropType={server_type}")
        if cfg.get("cwd") and not os.path.isabs(str(cfg["cwd"])):
            notes.append("relativeCwd")
        tier = "SKIP_OR_MANUAL" if is_sse else "ADAPT_SCHEMA"
        if is_sse:
            notes.append("legacySSE(use mcp-remote bridge or HTTP /mcp)")
        items.append({
            "scope": scope,
            "source": source,
            "path": str(path),
            "kind": "mcp",
            "name": name,
            "tier": tier,
            "notes": "; ".join(notes),
        })
    return items


def read_skills_json_paths(config_path: Path, base_dir: Path) -> list[str]:
    if not safe_exists(config_path):
        return []
    text, err = safe_read_text(config_path)
    if err or not text:
        return []
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        return []
    resolved: list[str] = []
    for entry in data.get("entries", []) or []:
        if not isinstance(entry, dict) or not entry.get("path"):
            continue
        p = str(entry["path"])
        if p.startswith("~/") or p == "~":
            full = Path(os.path.expanduser(p))
        elif os.path.isabs(p):
            full = Path(p)
        else:
            full = base_dir / p
        resolved.append(os.path.normcase(os.path.realpath(full)))
    return resolved


def list_skill_dirs(root: Path) -> list[str]:
    if not safe_exists(root):
        return []
    names: list[str] = []
    for child in safe_iterdir(root):
        if child.is_dir() and safe_exists(child / "SKILL.md"):
            names.append(child.name)
    return names


def audit_hooks(hooks_dir: Path, source: str, scope: str) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    if not safe_exists(hooks_dir):
        return items
    for hook_file in safe_iterdir(hooks_dir):
        if hook_file.suffix.lower() != ".json":
            continue
        text, err = safe_read_text(hook_file)
        if err is not None:
            items.append({
                "scope": scope,
                "source": source,
                "path": str(hook_file),
                "kind": "hooks",
                "name": hook_file.name,
                "tier": "SKIP_OR_MANUAL",
                "notes": f"Unreadable: {err}",
            })
            continue
        try:
            data = json.loads(text or "{}")
        except json.JSONDecodeError as exc:
            items.append({
                "scope": scope,
                "source": source,
                "path": str(hook_file),
                "kind": "hooks",
                "name": hook_file.name,
                "tier": "SKIP_OR_MANUAL",
                "notes": f"Invalid JSON: {exc}",
            })
            continue
        events = data.get("hooks", {}) if isinstance(data.get("hooks"), dict) else {}
        for event_name, handlers in events.items():
            if not isinstance(handlers, list):
                continue
            for idx, h in enumerate(handlers):
                if not isinstance(h, dict):
                    continue
                matcher = str(h.get("matcher", ""))
                cmd = str(h.get("powershell") or h.get("bash") or h.get("command") or "")
                note_parts = [f"event={event_name}"]
                if matcher:
                    note_parts.append(f"matcher={matcher}")
                if cmd:
                    note_parts.append(f"cmd={cmd[:80]}")
                tier = "ADAPT_SCHEMA"
                if event_name == "errorOccurred" or "create_session" in matcher:
                    tier = "SKIP_OR_MANUAL"
                    note_parts.append("copilot-only event/matcher")
                else:
                    note_parts.append("wrap existing script with AGY protojson adapter")
                items.append({
                    "scope": scope,
                    "source": source,
                    "path": str(hook_file),
                    "kind": "hook",
                    "name": f"{event_name}[{idx}]",
                    "tier": tier,
                    "notes": "; ".join(note_parts),
                })
    return items


def audit_agents(agents_dir: Path, source: str, scope: str) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    if not safe_exists(agents_dir):
        return items
    for agent_file in safe_iterdir(agents_dir):
        if not agent_file.is_file() or not agent_file.name.endswith(".md"):
            continue
        text, _ = safe_read_text(agent_file)
        fm = parse_frontmatter(text or "")
        name = fm.get("name") or agent_file.name.replace(".agent.md", "").replace(".md", "")
        notes: list[str] = []
        if name in BUILTIN_AGENT_NAMES:
            notes.append("clashes with AGY built-in (prefix name)")
        if text and "\nmcp-servers:" in text:
            notes.append("contains inline mcp-servers (move to mcp_config.json)")
        if text and "\nhandoffs:" in text:
            notes.append("drop Copilot-only handoffs")
        items.append({
            "scope": scope,
            "source": source,
            "path": str(agent_file),
            "kind": "agent",
            "name": name,
            "tier": "ADAPT_SCHEMA",
            "notes": "; ".join(notes) or "map tools, mainAgent/subagent",
        })
    return items


def audit_workspace(repo: Path) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    agents_md = repo / "AGENTS.md"
    gemini_md = repo / "GEMINI.md"
    copilot_inst = repo / ".github" / "copilot-instructions.md"
    agy_skills_json = repo / ".agents" / "skills.json"
    registered_ws_skills = read_skills_json_paths(agy_skills_json, repo)

    if safe_exists(agents_md):
        size = agents_md.stat().st_size if agents_md.is_file() else 0
        note = f"{size} bytes; read natively by both Copilot & AGY"
        if size > RULE_BYTE_LIMIT:
            note += f" (EXCEEDS AGY {RULE_BYTE_LIMIT}-byte cap!)"
        items.append({
            "scope": "workspace",
            "source": "shared",
            "path": str(agents_md),
            "kind": "instructions",
            "name": "AGENTS.md",
            "tier": "ALREADY_SHARED",
            "notes": note,
        })

    if safe_exists(gemini_md):
        size = gemini_md.stat().st_size if gemini_md.is_file() else 0
        items.append({
            "scope": "workspace",
            "source": "agy",
            "path": str(gemini_md),
            "kind": "instructions",
            "name": "GEMINI.md",
            "tier": "ALREADY_SHARED",
            "notes": f"{size} bytes; AGY-native (consider consolidating into AGENTS.md if duplicating)",
        })

    if safe_exists(copilot_inst):
        size = copilot_inst.stat().st_size if copilot_inst.is_file() else 0
        if safe_exists(agents_md):
            note = f"{size} bytes; AGENTS.md exists — check if pointer-only or consolidate unique rules"
            tier = "SHARE_IN_PLACE"
        else:
            note = f"{size} bytes; move shared rules into AGENTS.md or wrap in .agents/rules/"
            tier = "SHARE_IN_PLACE"
        if size > RULE_BYTE_LIMIT:
            note += f" (EXCEEDS AGY {RULE_BYTE_LIMIT}-byte cap!)"
        items.append({
            "scope": "workspace",
            "source": "copilot",
            "path": str(copilot_inst),
            "kind": "instructions",
            "name": ".github/copilot-instructions.md",
            "tier": tier,
            "notes": note,
        })

    inst_dir = repo / ".github" / "instructions"
    if safe_exists(inst_dir):
        for f in safe_iterdir(inst_dir):
            if f.is_file() and f.name.endswith(".md"):
                text, _ = safe_read_text(f)
                fm = parse_frontmatter(text or "")
                size = f.stat().st_size
                apply_to = fm.get("applyTo", "")
                note = f"{size} bytes"
                if apply_to:
                    note += f"; applyTo={apply_to}"
                else:
                    note += "; no applyTo (use model_decision or always_on)"
                if size > RULE_BYTE_LIMIT:
                    note += f" (EXCEEDS AGY {RULE_BYTE_LIMIT}-byte cap!)"
                items.append({
                    "scope": "workspace",
                    "source": "copilot",
                    "path": str(f),
                    "kind": "rule",
                    "name": f.name,
                    "tier": "ADAPT_SCHEMA",
                    "notes": note,
                })

    prompts_dir = repo / ".github" / "prompts"
    if safe_exists(prompts_dir):
        for f in safe_iterdir(prompts_dir):
            if f.is_file() and f.name.endswith(".md"):
                items.append({
                    "scope": "workspace",
                    "source": "copilot",
                    "path": str(f),
                    "kind": "prompt",
                    "name": f.name,
                    "tier": "ADAPT_SCHEMA",
                    "notes": "convert to .agents/skills/<name>/SKILL.md",
                })

    for skill_root_rel in (".github/skills", "skills"):
        sr = repo / skill_root_rel
        skill_names = list_skill_dirs(sr)
        if not skill_names:
            continue
        norm_sr = os.path.normcase(os.path.realpath(sr))
        already_reg = norm_sr in registered_ws_skills
        items.append({
            "scope": "workspace",
            "source": "copilot",
            "path": str(sr),
            "kind": "skills-dir",
            "name": f"{skill_root_rel} ({len(skill_names)} skills)",
            "tier": "ALREADY_SHARED" if already_reg else "SHARE_IN_PLACE",
            "notes": (
                "already registered in .agents/skills.json"
                if already_reg
                else f'add {{"path": "{skill_root_rel}"}} to .agents/skills.json (zero copies)'
            ),
        })

    items.extend(audit_agents(repo / ".github" / "agents", "copilot", "workspace"))
    items.extend(audit_hooks(repo / ".github" / "hooks", "copilot", "workspace"))

    for mcp_rel in (".mcp.json", ".vscode/mcp.json"):
        mcp_path = repo / mcp_rel
        if safe_exists(mcp_path):
            items.extend(summarize_mcp_file(mcp_path, "copilot", "workspace"))

    return items


def audit_global(home: Path) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    copilot_dir = home / ".copilot"
    agents_dir = home / ".agents"
    gemini_cfg = home / ".gemini" / "config"

    agents_skills = agents_dir / "skills"
    copilot_skills = copilot_dir / "skills"
    agy_skills = gemini_cfg / "skills"
    agy_skills_json = gemini_cfg / "skills.json"
    registered_global = read_skills_json_paths(agy_skills_json, gemini_cfg)
    norm_agents_skills = os.path.normcase(os.path.realpath(agents_skills)) if safe_exists(agents_skills) else ""

    if safe_exists(agents_skills):
        count = len(list_skill_dirs(agents_skills))
        copilot_linked = safe_exists(copilot_skills) and same_resolved_dir(copilot_skills, agents_skills)
        agy_via_json = norm_agents_skills in registered_global
        agy_linked_dir = safe_exists(agy_skills) and same_resolved_dir(agy_skills, agents_skills)
        status_parts = [f"{count} skills"]
        status_parts.append("Copilot=linked" if copilot_linked else "Copilot=NOT linked")
        if agy_via_json:
            status_parts.append("AGY=skills.json")
        elif agy_linked_dir:
            status_parts.append("AGY=linked dir")
        else:
            status_parts.append("AGY=register via ~/.gemini/config/skills.json")
        tier = "ALREADY_SHARED" if (copilot_linked and (agy_via_json or agy_linked_dir)) else "SHARE_IN_PLACE"
        items.append({
            "scope": "global",
            "source": "shared",
            "path": str(agents_skills),
            "kind": "skills-dir",
            "name": "~/.agents/skills",
            "tier": tier,
            "notes": "; ".join(status_parts),
        })

    if safe_exists(agy_skills) and not same_resolved_dir(agy_skills, agents_skills):
        junctions = 0
        copies = 0
        for child in safe_iterdir(agy_skills):
            if is_reparse_or_link(child):
                junctions += 1
            elif child.is_dir() and safe_exists(child / "SKILL.md"):
                copies += 1
        if junctions or copies:
            items.append({
                "scope": "global",
                "source": "agy",
                "path": str(agy_skills),
                "kind": "skills-dir",
                "name": "~/.gemini/config/skills",
                "tier": "SHARE_IN_PLACE",
                "notes": f"{junctions} link(s), {copies} physical dir(s) — verify no duplicates once skills.json points to ~/.agents/skills",
            })

    g_inst = copilot_dir / "copilot-instructions.md"
    if safe_exists(g_inst):
        size = g_inst.stat().st_size if g_inst.is_file() else 0
        note = f"{size} bytes; move into ~/.gemini/AGENTS.md or global plugin rules/AGENTS.md"
        if size > RULE_BYTE_LIMIT:
            note += f" (EXCEEDS AGY {RULE_BYTE_LIMIT}-byte cap!)"
        items.append({
            "scope": "global",
            "source": "copilot",
            "path": str(g_inst),
            "kind": "instructions",
            "name": "~/.copilot/copilot-instructions.md",
            "tier": "SHARE_IN_PLACE",
            "notes": note,
        })

    items.extend(audit_agents(copilot_dir / "agents", "copilot", "global"))
    items.extend(audit_hooks(copilot_dir / "hooks", "copilot", "global"))

    g_mcp = copilot_dir / "mcp-config.json"
    if safe_exists(g_mcp):
        items.extend(summarize_mcp_file(g_mcp, "copilot", "global"))

    plugins_dir = copilot_dir / "installed-plugins"
    if safe_exists(plugins_dir):
        for p in safe_iterdir(plugins_dir):
            if not p.is_dir() or p.name.startswith("."):
                continue
            items.append({
                "scope": "global",
                "source": "copilot",
                "path": str(p),
                "kind": "plugin",
                "name": p.name,
                "tier": "SKIP_OR_MANUAL",
                "notes": "Copilot plugin bundle — inspect for portable skills/ before sharing",
            })

    for fname in ("byok-profiles.json", "model-allowlist.json"):
        fp = copilot_dir / fname
        if safe_exists(fp):
            items.append({
                "scope": "global",
                "source": "copilot",
                "path": str(fp),
                "kind": "config",
                "name": fname,
                "tier": "SKIP_OR_MANUAL",
                "notes": "Copilot-only BYOK config (do not migrate)",
            })

    ext_dir = copilot_dir / "extensions"
    if safe_exists(ext_dir) and safe_iterdir(ext_dir):
        items.append({
            "scope": "global",
            "source": "copilot",
            "path": str(ext_dir),
            "kind": "extensions",
            "name": "~/.copilot/extensions",
            "tier": "SKIP_OR_MANUAL",
            "notes": "Copilot SDK extensions (non-portable)",
        })

    return items


def format_markdown(items: list[dict[str, Any]]) -> str:
    counts = {
        "ALREADY_SHARED": 0,
        "SHARE_IN_PLACE": 0,
        "ADAPT_SCHEMA": 0,
        "SKIP_OR_MANUAL": 0,
    }
    for it in items:
        counts[it["tier"]] = counts.get(it["tier"], 0) + 1

    lines = [
        "# Copilot → AGY Customization Audit",
        "",
        (
            f"Summary: **{counts['ALREADY_SHARED']}** already shared · "
            f"**{counts['SHARE_IN_PLACE']}** share in place · "
            f"**{counts['ADAPT_SCHEMA']}** adapt schema · "
            f"**{counts['SKIP_OR_MANUAL']}** skip/manual"
        ),
        "",
        "| Scope | Kind | Name | Action Tier | Notes |",
        "| --- | --- | --- | --- | --- |",
    ]
    for it in items:
        notes = str(it["notes"]).replace("|", "\\|")
        lines.append(
            f"| {it['scope']} | {it['kind']} | `{it['name']}` | `{it['tier']}` | {notes} |"
        )
    if not items:
        lines.append("| — | — | (nothing discovered) | — | — |")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=".", help="Workspace root to audit")
    parser.add_argument(
        "--scope",
        choices=("workspace", "global", "all"),
        default="all",
        help="Which scope to audit",
    )
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    args = parser.parse_args(argv)

    repo = Path(args.repo).resolve()
    home = Path.home()
    items: list[dict[str, Any]] = []
    if args.scope in ("workspace", "all"):
        items.extend(audit_workspace(repo))
    if args.scope in ("global", "all"):
        items.extend(audit_global(home))

    if args.json:
        print(json.dumps({"repo": str(repo), "scope": args.scope, "items": items}, indent=2))
    else:
        print(format_markdown(items))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
