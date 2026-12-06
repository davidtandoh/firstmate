# Firstmate (Omnigent Bundle)

This directory is the canonical Omnigent-native Firstmate bundle inside
`davidtandoh/firstmate`. The Bash/terminal-mux runtime (`bin/` and
`bin/backends/{rex,herdr,tmux}.sh`) remains in the same repository for
Rex, Herdr and tmux, while this bundle drives Omnigent natively. Both
runtimes share the **same operational home** (`~/workspace/firstmate` on
the Mac mini; `/home/fm/workspace/firstmate-k8` on K8):

- **Shared truth:** `projects/<repo>`, `data/{projects.md, secondmates.md,
  captain.md, captain-shared.md, learnings.md, backlog.md}`, and
  `config/{crew-dispatch.json, secondmate-harness, claude-accounts}`.
- **Isolated runtime state:** Bash Firstmate exclusively owns `state/`;
  Omnigent Firstmate never mutates `state/` and sets `skills: none` on the
  desk spec so it skips Bash Firstmate's repo `.claude/settings.json`
  lock/watcher hooks while keeping all bundled `omnigent/skills/` active.

```text
Captain → Mac mini Firstmate desk ──→ local workers (sys_session_send + args.workspace)
              │          ↑                 │
              │          └── inbox reply ──┘
              │
              ├── heavy / Linux / overflow (sys_session_create placement=host + sys_session_message)
              ▼
          K8 Secondmate desk ───────→ local K8 workers (sys_session_send + args.workspace)
              ↕
       Git-backed home (data/, projects/, config/)   External Keel / quota-axi
```

The desk can recover project context from the home after a new chat starts.
Keel runs independently, including when Omnigent is unavailable.

## Install and update on an Omnigent server

Install or replace the reusable `firstmate` agent in place across all
connected hosts without restarting the server:

```bash
# From a local checkout:
omnigent agent add ./omnigent --server http://127.0.0.1:52131

# Or directly from GitHub:
omnigent agent add davidtandoh/firstmate/omnigent --server http://127.0.0.1:52131
```

To allow cross-host worker launches (`sys_session_create` with
`placement="host"`, e.g. Mac mini desk launching workers on `david-k8-plus`),
enable `OMNIGENT_FEATURES=scripted_sessions` on the Omnigent server.

## Start a desk

1. Configure Claude Code (`claude-native`, including optional named accounts
   such as `guidex` via `providers.claude-guidex.config_dir`) and the worker
   harnesses you intend to use. The desk itself runs on `claude-native` so
   multi-account selection (`account: "guidex"`) works on both Mac mini and
   K8 while `skills: none` skips Bash Firstmate's repo hooks. The seven worker
   names follow Polly. Pi is headless. Claude Code, Codex, Antigravity,
   OpenCode, Cursor and Hermes use native harnesses.
2. Start your `firstmate` session directly inside `~/workspace/firstmate`
   (or set `FIRSTMATE_HOME` to your operational home). The desk sets
   `skills: none` so it skips Bash Firstmate's `.claude/settings.json`
   session-lock and watcher hooks while reading `data/projects.md`,
   `data/secondmates.md`, `data/captain.md`, `data/backlog.md`,
   `config/crew-dispatch.json`, and `projects/` directly.
3. Start a new `firstmate` session from the Omnigent Web UI with workspace
   `/Users/davidtandoh/workspace/firstmate` (or run
   `cd ~/workspace/firstmate && omnigent run --server http://127.0.0.1:52131 --agent firstmate`).
   Ask for `/bearings`, name the project and grant the required scope.
4. Ask for `/stow` to record progress under `data/`. For away work, approve
   an `/afk` charter under `data/charters/` and read its return envelope
   under `data/returns/`. Never touch `state/` (owned by Bash Firstmate).
   Omnigent's `chat.db` holds the conversation.

## Choose a pattern

| Skill | Expected result |
| --- | --- |
| bearings | Orientation from shared data/ and projects/, stow checkpoint or away-work return |
| crew-dispatch | Live model, effort and quota-floor routing from config/crew-dispatch.json |
| builder-verifier | Frozen diff, opposite-vendor review and no-mistakes receipt |
| fanout | Disjoint worktrees, conflict pre-check and one receipt per lane |
| best-of-n | Two or three candidates ranked against the same scorecard |
| council | Three fresh opening answers, critiques and a decision for the captain |
| specialist-review | Four review lenses and a frozen JSONL findings file |
| secondmate-fleet | Cross-host workers or remote Secondmate desks without Bash hook collisions |
| pr-merge | Stateless live GitHub preflight (`bin/fm-pr-preflight.sh`) + Omnigent 1-click merge approval |
| verbatim-envelope | A byte-exact TaskEnvelope and matching SHA-256 receipt |
| super-team | A Git-backed StagePipeline with dependencies and human gates |

## Runner policies

The desk uses Polly's blast-radius and declared-purpose policies and counts
both session sends and creates toward six dispatches per turn. Approvals
have a one-day timeout. The desk and each declared worker load the merge
and protected-scope policies because workers evaluate their own specs.

- **Merge authority.** All declared workers enforce `mode: human_only` (raw
  `git merge` and `gh pr merge` are denied). The `firstmate` desk enforces
  `mode: ask`: after read-only preflight via `bin/fm-pr-preflight.sh` (which
  never writes `state/`), top-level `gh pr merge <url> --merge --match-head-commit <sha>`
  pauses for interactive 1-click captain approval at the tool call. Text in a
  task envelope cannot grant itself merge authority.
- **Protected scope.** Gated shell and file-write tools check explicit paths,
  command operands, working directories and local Git remote URLs, including
  push URLs. They deny the bigspark organization and the station's
  `~/workspace/infra`. Direct GitHub tool writes require an identifiable
  repository. Explicit station workspace placements are checked. A remote
  SSH shell on the station has no verifiable working directory and is denied.
  Use literal paths for gated commands. Unknown write destinations, dynamic
  path expressions and unparseable shell syntax block the operation.
  Keep chained directory changes bounded and explicit.
  Keep the runner and tools in the same filesystem namespace. Supply absolute
  worktree paths when handing off work.
- **Dispatch admission.** On each send or create, the runner reads the
  optional files below from its own environment. An unset variable disables
  its source. A configured source must be a regular file with an absolute
  path, at most 64 KiB and updated within five minutes. An unreadable,
  malformed or expired report blocks dispatch. The desk can still drain its
  inbox and tell the captain what needs attention.

| Runner variable | Report expected from an external publisher |
| --- | --- |
| `FIRSTMATE_KEEL_STATUS_FILE` | A local projection such as `{"status":"GREEN"}`. RED or unknown blocks dispatch. |
| `FIRSTMATE_QUOTA_FILE` | A `quota-axi --json` report with a nonempty `providers` list. Each record names its `provider` and has `state.status` equal to `fresh`. An `auth_required` record blocks all dispatch, including requests for another vendor. |

Publish snapshots atomically from outside Omnigent. Keep them read-only
to the desk and workers. The admission policy never launches Keel or
quota-axi. After a denial, restore the provider's authentication or the
governor's health, refresh the report and retry the original dispatch.

Policies inspect the tool calls a harness exposes. Native Antigravity
reports actions after execution. For that worker and Debby's Gemini head,
use a host identity with read-only inputs for reviews and no access to
protected repositories, station credentials or the governor. Use host
permissions to cover implicit destinations, shell scripts, alternate tool
surfaces and child bundles. Only dispatch a custom bundle whose guardrails
and workspace the captain has approved.
