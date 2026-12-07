#!/usr/bin/env python3
"""Assert every in-repo copy of a skill-lint gate script is byte-identical.

The same gate script legitimately lives in three places, each a distribution
channel rather than a duplicate:

  scripts/<name>.py                              the copy THIS repo runs
  skills/skill-lint-setup/scripts/<name>.py      the source shipped to consumers
  skills/home-repo-bootstrap/assets/<name>.py    the copy seeded into home repos

`setup_skill_lint.py` installs the skill copy into `scripts/` verbatim, so any
difference between them is a hand-edit that never reached the source - the
defect this closes (retro 2026-12-07: `scripts/validate_skill_frontmatter.py`
still returned 1 from a pre-`8a5e4aa` transplant while both shipped copies
returned 3, and nothing compared them for a week).

Checks in-repo copies only. A user's installed copy under `~/.agents/skills/`
lags until `npx skills update`, so comparing against it is advisory (the
shipped `--check-drift` does that on demand) rather than a commit gate.

Exit 0 green, 1 drift, 2 config error (an expected file is missing).
"""

from __future__ import annotations

import hashlib
import sys
from pathlib import Path

# (gate name, [(label, relative path), ...]) - first entry is the reference.
GATES: list[tuple[str, list[tuple[str, str]]]] = [
    (
        "validate_skill_frontmatter.py",
        [
            ("repo (scripts/)", "scripts/validate_skill_frontmatter.py"),
            ("skill source", "skills/skill-lint-setup/scripts/validate_frontmatter.py"),
            ("home-repo seed", "skills/home-repo-bootstrap/assets/validate_skill_frontmatter.py"),
        ],
    ),
    (
        "check_skill_version_bump.py",
        [
            ("repo (scripts/)", "scripts/check_skill_version_bump.py"),
            ("skill source", "skills/skill-lint-setup/scripts/check_skill_version_bump.py"),
            ("home-repo seed", "skills/home-repo-bootstrap/assets/check_skill_version_bump.py"),
        ],
    ),
]


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    drift = 0
    checked = 0
    for gate, copies in GATES:
        present = [(label, root / rel) for label, rel in copies if (root / rel).is_file()]
        missing = [label for label, rel in copies if not (root / rel).is_file()]
        if missing:
            print(f"[FAIL] gate parity: {gate}: missing copy in {'; '.join(missing)}")
            drift += 1
            continue
        ref_label, ref_path = present[0]
        ref_hash = _sha256(ref_path)
        checked += 1
        for label, path in present[1:]:
            if _sha256(path) != ref_hash:
                rel = path.relative_to(root).as_posix()
                print(
                    f"[FAIL] gate parity: {rel} ({label}) differs from "
                    f"{ref_path.relative_to(root).as_posix()} ({ref_label}) - "
                    "install the source, do not hand-edit the copy: "
                    f"cp {present[1][1].relative_to(root).as_posix()} {copies[0][1]}"
                )
                drift += 1
    if drift:
        print(
            f"check-gate-parity: {drift} drift finding(s) across {len(GATES)} gate(s)"
        )
        return 1
    print(f"check-gate-parity: {checked} gate(s) byte-identical across every in-repo copy")
    return 0


if __name__ == "__main__":
    sys.exit(main())
