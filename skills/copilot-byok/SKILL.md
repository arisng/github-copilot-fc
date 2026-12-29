---
name: copilot-byok
description: Configure and switch between BYOK (Bring Your Own Key) LLM providers for GitHub Copilot Agents window and legacy Copilot CLI; own the machine-level model allowlist manifest. Use when setting up OpenAI, Azure OpenAI, Anthropic, Ollama, Moonshot, OpenCode Go, OpenRouter, or other OpenAI-compatible endpoints; maintaining or validating $COPILOT_HOME/model-allowlist.json (hand-picked focused models for new sessions, provider entries, active/inactive, model.default); creating or switching reusable provider profiles for CLI (including the account-first interactive -i wizard with scope filtering and enable/disable); switching between multiple accounts (API keys) for the same provider; calculating max prompt or output token overrides; configuring wire API and reasoning effort; or troubleshooting COPILOT_PROVIDER_BASE_URL, COPILOT_PROVIDER_TYPE, COPILOT_PROVIDER_API_KEY, COPILOT_MODEL, COPILOT_PROVIDER_WIRE_API, COPILOT_PROVIDER_MAX_PROMPT_TOKENS, COPILOT_PROVIDER_MAX_OUTPUT_TOKENS, COPILOT_OFFLINE.
metadata:
  author: arisng
  version: 0.26.0
  lastVerified: 2026-12-29
---

# Copilot BYOK Provider Configuration

Use this skill to configure BYOK (Bring Your Own Key) LLM providers for **GitHub Copilot Agents window** (primary harness) and legacy **GitHub Copilot CLI**, and to own the machine-level model allowlist manifest.

## Own the machine-level model allowlist manifest

This skill is the owner and manager of the machine-level manifest at `$COPILOT_HOME/model-allowlist.json` (default `~/.copilot/model-allowlist.json`). It is harness-neutral, follows the VS Code `chatLanguageModels.json` provider/model vocabulary, and stores no credentials.

**Setup order on a new machine (codified here):** first configure the BYOK wiring for the target harness — Copilot CLI via `byok-profiles.json` in `$COPILOT_HOME` (managed by `scripts/byok-profile.ps1`), Agents window via VS Code's own `chatLanguageModels.json` — then define this `model-allowlist.json` on top of those configured profiles.

**Self-migration from `llm-providers.json` (renamed 2026-12-29):** a machine that only installs the updated skills self-migrates with no manual step — `validate-model-allowlist.py` renames `$COPILOT_HOME/llm-providers.json` to `model-allowlist.json` on first run when the new name is absent (never overwriting an existing file), `audit-models.py`/`audit-console.py` fall back to reading the legacy path, and copilot-session-management's guard/installer rename it the same way. Two leftovers to clean by hand on migrated machines: (1) stale installed skill files from the old names (`assets/llm-providers.*`, `scripts/validate-llm-providers.py`, `tests/test_validate_llm_providers.py` under the installed `copilot-byok`) — delete them or reinstall; (2) any consumer-repo references to `llm-providers.json` in docs/scripts — sweep with `rg 'llm-providers'` and update to `model-allowlist.json`. The allowlist answers one question: which hand-picked, focused models may a new Agent Host session be wired to *right now* (see `copilot-session-management`, its primary consumer). It is deliberately not a catalog of every model a provider serves: providers offer tens or hundreds, often including time-limited free models, and this file curates the few actually in use. Expect it to change frequently as focused models rotate. It is not 100% BYOK-scoped: the hosted Copilot provider (a subscription provider on the Copilot harness, not a BYOK key) is a first-class entry when its models are allowed.

- **Template**: [`assets/model-allowlist.template.json`](assets/model-allowlist.template.json) is the validated starting point. Copy it to `$COPILOT_HOME/model-allowlist.json`, or let the guided setup below write it.
- **Validator**: run `python3 scripts/validate-model-allowlist.py` (optional `--path <file>`, `--schema <file>`, `--state-dir <dir>`) to validate the machine manifest against `schemas/model-allowlist.schema.json` plus the cross-field rules: `model.default` must name a model under an active provider, provider ids are unique, every model id is `<provider-id>/<model-id>`, model ids are unique, and the current session's model is listed under an active provider. The harness reports the session model as `<provider-id>/<model-id>` for single-segment providers but `<vendor>/<provider display name>/<model-id>` for customendpoint providers (for example `customendpoint/Xiaomi MiMo Token Plan/mimo-v2.6-flash`), so the check resolves the provider from a declared active id prefix, then the slug the harness appends in parentheses to the display name, then the first segment. Set `COPILOT_FC_REPO` when running an installed skill copy outside the factory checkout so the schema lookup resolves.
- **Audit**: run `python3 scripts/audit-models.py` (two live signals: catalog listing + inference probe) and `python3 scripts/audit-console.py` (console plan vs gateway vs manifest) to detect stale/withdrawn models empirically; see the audit sections below.
- **Shape**: the envelope has `schemaVersion`, `model.default`, `model.rule`, and `model.providers[]`. Each provider has a manifest-only kebab-case `id`, native `name` and `vendor`, an `active` boolean, optional `url`, and `models[]` whose entries carry only `id`, `name`, optional `url`, and `note` (no `apiType`, `toolCalling`, `streaming`, `thinking`, `maxInputTokens`, `maxOutputTokens`, or `supportsReasoningEffort`). This file is the dispatch allowlist: only models listed under an `active` provider may be wired to a new session; concrete wiring (apiType, endpoints, capabilities) lives only in the harness config (`chatLanguageModels.json` for Agents window, `byok-profiles.json` for Copilot CLI).
- **Provider id vs CLI scope**: use the harness-reported provider slug in the manifest — `opencodego`, so ids are `opencodego/<model-id>` such as `opencodego/deepseek-v4.1-flash` — because that is the id `create_session` and the harness accept. The legacy Copilot CLI profile/account scope keeps the hyphenated `opencode-go` spelling (`opencode-go-work`, profile keys such as `opencode-go-deepseek-v4-flash`); it is a separate namespace, never substitute it into a manifest model id.
- **Baseline model list**: the models shipped in the template are the curated baseline. Treat the current machine manifest's models as the baseline and **do not add new models without explicit user confirmation**; add one only when the user names it.
- **Vendor taxonomy**: `vendor` uses the VS Code vocabulary (`copilot`, `customendpoint`, `openai`, `azure`, `anthropic`); it is an open string so `openai` can be added later without a schema edit. `github-copilot` uses `copilot` and is inactive by default; the working BYOK providers use `customendpoint`.
- **Active/inactive**: `active` is per provider. Inactive providers keep their models as reference and are not offered for selection; multiple providers may be active. `model.default` must point at an active provider (the template ships `opencodego` active, `github-copilot` and `commandcode` inactive, and default `opencodego/deepseek-v4.1-flash`).
- **Boundary with `byok-profiles.json`**: `byok-profiles.json` is the legacy Copilot CLI credential/runtime store owned by `scripts/byok-profile.ps1` (`baseUrl`, API-key env references, token limits, accounts). `model-allowlist.json` is the harness-neutral provider/model registry; neither file reads or writes the other. Agents window credentials live in VS Code's own language-model configuration/secret storage. Never put API keys, request headers, account ids, or VS Code `settings` in the manifest.
- **Consumed at dispatch time**: `copilot-session-management`'s `create_session` guard reads this allowlist on every new Agent Host session and denies models not listed under an active provider. VS Code itself never reads it — the harness keeps consuming `chatLanguageModels.json`, and this skill never edits that file.
- **Adding the current session's model**: run `python3 scripts/current-session-model.py` to read `session.start.selectedModel` (the harness's `<provider-id>/<model-id>` for single-segment providers, but `<vendor>/<provider display name>/<model-id>` for customendpoint providers — the manifest id keeps the harness-reported provider slug, not the first segment) and `session.usage_record.usage.modelDisplayName`. Copy the baseline entry shape (`id`, `name`, `note`); add `url` only when VS Code's `chatLanguageModels.json` configures a per-model endpoint override - never copy wiring fields such as `apiType` into the manifest; they stay in `chatLanguageModels.json`. Telemetry fields (`apiEndpoint`, `reasoningEffort`, `maxPromptTokens`) identify the session's runtime wire, never manifest fields. If the model's provider is inactive, ask whether to activate it before writing.
- **References kept for other providers**: OpenRouter, Moonshot, OpenAI, Azure OpenAI, Anthropic, and Ollama remain documented in `references/` but are not declared in the manifest by default.

### Guided setup (interactive `ask_user` by default)

When `$COPILOT_HOME/model-allowlist.json` is **missing or empty** (absent, unreadable, or `providers` empty), walk the user through setup with the `ask_user` tool one decision at a time before doing anything else:

1. Confirm the manifest path (`$COPILOT_HOME/model-allowlist.json` or `~/.copilot/model-allowlist.json`) and whether to create it.
2. Offer the named providers to declare (`github-copilot` — inactive by default — `opencodego`, `commandcode`, and an option to add a custom named provider or defer a vendor such as `openai`).
3. Ask which provider(s) should be **active** on this machine (default: `opencodego` only).
4. Ask for the **default model** from the active providers' models (default: `opencodego/deepseek-v4.1-flash`).
5. Ask whether to keep the curated baseline model list; edit only ids/notes the user asks for, and do not add new models unless the user names one. Then write the manifest from the template and run `python3 scripts/validate-model-allowlist.py` to verify it.

Do not store credentials during setup: point the user to VS Code language-model setup for Agents window, or to `byok-profile.ps1` for legacy CLI. Do **not** trigger the guided setup on later turns when a valid machine manifest already exists; only run it when missing/empty or when the user asks to reconfigure.

### Empirical stale/withdrawn model audit

`scripts/audit-models.py` decides a model's fate from two independent live signals - never the manifest's own notes, and never the catalog alone:

1. **Catalog**: `GET <url>/models` - is the native id still listed?
2. **Probe**: `POST <url>/chat/completions` with a tiny ping (plus the `x-opencode-session` UUID header OpenCode Go requires) - does inference still answer?

Verdicts: `healthy` (listed and answering), `withdrawn` (probe returns 410 `ModelDeprecated`, `model_not_found`, or an "isn't included" refusal - authoritative even when the catalog still lists the id), plus review-only verdicts `unlisted-alive`, `unverified`, `suspect`, `unknown`. Only `withdrawn` is ever removed, only with `--apply`, and never when removal would dangle `model.default` (exit 3). Catalog absence alone never removes a model: catalogs lag in both directions - observed 2026-12-25, `opencodego/hy4-flash` was listed and answering 200 while `opencodego/subq-savant-1.4-free` had vanished from the catalog and answered `410 ModelDeprecated` with `replacement: subq-savant-1.5`.

```powershell
python3 scripts/audit-models.py                    # audit active providers, report only
python3 scripts/audit-models.py --provider opencodego --apply
python3 scripts/audit-models.py --all --key-env opencodego=OPENCODE_API_KEY_WORK --key-env commandcode=COMMANDCODE_API_KEY
```

Keys resolve from `--key-env NAME` (or `--key-env <provider-id>=NAME` so one `--all` run can use each provider's own key), falling back to `COPILOT_PROVIDER_API_KEY`; an explicitly named variable that is unset never falls back to another provider's key. Without a key the probe phase is skipped and nothing becomes removable. Exit codes: `0` clean/applied, `1` withdrawn found in report mode, `2` nothing verifiable or auth failed, `3` `model.default` would dangle.

### Console plan audit (browser-free)

`scripts/audit-console.py` cross-checks the subscription plan against the gateway and the manifest in one pass, using only public server-rendered HTML - no browser and no login, so re-checks are fully automated:

1. **Plan**: `GET <console-url>` - model rows are server-rendered with a `data-model="<api-id>"` attribute (34 Go-plan rows as of 2026-12-26), so the API id joins directly without name heuristics.
2. **Gateway**: `GET <url>/models` - ids the API actually serves, with display names.
3. **Machine manifest**: which ids are offered.

Verdicts: `ok` (served and in-plan); findings that exit 1 - `missing_from_gateway`, `missing_from_console`, `console_only` (plan promises an id the API rejects); info - `name_drift` (same id, different label - seen 2026-12-26 when the console said "Hy4.1 flash" for id `hy4-flash`), `not_in_plan` (free/payg gateway extras), `available_not_offered` (served and in-plan but absent from the manifest; add only with explicit user confirmation).

```powershell
python3 scripts/audit-console.py                                  # opencode-go; exit 0 clean / 1 findings / 2 operational
python3 scripts/audit-console.py --provider opencode-go --json    # full lists
```

### Console auth state (one login per provider)

Account-level console pages (usage, workspace settings) need a signed-in browser; the model audit above does not. The durable convention is keyed by the same `scope` strings as `byok-profiles.json`:

- **Profile dir**: `$COPILOT_HOME/browser-profiles/<scope>/` - a persistent Chromium user-data-dir holding cookies and local storage. It lives outside the workspace and must never be committed.
- **Session name**: `<scope>` (`opencode-go`, `commandcode`, ...).
- **One-time login**: `python3 scripts/audit-console.py --login <scope>` launches `playwright-cli -s=<scope> open --headed --profile <profile-dir> <login-url>` and waits for the redirect off the login page; cookies then persist for every future run.

playwright-cli's default profile is a `Temp\playwright_chromiumdev_profile-*` directory that does not survive - always pass `--profile <profile-dir>` for anything that must persist. Command Code extends the same convention by adding a `commandcode` entry to `CONSOLE_PROVIDERS` in `audit-console.py` once its Studio URL is known.

## Follow this workflow

1. Determine the need: machine manifest setup/update, or a legacy CLI provider profile.
2. Check `$COPILOT_HOME/model-allowlist.json`; if missing/empty, run the guided setup above.
3. Read the provider reference that matches the need:
   - Provider-specific content is grouped by LLM provider under `references/provider/<provider>/` (`cli.md`, plus a `README.md` index) — legacy Copilot CLI reference.
   - Universal/shared mechanisms (env vars, API-key storage, reasoning-effort lookup, CLI account switching) live under `references/shared/`.
4. For legacy CLI, prefer `scripts/byok-profile.ps1` for repeated use or quick switching.
5. Keep secrets out of files. Prefer `${ENV_VAR}` placeholders and user-scoped environment variables.

## Choose the path

### Provider matrix

Read the provider file first:

| Provider | Copilot CLI |
|----------|-------------|
| OpenCode Go | [`references/provider/opencode-go/cli.md`](references/provider/opencode-go/cli.md) |
| OpenRouter | [`references/provider/openrouter/cli.md`](references/provider/openrouter/cli.md) |
| Command Code | [`references/provider/commandcode/cli.md`](references/provider/commandcode/cli.md) |
| Moonshot | [`references/provider/moonshot/cli.md`](references/provider/moonshot/cli.md) |

### Shared references (any provider)

- **Env-var semantics / provider types / wire-format rules**: `references/shared/environment-variables.md` — read for manual one-off CLI setup or token-limit sizing.
- **API key storage or rotation**: `references/shared/api-key-storage.md`.
- **Reasoning-level configuration**: read the grounded per-model lookup `references/shared/reasoning-effort-lookup.md`, then apply `--reasoning-effort` per invocation. Cross-surface mapping (CLI flag ↔ env var ↔ SDK API) lives in the `copilot-cli-subsession` skill's [`copilot-sdk-parity-matrix.md`](../copilot-cli-subsession/references/copilot-sdk-parity-matrix.md).
- **Multiple accounts for one provider (CLI)**: `references/shared/copilot-cli-accounts.md`.

### Other scenarios

- **New provider not yet documented**: create `references/provider/<provider>/` with `cli.md` (mirroring `opencode-go/`), reuse `references/shared/*`, and register it in the matrix above. Keep the provider's model/reasoning-effort rows in the provider file, not in `shared/reasoning-effort-lookup.md`.

## Use the legacy CLI profile manager (Copilot CLI only)

`scripts/byok-profile.ps1` is the legacy Copilot CLI profile manager. Use it only for repeatable Copilot CLI setup, named profiles, or quick switching; Agents window uses the machine-level manifest above and its own language-model configuration.

Run the following commands from the installed `copilot-byok` skill folder (the folder that contains this `SKILL.md`).

Common commands:

```powershell
# List profiles
.\scripts\byok-profile.ps1 list

# Add a profile interactively
.\scripts\byok-profile.ps1 add

# Inspect a stored profile
.\scripts\byok-profile.ps1 show openai

# Run Copilot CLI with a profile for one session
.\scripts\byok-profile.ps1 run ollama

# Apply a profile to the current shell
. .\scripts\byok-profile.ps1 set-env openai

# Opt-in wizard (-i / -Interactive): numbered pickers instead of typing names.
# ALL pickers are account-first: pick the scoping account (or skip), then only
# profiles with a matching `scope` are listed. Consulted ONLY when the name is
# omitted; never auto-triggered (a missing name without -i still fails fast,
# so agents/CI can never hang on a prompt).
.\scripts\byok-profile.ps1 run -i
.\scripts\byok-profile.ps1 show -i
.\scripts\byok-profile.ps1 remove -i
. .\scripts\byok-profile.ps1 set-env -i
.\scripts\byok-profile.ps1 use -i

# Bare -i entry point: account -> scoped profile -> action menu
# (Run / Show / Set-env / Enable-Disable)
.\scripts\byok-profile.ps1 -i
```

Wizard semantics: `q` at any prompt cancels cleanly (exit 0, no side effects); `remove -i`, `add`, and Enable-Disable print a confirmation summary and require an explicit yes before anything is written. **Both wizard run paths — bare `-i` → Run action and `run -i` — then ask whether to enable `--yolo` mode** (Copilot CLI's auto-approve flag; default No, skipped when you already passed `--yolo`, and never asked by explicit `run <name>` so automation stays prompt-free). On `run` with an **explicit** profile name, `-i`/`--interactive` is treated as pass-through and the canonical `--interactive` token is forwarded to Copilot CLI (which defines `-i, --interactive <prompt>`); an explicit `--account` skips the account menu and supplies the scope instead. `use -i` with an empty `accounts` registry errors with guidance, while non-interactive `run` of a non-grouped profile falls back to its legacy `apiKey` field.

Profile fields: `scope` (kebab-case, backfilled by a write-once migration from baseUrl/keyEnv — drives account-first filtering; profiles without one are reachable via the *skip scoping* escape) and `enabled` (absent = enabled; `enabled: false` profiles are kept in the JSON, hidden from `run`/`show`/`set-env` pickers, marked `[disabled]` in bare `-i`/`remove -i`, listed with a marker by `list`, and **refused by `run`/`set-env`** — re-enable via bare `-i` → Enable-Disable).

Pass extra Copilot CLI arguments through `run` (do not pass `--model`; model is sourced from the profile):

```powershell
.\scripts\byok-profile.ps1 run openai --help
```

Profiles are stored in `~/.copilot/byok-profiles.json` or `$env:COPILOT_HOME\byok-profiles.json`.

## Switch between multiple provider accounts

When you have multiple subscriptions for the same provider (for example, **separate OpenCode Go Home and Work subscriptions**), register the accounts once and switch per session — no profile edits needed.

Account keys follow the uniform **`<scope>-<variant>`** convention: the key always starts with the account's `scope` (the same string the account-first wizard filters on), e.g. `opencode-go-home`, `opencode-go-work`, `opencode-zen-home`, `commandcode-goat`. A write-once migration renames legacy keys (`opencode-home`, `opencode-work`, `opencode-zen`, `commandcode`) and updates `activeAccount` on first read.

### 1. Register accounts in `~/.copilot/byok-profiles.json`

```json
{
  "accounts": {
    "opencode-go-home": { "keyEnv": "OPENCODE_API_KEY_HOME", "label": "OpenCode Go (Home)", "scope": "opencode-go" },
    "opencode-go-work": { "keyEnv": "OPENCODE_API_KEY_WORK", "label": "OpenCode Go (Work)", "scope": "opencode-go" },
    "opencode-zen-home": { "keyEnv": "OPENCODE_ZEN_API_KEY", "label": "OpenCode Zen (Home)", "scope": "opencode-zen" },
    "commandcode-goat": { "keyEnv": "COMMANDCODE_API_KEY", "label": "Command Code GOAT", "scope": "commandcode" }
  },
  "activeAccount": "opencode-go-work"
}
```

`keyEnv` holds the **name** of an environment variable with that account's key — never the raw key. `activeAccount` sets the default. `scope` is backfilled automatically if omitted (keyEnv inference) and drives account-first wizard filtering; account resolution also refuses to apply an account whose scope differs from the profile's (falls back to the profile's legacy `apiKey` with a warning).

### 2. Opt profiles in with `accountGroup`

Add `"accountGroup": "opencode"` to each profile that should use the registry (the `add` wizard sets it automatically for the OpenCode Go preset). Profiles without `accountGroup` never participate.

### 3. Manage and switch accounts

```powershell
.\scripts\byok-profile.ps1 accounts
.\scripts\byok-profile.ps1 use opencode-go-work
.\scripts\byok-profile.ps1 run opencode-go-deepseek-v4-flash
.\scripts\byok-profile.ps1 run opencode-go-deepseek-v4-flash --account opencode-go-work
```

Resolution order: `--account` flag → profile `account` pin → `activeAccount`. If nothing resolves **or the account's `scope` differs from the profile's**, the profile falls back to its legacy `apiKey` with a warning. For sub-sessions, pass `-ByokAccount opencode-go-work` to `Invoke-CopilotCliSubSession.ps1`. For the full registry semantics, see `references/shared/copilot-cli-accounts.md`.

## Reference index

References are grouped by **provider** (under `references/provider/`) and by **universal/shared aspects** (under `references/shared/`).

- `references/provider/opencode-go/cli.md`
  - Read when configuring **OpenCode Go** for **Copilot CLI**: prerequisites and keys, base URL + endpoint per family, available-models table with reasoning-effort support, manual env-var examples, GPT-5.6 Luna wire-format matrix + grounded token overrides, profile-based setup.
- `references/provider/openrouter/cli.md`
  - Read when configuring **OpenRouter** for **Copilot CLI**. Covers environment variables, `:floor` / `:nitro` routing suffixes, CLI profile, manual env-var setup, and the empirical per-model audit.
- `references/provider/openrouter/README.md`
  - OpenRouter provider index: harness router + key provider facts.
- `references/provider/commandcode/cli.md`
  - Read when configuring **Command Code** for **Copilot CLI**: prerequisites and keys, base URL, available models with token overrides, manual env-var examples, CLI profiles, multiple accounts.
- `references/provider/commandcode/README.md`
  - Command Code provider index: harness router + key provider facts.
- `references/provider/moonshot/cli.md`
  - Read when configuring **Moonshot (Kimi AI)** for **Copilot CLI**: prerequisites, base URL, available models, proxy setup for `top_p` workaround, profile examples, troubleshooting.
- `references/provider/moonshot/README.md`
  - Moonshot provider index: key facts, model list, special requirements (`top_p` proxy).
- `references/shared/environment-variables.md`
  - Read when you need CLI env-var semantics, provider types, wire-format rules, model requirements, token-override calculation, or offline-mode notes (any provider).
- `references/shared/api-key-storage.md`
  - Read when the user needs secure key storage, persistent Windows environment variables, key rotation, or `${ENV_VAR}` placeholder guidance.
- `references/shared/reasoning-effort-lookup.md`
  - Read when you need the per-model `--reasoning-effort` support lookup and verification workflow (the authoritative source that `copilot-cli-subsession` defers to).
- `references/shared/copilot-cli-accounts.md`
  - Read when the user holds multiple accounts for the same provider (CLI registry, `accounts`/`use`/`--account`, resolution order).
- `references/provider/opencode-go/README.md`
  - Provider index: harness router + key provider facts + usage limits.

## Apply these operating rules

- Prefer `${ENV_VAR}` placeholders over raw API keys in JSON.
- Treat `openai` as the default provider type for OpenAI-compatible endpoints (Ollama, vLLM, Foundry Local, Moonshot, Command Code).
- Set `COPILOT_PROVIDER_TYPE=azure` only for Azure OpenAI and `anthropic` only for Anthropic.
- For GPT-5 class OpenAI models, prefer `COPILOT_PROVIDER_WIRE_API=responses`.
- Use `COPILOT_OFFLINE=true` only when the user explicitly wants Copilot CLI isolated from GitHub services; note that full isolation still depends on the provider endpoint being local or private.
- If the model is not in Copilot CLI's built-in catalog, set explicit prompt and output token overrides instead of assuming Copilot will infer them correctly.
- Provider-specific rules (base URLs, model ID formats, proxy configuration, special requirements) are documented in each provider's `references/provider/<provider>/cli.md` file.

## Configure reasoning effort correctly

Use Copilot CLI's `--reasoning-effort` option for model reasoning level control. The authoritative per-model lookup — which levels a specific model supports and the recommended default — is `references/shared/reasoning-effort-lookup.md` (OpenCode Go focus; method applies to any BYOK model).

- Supported levels: `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` (per-model subset may vary — e.g., DeepSeek V4 models on OpenCode Go only support `low`, `medium`, `high`; `minimal` is newer, verified in CLI 1.0.77).
- Apply it per run, for example:

```powershell
.\scripts\byok-profile.ps1 run dprocess-openai-gpt-54 --reasoning-effort medium
```

For OpenAI models, you may also enable summaries:

```powershell
.\scripts\byok-profile.ps1 run dprocess-openai-gpt-54 --reasoning-effort high --enable-reasoning-summaries
```

### Model compatibility warning

Not all models support Copilot CLI's `--reasoning-effort` levels. If you get an error like:

```text
Model "glm-5.2" does not support reasoning effort configuration (requested: "high").
```

it means the model's API does not expose controllable reasoning effort levels. See `references/shared/reasoning-effort-lookup.md` for the authoritative per-model lookup.

When using models without reasoning-effort support, omit `--reasoning-effort` entirely. The model will use its built-in default reasoning behavior.

The profile system tracks this per model. Profiles for models that do not support reasoning effort set `"reasoningEffortSupported": false`. The `run` command detects incompatible `--reasoning-effort`/`--effort` arguments, **strips them before forwarding to Copilot CLI**, and displays a clear notice.

Do not claim a dedicated `COPILOT_*` environment variable exists for reasoning effort unless `copilot help environment` in the user's installed CLI version explicitly lists one.

## Grounding and evidence standard

When answering questions in this domain, always separate grounded facts from inference:

1. Cite authoritative evidence used (for example, `copilot --help`, `copilot help environment`, provider model docs).
2. State what is directly evidenced versus inferred operational guidance.
3. End with an explicit conclusion:

- `Grounding status: evidence-backed` when all key claims are directly supported.
- `Grounding status: mixed (evidence + inference)` when any recommendation is inferred.

Do not present inferred workarounds (for example wrapper aliases for sticky defaults) as first-class documented product features.

## Calculate token overrides conservatively

When the user asks for `COPILOT_PROVIDER_MAX_PROMPT_TOKENS` or `COPILOT_PROVIDER_MAX_OUTPUT_TOKENS`:

1. Get the model's documented context window.
2. Pick a realistic max output budget for the workload.
3. Reserve a safety buffer for tool calls, system instructions, and multi-turn variance.
4. Compute:

`maxPromptTokens = contextWindow - plannedMaxOutput - safetyBuffer`

Prefer stable values over theoretical maximums. If the user reports context-limit failures, reduce prompt tokens by 5-10% and retry.

### Provider-enforced limits vs theoretical context windows

Some gateway providers (notably **OpenCode Go**) enforce per-request token limits **lower than the model's theoretical context window**. The native DeepSeek V4 Flash model supports 1M context, but OpenCode Go's gateway enforces an effective limit around ~300K for prompt tokens. Using the theoretical 1M to calculate maxPromptTokens (840K) will cause compaction failures with `400 Error from provider (Console Go): Upstream request failed`.

**Empirical approach**: Test compaction at increasing context-usage levels. When compaction fails, derive the provider's effective limit:

```text
maxPromptTokens = successfulCompactionTokens / 0.78
```

For OpenCode Go's DeepSeek V4 models, the empirically validated safe values are:

- `maxPromptTokens`: 325,000
- `maxOutputTokens`: 64,000

This same limit discovery process applies to any provider whose gateway enforces stricter limits than the model's published context window.

## Troubleshoot in this order

1. Confirm the base URL, provider type, model name, and API key source.
2. Confirm the model supports streaming and tool calling.
3. If using a stored profile, run `show` or `list` to verify the saved values.
4. If `${ENV_VAR}` placeholders are used, confirm the environment variable actually exists.
5. If long-context models fail, add or lower explicit max prompt and output token overrides.

## Related skill

For MCP server configuration rather than model-provider configuration, read `../copilot-cli-mcp-config/SKILL.md`.
