---
name: ship-landing
description: Load when a ship requests review registration or reports a PR or ready branch, when deciding or monitoring landing, and before task cleanup.
user-invocable: false
metadata:
  internal: true
---

# Ship landing

For PR-based ship tasks, the ready signal depends on mode: `no-mistakes` reports `done [at=<epoch>]: PR <url> checks green` after CI is green, while `direct-PR` reports `done [at=<epoch>]: PR <url>` after opening the PR, each only for a non-draft PR; a lane that deliberately holds a draft declares a wait instead, and `bin/fm-pr-check.sh` refuses to arm merge monitoring on a draft.
Before a publishing ship can report done, handle its `blocked [key=review-registration]: register review <url>` request from the existing status channel.
The worker sequence is owned by `bin/fm-dod-lib.sh`'s generated definition of done.
Run `bin/fm-pr-check.sh <id> <PR url>` with the URL copied from that registration request (or an older ready signal or resolved checks-green `fm-crew-state.sh` line) - it records `pr=` and the forge's `pr_head=` when available in the task's meta and arms the watcher's merge poll, which also wakes the supervisor if the ready PR/MR later degrades (failing check, failed head pipeline, merge-train drop) so the worker can be steered to fix it.
With `config/pr-register-scan` present, the watcher can record ready task PRs during its check sweep, including replacing a named PR; see [`docs/configuration.md`](../../../docs/configuration.md#pr-registration-scan-configpr-register-scan) for the full rule. Handle a `check: pr-register:` notification as you would the same result from a manual run.
`bin/fm-dod-lib.sh` owns the named-head gate on that ready signal: a ship `done:` whose named head exists only in the worker's disposable copy is not ready (`bin/fm-crew-state.sh` reports blocked, `bin/fm-pr-check.sh` refuses to register, and a secondmate does not publish that done upstream).
Of those readers only `bin/fm-pr-check.sh` fetches the copy's remotes before it decides, and a no-mistakes pipeline pushes from its own clone, so a no-mistakes ready signal can read blocked until that registration has run: register it before steering.
A refusal that says it could not refresh a remote decided on the last-known refs, so retry it once that remote is reachable.
Otherwise that blocked reading is the gate working, not a stuck worker, so steer the worker on the commit the refusal names rather than waiting.
For a `forge=external` registration request, run `bin/fm-review-check.sh <id> <review url>` rather than `bin/fm-pr-check.sh`, which records `review=` and arms no merge watch, then always escalate the review URL to the captain whatever the yolo setting, because firstmate can neither observe nor perform its approval or merge.
A direct-PR worker pushes that commit to its PR branch, and a local-only worker commits it on its ship branch.
A no-mistakes worker re-validates it with /no-mistakes so the pipeline stays the one publisher; it never pushes from its copy.
After registration succeeds, confirm the exact registered URL through the task's steering inbox so the worker can resolve its registration request and retry done.
If registration fails, steer the worker with the refusal and keep the request open; do not confirm success.
Do not wait for a done event or rely on the optional registration scan to service a blocked registration request.
Tell the captain the PR's full `https://...` URL copied from the worker's ready line, the resolved checks-green crew-state line, or the task's `pr=` metadata, a concise outcome summary, and the no-mistakes risk level when applicable.
A captain instruction to merge is explicit authority; `yolo` is the only standing routine merge authority.
For any custom `state/<id>.check.sh` you write yourself, keep it an ordinary single-link mode-`0700` file, print one line only when firstmate should wake, print nothing otherwise, finish before `FM_CHECK_TIMEOUT`, then bind its current bytes with `bin/fm-check-register.sh <id>` before the watcher may execute it.
Retire a custom check only through `bin/fm-check-unregister.sh <id>` (or `bin/fm-teardown.sh` for a spawned task); never hand-compose an `rm` with `$STATE`/`$ID`.

Before cleaning up any ship or scout task, apply `AGENTS.md` section 6's rule that firstmate captures on a worker's behalf: list the report's numbered knowledge-base candidates with `bin/fm-kb-candidates.sh list <id>` and, whenever the `kb-capture` skill is available to this home, file each candidate as a proposal through that skill's proposal-first flow, never applying it.
Use the installed capture verifier and its canonical inbox. When a private exchange is configured, share only the authorized proposal before filing. Resolve conflicts or missing verification before cleanup.
Give the watcher the same `AGENT_KB_PATH` and `AGENT_KB_EXCHANGE` settings as the filing shell. If either setting changes, restart the home-scoped watcher through the active harness's supervision protocol with the updated environment.
If `kb-capture` is absent, route each candidate under `AGENTS.md` section 6, including any external tier declared by the home. Use the checked `data/learnings.md` fallback only for candidates that section 6 assigns there. Put the candidate comment on the same line as the nonempty lesson bullet. A lesson pending external capture cannot satisfy filing. A broken capture installation requires repair.
Record every outcome with `bin/fm-kb-candidates.sh`. Use `filed` for a verified proposal ID or the checked learnings file. Use `declined` with a short reason for an intentional decline or after capture or handoff to another owner. Name that destination in the reason. The helper's header defines the metadata record and task note.
Cleanup requires a current outcome for every listed candidate; [`bin/fm-kb-candidates.sh`'s header](../../../bin/fm-kb-candidates.sh) owns candidate identity, renewal rules, and empty-section handling.

The watcher owns teardown of a merged lane whose merge poll is armed, including a PR merged through `bin/fm-pr-merge.sh`, when the lane is parked or its home has `config/auto-land` ([`docs/configuration.md`](../../../docs/configuration.md#park-on-review)). Otherwise, firstmate tears it down after landing is confirmed.
A lane parked on review (`bin/fm-park.sh`) has no agent and relaunches itself on review activity; `bin/fm-park.sh park <id>` parks one clean lane on request and `bin/fm-park.sh resume <id> --trigger <text>` relaunches one by hand.

Tear down any other ship task only after landing is confirmed.
A teardown refusal for uncommitted or unlanded work is a stop-and-investigate result, never an obstacle to bypass.
Never force teardown without explicit discard authority.
After successful teardown, record completion, retain only the configured recent Done history, and re-evaluate queued work whose blockers and time gates have cleared.

A secondmate is persistent and an empty queue is healthy.
Retire one only on an explicit captain or main-firstmate decision, after loading `secondmate-provisioning`; its home must contain no work under way, and forced discard still requires explicit captain authority.
