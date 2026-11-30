"""Parity guardrail: home-repo-bootstrap's seeded gate vs skill-lint-setup's assets.

`home-repo-bootstrap` seeds the skill-lint gate into every home repo, which means
it carries its own copy of the three gate files. Skill-lint-setup owns them. Two
copies with no comparison is the exact defect this whole standard exists to kill,
one level up: the copies match the day they are written and diverge silently
afterwards (a schema rule tightened in one place, a bug fixed in the other).

Why not have the initializer read the installed skill instead? Because bootstrap
must seed a machine that has no `skill-lint-setup` installed yet - the offline,
first-run case is the reason the skill exists. Seeding from a bundled asset and
asserting parity here keeps both properties: offline seeding AND one source of
truth enforced at commit time.

Run with: python3 -m pytest skills -q (wired into task test / the full gate).
"""

from __future__ import annotations

from pathlib import Path

import pytest

FACTORY = Path(__file__).resolve().parents[3]
SOURCE = FACTORY / "skills" / "skill-lint-setup"
SEEDED = FACTORY / "skills" / "home-repo-bootstrap" / "assets"

# (source relative to skill-lint-setup, seeded name in bootstrap/assets)
# Executable code lives in scripts/ (skill-creator's layout rule); the schema is
# non-executable seed content and stays in assets/.
PAIRS = [
    ("assets/skill.schema.json", "skill.schema.json", "schema is seed content"),
    ("scripts/validate_frontmatter.py", "validate_skill_frontmatter.py", "installed name"),
    ("scripts/check_skill_version_bump.py", "check_skill_version_bump.py", "identical"),
]


@pytest.mark.parametrize("source_rel,seeded_name,_why", PAIRS)
def test_seeded_gate_matches_source(
    source_rel: str, seeded_name: str, _why: str
) -> None:
    source = SOURCE / source_rel
    seeded = SEEDED / seeded_name
    assert source.is_file(), f"missing source file: {source}"
    assert seeded.is_file(), (
        f"home-repo-bootstrap is missing {seeded_name}; it seeds the gate and "
        f"must carry a copy of {source_rel}"
    )
    assert seeded.read_bytes() == source.read_bytes(), (
        f"home-repo-bootstrap/assets/{seeded_name} has drifted from "
        f"skill-lint-setup/{source_rel}.\n"
        "Fix: copy the source asset over the seeded one, then re-run this test.\n"
        "Do not edit one without the other - the seeded copy is what every "
        "bootstrapped home repo receives."
    )


def test_schema_is_the_factory_canonical_schema() -> None:
    """The seeded schema must also match the repo-level canonical one."""
    canonical = FACTORY / "schemas" / "skill.schema.json"
    seeded = SEEDED / "skill.schema.json"
    assert seeded.read_bytes() == canonical.read_bytes(), (
        "home-repo-bootstrap/assets/skill.schema.json has drifted from "
        "schemas/skill.schema.json (the canonical rules)"
    )
