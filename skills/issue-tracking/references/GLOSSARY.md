# Issue Tracking

The vocabulary one repo uses to describe its work. The skill bootstraps it once per repo and then keeps every run honest against it: triage, grouping, verification, and the derived tree all speak these words only.

## Language

**Theme**:
A workstream — an issue that groups child issues beneath it, and where its intent and its stakeholder discussion accumulate over time.
_Avoid_: workstream (as the noun), epic, milestone, label group, container

**Intent**:
What a **Theme** covers, the outcome it drives, and its boundaries, written in the **Theme**'s own body. Optional at creation: a **Theme** may start title-only.
_Avoid_: description, summary, scope, abstract

**Theme model**:
What makes an issue a member of a **Theme**. This skill recognises exactly one model: a **Theme** is an issue, and membership is a native sub-issue relation.
_Avoid_: grouping mode, theme source, theme style

**Child issue**:
Any issue belonging to a **Theme**. It relates to that **Theme** as a native sub-issue, and to no other.
_Avoid_: sub-task, nested issue, member

**Theme root**:
A **Theme** considered as the top of its own hierarchy. It has no parent **Theme** and must have at least one **Child issue**.
_Avoid_: section header, top-level issue

**Orphan**:
A **Child issue** or intermediate grouping whose chain never reaches a **Theme root**. A run may not end with one.
_Avoid_: unassigned, floating issue

**Tracker**:
The system of record holding a repo's issues: local markdown files, GitHub Issues, or Azure Boards.
_Avoid_: backend, provider, integration, tool

**Manifest**:
The repo-level contract naming the **Tracker**, the classification vocabulary, and the tree knobs. One per repo.
_Avoid_: config, settings, options

**Store**:
The issue records a **Tracker** owns — files for local markdown, remote issues for GitHub.
_Avoid_: database, collection, repo

**Tree**:
The deterministic derived view of a **Store**: one section per **Theme**, one row per issue.
_Avoid_: index, board, backlog, roadmap

**Section**:
One **Theme**'s block inside the **Tree**, ordered by its id.
_Avoid_: group, bucket

**Snapshot**:
A committed **Tree** file synced from a remote **Tracker**. The HTML view renders from it and never fetches.
_Avoid_: cache, export, copy

**Sync**:
The step that reads a remote **Tracker** and rewrites the **Snapshot**. The only step that needs a network.
_Avoid_: import, pull, refresh

**Evidence check**:
Verifying an issue's factual claims — "done", "shipped", "fixed by X" — against git history before any triage decision uses them.
_Avoid_: validation (that word means schema conformance)

**Issue type**:
The **Tracker**'s own classification field for an issue, owned by the tracker rather than by this skill.
_Avoid_: category, kind, type label

**Status**:
Where an issue sits in the shared contract's lifecycle — `draft`, `backlog`, `todo`, `in-progress`, `in-review`, `blocked` (live) or `done`, `not-planned`, `duplicate` (settled); `open`/`dropped` are accepted legacy aliases. Owned by the tracker (GitHub's native status field; the frontmatter `status:` locally).
_Avoid_: state (that word means the open/closed bit), phase, stage

**Shared contract**:
The field model both stores comply with, canonicalized on GitHub's native issue: [issue-field-contract.md](issue-field-contract.md).
_Avoid_: schema (that word means the manifest schema), data model

**Ordinal-first**:
The deterministic tie-break used when a record carries conflicting markers: the lexicographically first marker wins **and** the conflict is reported. Never silent.
_Avoid_: first-wins, priority

**Lease**:
A machine-scoped reservation of the next issue id so parallel sessions cannot file the same id. Applies only where this skill allocates ids, i.e. local markdown.
_Avoid_: lock, mutex, reservation
