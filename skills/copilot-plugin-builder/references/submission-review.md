# Plugin Submission Review

Sectioned PASS/FAIL checklist to run **before shipping any plugin**. Execute every
command from the repository root you are reviewing, work top to bottom, then report one
verdict line per section plus a prioritized fix list (format in "Report format" below).

Commands below are the gate for a repo like this one. When reviewing a *consumer* repo
that has no gate, substitute the generic evidence named in each section and say so in the
verdict line — never report a PASS you did not observe.

## Manifest validity

If the repo has `scripts/workspace/validate-manifests.py`, run it; otherwise validate each
`plugin.json` against the Agent Plugins schema directly.

```bash
python3 scripts/workspace/validate-manifests.py
```

Expected: exit `0`. Evidence covers every plugin `plugin.json`, every `skills/*/SKILL.md`
frontmatter, a `marketplace.json` when present, and the schema files themselves. Any
`[FAIL]` line or a `failure(s)` summary fails the section.

Generic minimum for any repo: every `plugin.json` parses as JSON, declares the canonical
`$schema`, has `name` matching `^[a-z0-9][a-z0-9.\-]{0,63}$` with no `--`/`..`, contains
**only** the permitted top-level fields, and limits `author` to `name`/`email`/`url`
(an extra key there is fatal, unlike other unknown fields).

Verdict: `[PASS] Manifest validity: validate-manifests.py exit 0 — N artifact(s) green`

## Cross-file consistency

```bash
pwsh -NoProfile -File scripts/workspace/check-consistency.ps1
python3 skills/copilot-plugin-builder/scripts/verify-version-sync.py .
```

- Checker must exit `0` with `check-consistency: 0 FAIL, ...` — proves plugin dir ↔
  manifest `name`, component path resolution, `<!-- EMBED: ... -->` resolution, no
  `-beta` identity in source, skill dir ↔ frontmatter name, agent name uniqueness,
  and marketplace parity (wired through the verifier below). WARNs do not block.
- A repo with no checker still needs this section's *substance*: every plugin directory
  reachable under an install identity users can actually type, and every name identical
  across directory, manifest, catalog entry, and README.
- Verifier must exit `0` whenever a `marketplace.json` exists; exit `1` = entry/manifest
  name or version drift, exit `2` = no marketplace file **or** a bad invocation. Exit `2`
  is acceptable only while no catalog exists — read the message first, since a typo'd path
  also exits `2`.

Verdict: `[PASS] Cross-file consistency: check-consistency 0 FAIL; verify-version-sync exit 0`

## Component discoverability

Every claimed component exists at its fixed Agent Plugins 1.0 location:

| Component | Location | Rule |
|-----------|----------|------|
| Skills | `skills/<name>/SKILL.md` | Every immediate `skills/` subdirectory has a `SKILL.md`; no claimed skill missing, no orphan directory; directory name equals frontmatter `name` |
| Commands | `com.github.copilot/commands/*.md` | At least one command file when the README claims commands |
| Agents | `com.github.copilot/agents/*.agent.md` | At least one agent file when claimed |
| Hooks | `com.github.copilot/hooks/hooks.json` | Parses as JSON; every referenced script exists; **fires** in a trusted directory (see below) |
| MCP servers | `mcp.json` | Present at plugin root; `$schema` version equals `plugin.json`'s; every server defines `command` or `url` |

Evidence: a directory listing of each claimed path plus the gate's component-path
resolution. No component directory may be empty, and nothing may be claimed only in the
README.

**Trusted-directory hook test** — a plugin hook silently does nothing in an untrusted
directory, so a passing "file exists" check proves nothing. Install into a throwaway home
and assert the hook's side effect:

```bash
export COPILOT_HOME="/tmp/smoke-<plugin-name>"
copilot plugin install dist/plugins/<runtime>/<plugin-name>
COPILOT_ALLOW_ALL=true copilot -p "reply ok"    # trusted; --allow-all-tools alone runs no hooks
# assert the marker file / log line the hook was supposed to produce
```

Verdict: `[PASS] Component discoverability: all claimed paths resolve; hook side effect observed under COPILOT_ALLOW_ALL=true`

## Frontmatter completeness

- Skills (every `skills/*/SKILL.md`): `name` (kebab-case, equals directory name),
  `description` (10–1024 chars, router-style), `metadata.version` (semver, required).
- Agents (every `com.github.copilot/agents/*.agent.md`): `name` (unique repo-wide) and
  `description` (drives intent matching), both present.
- Evidence: `python3 scripts/workspace/validate-manifests.py` (schema) and
  `pwsh -NoProfile -File scripts/workspace/check-consistency.ps1` (dir/name match,
  uniqueness) both exit `0`.

Verdict: `[PASS] Frontmatter completeness: skill and agent frontmatter green under schema and checker`

## README quality

Root `README.md` follows [plugin-readme-template.md](plugin-readme-template.md):

- Title plus one-paragraph pitch; `## Installation`, `## Quick start`,
  `## How it works`, `## Components`, `## License` all present.
- No unfilled `<placeholder>` slots remain (search `README.md` for `<plugin-name>`,
  `<marketplace-name>`, `<runtime>` — zero hits).
- Installation commands match reality: repo `arisng/github-copilot-fc`, the actual
  marketplace name, and the `name` from `plugin.json`; Components tables list exactly
  the files that exist.
- Evidence: `npx --yes markdownlint-cli2 README.md` exits `0`, plus the manual slot scan.

Verdict: `[PASS] README quality: template sections complete, no <placeholder> slots, markdownlint clean`

## Release readiness

1. **Bundle, if the repo builds one** (this repo currently ships no `scripts/publish/` —
   if it is absent, skip this step and say so). Otherwise build the stable-channel bundle
   and check it lands self-contained with EMBED markers resolved and no `../..` escapes.
2. **Marketplace entry** — one of `marketplace.json` | `.plugin/marketplace.json` |
   `.github/plugin/marketplace.json` | `.claude-plugin/marketplace.json` carries an entry
   whose `name` matches `plugin.json`, whose `source` resolves to that plugin directory
   (never a `dist/` path unless the catalog is meant to publish bundles), and whose
   `version` matches `plugin.json`. Evidence: verifier exit `0` (section 2).
3. **Distribution channel** — the shipped install path must be `plugin@marketplace`.
   Direct `owner/repo`, URL, and local-path installs print a deprecation warning on CLI
   1.0.118, so a README that documents only those is a ship blocker for a public plugin.
4. **Full gate** — the repo's lint suite exits `0` (here
   `pwsh -NoProfile -File scripts/workspace/workspace-check.ps1`).
5. **E2E install smoke in a throwaway `COPILOT_HOME`** — register the marketplace, browse,
   install by qualified name, and assert components load:

```bash
SMOKE_HOME="$HOME/.copilot-smoke-<plugin-name>"
rm -rf "$SMOKE_HOME" && mkdir -p "$SMOKE_HOME"
COPILOT_HOME="$SMOKE_HOME" copilot plugin marketplace add <marketplace-repo-or-path>
COPILOT_HOME="$SMOKE_HOME" copilot plugin marketplace browse <marketplace-name>
COPILOT_HOME="$SMOKE_HOME" copilot plugin install <plugin-name>@<marketplace-name>
COPILOT_HOME="$SMOKE_HOME" copilot plugin list --json
rm -rf "$SMOKE_HOME"
```

Verdict: `[PASS] Release readiness: marketplace parity, gate exit 0, marketplace install smoke green`

## Report format

One line per section, in section order:

```text
[PASS] Manifest validity: validate-manifests.py exit 0 — 62 artifact(s) green, 3 schemas valid
[FAIL] Release readiness: marketplace entry version 1.0.0 != plugin.json 1.1.0
```

Close with a prioritized fix list: every `[FAIL]` first (top-scoring ship blocker
first), then `[WARN]`-grade improvements — one bullet each naming the file to edit and
the exact command to re-run for fresh evidence.
