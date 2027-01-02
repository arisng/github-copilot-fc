# The filing contract — native parent and active milestone

Every new issue filed in a consumer repo carries two required native fields,
whether it is filed from an agent session or by hand:

1. **A native parent issue** — `--parent <number|url>` on `gh issue create` links
   the issue as a native sub-issue of its owning theme or epic. A body reference
   (`Related: #123`) is prose, not a parent: the theme tree reads only the native
   relation. A child's `type` must not repeat its parent's
   ([issue-field-contract.md](issue-field-contract.md#parent-and-child-types-differ)).
   A root Theme is the one exception: a Theme never sits under another issue, so
   `--type Theme` is filed without `--parent`.
2. **The repository's single active milestone** — `--milestone "<name>"`. The
   repo declares which milestone is active with the manifest key `activeMilestone`
   ([manifest-schema.md](manifest-schema.md)); when none is declared the contract
   still requires a milestone, and the guard's denial asks the repo to declare
   one.

This is the repo-agnostic half. The value is the repo's own convention: a repo
may pin a literal name (`"activeMilestone": "Release 5"`), or use a date-token
template for a monthly-named active milestone — `"activeMilestone": "Milestone {yyMM}"`
resolves to `Milestone 2612` in December 2026. Supported tokens are `{yyyy}`,
`{yyMM}`, `{yy}`, `{MM}` and `{M}`; an unknown `{token}` is rejected at `-Apply`.

## Enforcement — the preToolUse guard

`scripts/issue-filing-guard.ps1` is a `preToolUse` hook on the `powershell`
tool. It reads the payload on stdin (a single call or a `toolCalls[]` envelope)
and:

- allows every call when `.issues/issue-tracker.json` is absent, unreadable, or
  names a tracker other than `github` (the guard is inert outside the github
  route);
- denies `gh issue create` when `--parent` is missing or empty, except for
  `--type Theme` (a Theme is the root issue type and has no parent);
- denies `gh issue create` when `--milestone` is missing or empty, or — when the
  manifest declares `activeMilestone` — when the milestone differs from the
  active milestone resolved for the filing date;
- denies `gh issue create` naming the active milestone when the repo carries no
  milestone of that title yet — a monthly template rolls to a name GitHub never
  creates by itself — and its message names `ensure-active-milestone.ps1` (see
  [Monthly rollover](#monthly-rollover)). The title list comes from
  `ISSUE_TRACKING_EXISTING_MILESTONES` (`"Milestone 2612,Milestone 2701"`) when
  that variable is defined — including empty, which says the repo has none —
  otherwise from `gh api repos/<repo>/milestones?state=all&per_page=100 --paginate --jq .[].title`
  using the manifest `repo`; a failed lookup allows the call;
- denies `gh issue create --type <T> --parent <n>` when issue `n`'s native type is
  also `<T>` — a child may not repeat its parent's type
  ([issue-field-contract.md](issue-field-contract.md#parent-and-child-types-differ)).
  The guard resolves the parent's type with `gh api repos/<repo>/issues/<n> --jq .type.name`
  using the manifest `repo`, and allows the call when the parent is untyped or the
  lookup fails; `ISSUE_TRACKING_PARENT_TYPE_MAP` (`"1386=Task,1577=Feature"`) is the
  test seam — when the variable is defined, including empty, no `gh` call is made;
- allows `gh issue create --help` / `-h` (it files nothing), `gh issue edit`
  backfills, read-only commands, comments, here-string bodies, and quoted prose
  that merely mentions `gh issue create`.

`-AsOf yyyy-MM-dd` (or the `ISSUE_TRACKING_ASOF` environment variable) fixes the
filing date used for token expansion, so the resolved active milestone is
deterministic in tests and backfills.

A root Theme has no parent to name. File it with `--type Theme` and no `--parent`:
the guard exempts `--type Theme` from the parent requirement and still requires
the active milestone. Every other issue type carries `--parent`.

## Monthly rollover

A date-token `activeMilestone` (`Milestone {yyMM}`) names a new milestone every
month, and GitHub does not create one on its own. On the first filing of a
month the guard therefore refuses a `--milestone` that GitHub does not carry
yet; create the milestone for the filing date with:

```powershell
pwsh <skill-folder>/scripts/ensure-active-milestone.ps1
pwsh <skill-folder>/scripts/ensure-active-milestone.ps1 -Check   # report only, exit 1 when missing
```

The script resolves `activeMilestone` for the filing date (`-AsOf yyyy-MM-dd`,
else `ISSUE_TRACKING_ASOF`, else today), lists the repo's milestones, and
creates the missing one (state open); it is idempotent and SKIPs for a tracker
other than `github` or a manifest without `activeMilestone`/`repo`.

## Wiring — managed copy

`scripts/wire-filing-guard.ps1` owns the install:

```powershell
pwsh <skill-folder>/scripts/wire-filing-guard.ps1 -Check
pwsh <skill-folder>/scripts/wire-filing-guard.ps1 -Apply
```

`-Apply` copies `issue-filing-guard.ps1` byte-for-byte to
`.github/hooks/issue-filing-guard.ps1` and registers it in
`.github/hooks/hooks.json` for the `powershell` tool (`matcher: "^powershell$"`,
`timeoutSec: 30`). It is idempotent and preserves every other hook and
registration. `-Check` is the offline proof:

| Result | Meaning |
|---|---|
| `OK` | the wired copy matches this skill's script and the registration is canonical |
| `MISSING` | the hook file or its registration is absent — run `-Apply` |
| `STALE` | the wired copy differs from this skill's script, or the registration was edited — run `-Apply` |

## Lifecycle — first setup and upgrades

- **First setup:** `issue-tracker-init.ps1 -Apply` writes the manifest and calls
  `wire-guards.ps1 -Apply` for tracker `github` (every github preToolUse guard:
  filing, PR-body, body-format); declare the milestone with
  `-ActiveMilestone '<name or template>'`. The bootstrap is not done until
  `wire-guards.ps1 -Check` reports `OK`.
- **Existing repo after a skill upgrade:** the installed skill copy refreshed by
  `npx skills update issue-tracking` is what `-Check` compares against, so a new
  guard reports `MISSING` and a changed guard reports `STALE` until
  `wire-guards.ps1 -Apply` refreshes the repo copies. Run
  `wire-guards.ps1 -Check` on every run.
- **Non-github trackers:** `wire-filing-guard.ps1` SKIPs cleanly and the guard
  allows every call; the contract is a GitHub filing rule.

## Backfilling a misfiled issue

The guard does not rewrite history; correct the issue in place:

```powershell
gh issue edit <n> --parent <parent-number> --milestone "<active milestone>"
```

Behaviour is pinned by `tests/test_filing_contract.py`.
