---
name: crew-dispatch
description: Select worker harness, model, effort and quota floor from the shared config/crew-dispatch.json and config/claude-accounts files in FIRSTMATE_HOME.
---

# Crew Dispatch Routing

1. Read `config/crew-dispatch.json` from `FIRSTMATE_HOME` (default
   `~/workspace/firstmate`). Treat it as the captain's live routing table —
   never invent separate hardcoded model preferences when a matching rule
   exists there.
2. Match the task against each rule's `when` criteria (planning/review,
   visual/UI polish, routine implementation, diagnosis, etc.) and honor its
   ordered `use` fallback list (`harness`, `model`, `effort`, `provider`,
   and `floor.min_percent`) plus its `note` guidance.
3. Cross-check against live readiness (`sys_session_get_info`
   `configured_harnesses`) and `quota-axi` headroom:
   - Skip a rule candidate whose remaining quota is below its declared
     `floor.min_percent` and move to the next candidate in `use`.
   - Never silently route around a provider reporting `auth_required`;
     record the provider, status and recovery step and escalate to the
     captain.
   - Read `config/claude-accounts` (and Omnigent's `claude_accounts`
     readiness) when selecting between multiple configured Claude accounts.
4. Map `crew-dispatch.json` harness names to Firstmate workers:
   - `codex` → worker `codex` (`codex-native`)
   - `claude` → worker `claude_code` (`claude-native`)
   - `agy` / `antigravity` → worker `agy` (`antigravity-native`, read-only
     or task-scoped host only because policy audit is post-execution)
   - `opencode`, `cursor`, `hermes`, `pi` → matching worker names
5. For independent review (`builder-verifier`), select the opposite vendor
   from the builder in a fresh session, never the builder thread.
6. Read `config/secondmate-harness` when launching or delegating to a
   Secondmate on another host (`secondmate-fleet`).
