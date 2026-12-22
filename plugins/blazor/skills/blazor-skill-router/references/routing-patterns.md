# Routing patterns

How to turn an intent into a single skill or an ordered chain.

## Single-skill routing

1. Extract the dominant nouns/verbs from the request ("render mode",
   "theme", "test", "deploy", "agent", "Aspire"...).
2. Score candidate aspects via `taxonomy.json` `skill_keywords`
   (the index script already does this — trust `index/skill-index.md`'s
   primary aspect + confidence).
3. Confidence ≥ 0.5 → route directly. Below that, ask the user one
   targeted question or present the top 2 candidates.

## Chaining rules

- Order skills by ascending `phase` (hosting → UI → forms → state → JS →
  data → auth → realtime → AgentBlazor → testing → performance → Aspire →
  deployment).
- Load (via the `skill` tool) only the skills you will actually act on, in
  chain order. Never load all of them "just in case".
- One skill per aspect per workflow; if two skills claim the same aspect,
  prefer repo-level, then higher confidence.
- After chaining, state the plan as: intent → ordered skill list → what each
  contributes. Execute phase by phase.

## Common chains (by intent shape)

| Intent shape | Chain (phase order) |
|---|---|
| New page with server-side logic | hosting-render-modes → ui-components-styling → forms-validation → state-mvvm → testing |
| Fix "not supported by Interactive Server rendering" | hosting-render-modes → (blueprint-ui if repo uses Blazor Blueprint) |
| Add AI agent feature | agentblazor (registration → capability → tool → chat sub-skills per ab-* routing) → testing |
| Data-driven screen | data-access → forms-validation → ui-components-styling → testing |
| Containerize / ship to VPS | aspire-cloud (only if AppHost exists) → deployment-devops |
| Performance pass | performance → hosting-render-modes → testing (benchmark verification) |
| Upgrade component library | ui-components-styling → blueprint-ui (repo) → forms-validation (regression check) |

## Gap handling mid-workflow

If a phase has no covering skill, do not stall: proceed with built-in
knowledge, note the uncovered aspect explicitly in the final summary, and
point the user at the coverage report gap entry for follow-up.
