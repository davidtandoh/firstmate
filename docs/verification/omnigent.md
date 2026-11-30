# Omnigent verification

This record separates launch propagation, process liveness, native supervision, and trace export.
[Configuration](../configuration.md#omnigent-launch-mode-configomnigent--fm_omnigent) owns setup and limits; [architecture](../omnigent.md) owns component boundaries.

## Fresh-session handoff verification

On 2026-10-19, `bash bin/fm-test-run.sh tests/fm-fresh-session.test.sh` returned `total=1 failed=0 skipped_gate=0`.
The isolated fixtures exercised launch ordering, unchanged ownership on preflight failure, launch failure and timeout, takeover rejection, old-session stop failure, and restoration after the replacement exits.
The regression suite also covers stale-anchor recovery after a completed handoff with the retained token, and preservation of set, unset, and empty caller account environments across an existing tmux server.
`tests/fm-omnigent.test.sh` also covers the fresh primary's title, initial prompt, and explicit native handoff environment.
These fixtures do not prove a real Claude primary's full stow-to-replacement transition.

The complete real-session handoff remains unverified.
On the same date, `agent-kit observe serve status --json` reported Omnigent `0.18.0`, `status=drifted`, and `reason=serve_redactor_source_drift`.
The existing launcher refuses that service state before creating a replacement.
Other primary harnesses and secondmate homes remain outside the fresh command's supported scope.

## Worker session lifecycle verification

On 2026-10-30, Omnigent's session schema documented `PATCH /v1/sessions/{id}` labels as an upsert that leaves other keys untouched, and its route merged the requested labels into the stored set.
A read of a live wrapped worker's own session on the managed service returned `status=running`, `runner_online=true`, and `archived=false`.
`bash bin/fm-test-run.sh tests/fm-omnigent.test.sh` covers recording, generation checks, label confirmation, and archive targeting and failure at a service double.
The focused command `bash tests/fm-omnigent.test.sh --probe` covers the [native-owner verdict contract](../omnigent.md#worker-session-lifecycle) across live, stopped, and missing attach endpoints.
It also checks reachable and disconnected session records with 170,000 bytes of padding, with a six-second bound on each complete probe.
`bash tests/fm-control-relaunch.test.sh --close-barrier` selects fixture regressions for the [worker lifecycle contract](../omnigent.md#worker-session-lifecycle), including delayed same-generation identity recovery after refused retirement.
`bash tests/fm-omnigent.test.sh --retirement` selects isolated retirement fixtures for replay after binding replacement, unknown-stop retention across restart, foreign-home refusal, byte and sweep limits, deadlines, and serialization with probes, cleanup, exit confirmation, and naming.
The fixtures print elapsed time, request count, receipt bytes, and peak resident memory relative to a bare Bash baseline; memory measurement explicitly skips when `/usr/bin/time` supports neither `-l` nor `-v`.
`tests/fm-teardown.test.sh` covers descendant cleanup; `tests/fm-fresh-session.test.sh` covers the separate primary-session handoff.
These are fixture results; archive and dead detection against a restarted live server are not claimed.

On 2026-11-28, with Bash `5.3.20(1)-release`, `bash tests/fm-control-relaunch.test.sh --codex-detach` returned `ok - Codex detach stops only its native owner; unconfirmed native stops withhold replacement`.
`bash tests/fm-control-relaunch.test.sh --already-detached` selects the serve-switch regression and returns `ok - serve-switch detach recovers exact Codex sessions and refuses unreachable or mismatched owners`.
That fixture starts with an already-detached client, confirms exact-session stop before retirement, and checks exit and relaunch refusal for unreachable servers, mismatched session identities or wrappers, and ineffective stop acknowledgements.
The isolated API fixtures exercise the [Codex native-stop boundary](../omnigent.md#worker-session-lifecycle) for exit and relaunch with ordinary session records and records containing 170,000 bytes of padding.
They also cover a rejected stop, an invalid acknowledgement, an unchanged native owner, an active response after acknowledgement, a server that becomes unreachable after attach exit, and refusal to send a stop event for a foreign session, server, generation, or wrapper.
These fixtures exercise the protocol through the shared lifecycle executable; they do not claim a live Codex or Herdr stop.

On 2026-11-30, with Bash `5.3.20(1)-release`, `bash tests/fm-omnigent.test.sh --stop-proof` and `bash tests/fm-control-relaunch.test.sh --stop-proof` returned exit 0.
They select the fixture regressions for [saved stop proof](../omnigent.md#saved-stop-proof) and [launches that never reach the runtime](../omnigent.md#launches-that-never-reach-the-runtime).
The cases run a standalone exit followed by a separate cleanup or relaunch command on tmux, and a separate relaunch on the fake Herdr adapter.
They also cover archive success and failure, a lost stop acknowledgement, a receipt that cannot be saved, and each mismatched generation, session, server, home, runner, wrapper, response, attach client, and receipt shape.
The launch cases cover a failure before the runtime, a launch that reached the runtime without a session record, a late session identity, a changed generation, an unsafe receipt, and a launcher that is still running.
On the same date, exact-session reads on the managed service (Omnigent `0.23.0`, `37fa5572`) returned a `runner_id` of the form `runner_token_<32 hex>` both for a running worker with `runner_online=true` and for a stopped Codex worker with `runner_online=false` and `status=idle`.
These are fixture results plus two read-only observations; they do not claim a live Codex stop, a live Herdr endpoint, or a runner restart.

`FM_CODEX_NOTIFY_LIVE=1 bash tests/fm-codex-notify-live-e2e.test.sh` runs its wrapped mode against a scratch Omnigent server with its own config, data, and database, started from the managed executable with every inherited `OMNIGENT_*` and `OTEL_*` variable removed.
It starts the scratch host before launching, because a cold host missed the wrapper's 30-second connect window on a loaded machine.
On 2026-10-30, with Codex `0.166.0` and Omnigent `0.20.0` (`bbda8af3`), it reported `ok` for both direct and wrapped modes and exited 0.
The managed service's session list had 24 sessions and none titled `home · wrapped` before and after the run.

## Launch-title verification

On 2026-11-30, with Bash `5.3.20(1)-release` and Python `3.14.7`, these focused executable fixture checks returned exit 0:

| Command | Final assertion |
| --- | --- |
| `bash tests/fm-omnigent.test.sh --receipt-lock` | `ok - receipt lock wait respects the launch readiness budget` |
| `bash tests/fm-omnigent.test.sh --early-host` | `ok - early remote identity survives absent host binding and rejects foreign or stale ownership` |
| `bash tests/fm-remote-secondmate-trace-context.test.sh --readiness` | `ok - remote wrapped submission, receipt, expiry and generation checks share the host readiness contract` |

The receipt test holds the real metadata lock for twelve seconds.
The early-host test covers absent host binding, eventual expected-host verification, a concrete foreign host, retirement, and supersession.
The remote test drives the real parent spawn, SSH entrypoint, host-local spawn, and readiness query through the isolated transport and service fixtures.
It checks pending submission, a delivered receipt, startup expiry, generation rejection, and replacement metadata refresh.
These results do not claim a live remote machine or a real model's interpretation of the receipt instruction.

On 2026-11-29, with Bash `5.3.20(1)-release` and Python `3.14.7`, `bash tests/fm-omnigent.test.sh --launch` returned exit 0 with these readiness assertions:

```text
ok - fragmented early session identity survives a later binding failure
ok - launch readiness requires this generation and both identity and brief consumption
ok - unconfirmed launch fails within its budget without discarding its session
```

The isolated fixture emits the early identity, then fails binding, and confirms that only that generation retains the session.
It also executes the public readiness and acknowledgement commands, rejects stale and late acknowledgements, and verifies the crew-state projection.
The full suite tests the legacy `Web UI` carrier, rejected early server identity, and the delivered ship, scout, Claude record, and secondmate receipt commands.
These are deterministic protocol fixtures, not a live agent's interpretation of the receipt instruction.
The [launch readiness boundary](../omnigent.md#launch-readiness) is shared by the Claude, Codex, Kiro, and Antigravity wrappers before backend submission.
It does not change the launch adapters for tmux, Herdr, zellij, Orca, cmux, Paseo, rex, tern, or hc; T3 Code continues to refuse wrapped launches.
No new live wrapper or pane-backend validation was run for this change because the task excludes shared-service and live-agent lifecycle changes.

The deterministic launch-title regression runs with `bash bin/fm-test-run.sh tests/fm-omnigent.test.sh`.
Its isolated CLI and API fixtures verify role titles, Unicode, exact-session targeting, launch/GET/PATCH ordering, rejected identities, bounded failures, retry after a slow or failed first response, the unnamed-session status event and cleanup fallback, stderr bytes, foreground exec identity, signals, and native exit status.
Remote launch and recovery propagation run with `bash bin/fm-test-run.sh tests/fm-remote-secondmate-trace-context.test.sh`.
These are fixture results, not empirical proof of the vendor's rendered session record.

The real-wrapper refresh command is `FM_OMNIGENT_LIVE=1 bash bin/fm-test-run.sh tests/fm-omnigent-live-e2e.test.sh`.
It checks each installed wrapped harness without an initial model prompt, reads the title from its exact owned session, and retains the native liveness, composer, control, and isolated cleanup checks.
On 2026-10-15, the canonical Herdr lab helper refused before any native session launched because it requires exactly one running default session and this host had none.
Real-wrapper title proof was therefore not executed.
Confirmation in the Omnigent Sessions list remains unverified.

## Codex final-response acceptance

Observed on 2026-10-01 on macOS with Kit-managed Omnigent `0.16.0.dev0 (dc4f1ffa, built 2026-10-01T07:40:01Z)`, Codex `0.159.2`, Herdr `0.9.1`, and MLflow SDK `3.15.2`.
`agent-kit observe serve status --json` reported `running` with `server_url=http://127.0.0.1:6767`.
The launcher selected the managed runtime from the status response's `state_file` and used its `client_environment`.

An isolated home and preallocated, agent-free endpoint in a named Herdr lab ran:

```sh
FM_OMNIGENT=on bin/fm-spawn.sh omni-codex-proof --relaunch \
  --harness codex --model gpt-6-sol --effort low
```

The launch started with `LC_ALL=C LC_CTYPE=C` and used the existing isolated worktree without allocating or changing a shared worktree-pool slot.
The worker ran a bounded environment probe, sent `OMNI_WORKING_013` as commentary, and returned a distinct `OMNI_FINAL_013` final reply.
The native tool output was:

```text
OMNIGENT=1 FM_OMNIGENT=on FM_TASK_ID=omni-codex-proof
```

The task's turn-end hook created `state/omni-codex-proof.turn-ended` automatically.
Neither the probe nor the worker wrote that marker directly.
`bin/fm-control.sh omni-codex-proof exit` returned `stopped omni-codex-proof harness=codex backend=herdr` with the isolated endpoint and worktree.
The backend then reported `dead`, and the conversation's terminal resource list was empty.
The named lab helper completed teardown and verified the unchanged running default fleet.

MLflow at `http://127.0.0.1:5051` retained trace `tr-9c4e2a47c104c2c4d10ea55381125437`, status `OK`, with an `agent:codex-native-ui` span for conversation `0877157ea5174f0fa580781a779c7d64`.

| Field | Observed value |
|---|---|
| `trace.data.request` | Contains `OMNI_REQUEST_013` and `password=[REDACTED]`. |
| `trace.data.response` | JSON string `"OMNI_FINAL_013 password=[REDACTED]"`. |
| Agent span `output.value` | Native final reply `OMNI_FINAL_013 password=[REDACTED]`. |
| Agent span `agent.kit.session.transcript` | Separate user request and assistant final-reply items, with synthetic password redaction. |

The working-note marker was absent from both response fields.
The original synthetic password value was absent from the request, response, and agent span attributes.
The check read the actual response fields and role-separated transcript items; a requested reply quoted inside a user prompt cannot satisfy it.

The verification used `MlflowClient(tracking_uri='http://127.0.0.1:5051')` with this session-scoped query:

```python
client.search_traces(
    locations=['1'],
    filter_string="metadata.`mlflow.trace.session` = '0877157ea5174f0fa580781a779c7d64'",
    max_results=100,
    page_token=page_token,
)
```

The verifier bounded pagination to ten pages and selected the `agent:` span with a matching `session.id`.
The successful query returned 46 traces, including terminal transport traces; checking only the ten newest traces would miss the agent result.
This proves final-response export for the tested worker and runtime versions; the Kit owns the export implementation.
It does not prove continuous observation-service availability: the Kit redactor has also safe-stopped with `transcript-not-settled` after MLflow forwarding timeouts.
That external Kit availability issue is tracked separately from Firstmate's launch integration.

## Codex primary-to-crewmate acceptance

On 2026-09-29, a wrapped Codex primary executed the real spawn entrypoint with `--relaunch --harness codex --model gpt-6-sol --effort low` for one preallocated, agent-free Herdr endpoint in an existing isolated worktree.
Using the replacement launch path avoided allocating or changing a shared worktree-pool slot.
This proves the primary-to-worker launch boundary, not fresh worktree allocation or the primary's watcher lifecycle.
The primary's tool process reported `OMNIGENT=1 FM_OMNIGENT=on`.
The spawn call removed `FM_OMNIGENT` from its own environment, so mode selection used the native `OMNIGENT=1` marker.
The worker's tool process reported:

```text
OMNIGENT=1 FM_OMNIGENT=on FM_TASK_ID=omni-codex-proof
```

Worker metadata recorded `harness=codex`, `omnigent=on`, `model=gpt-6-sol`, and `effort=low`.
The worker completed its initial request, then read and acknowledged a durable `fm-send` message by moving it into `handled/` and returning `OMNI_STEER_009_ACK`.

This run used Omnigent `0.16.0.dev0 (d8208e80)` and Codex `0.157.1`.
The current acceptance above verifies the later runtime's turn-end, exit, and final-response boundaries with one worker; it does not repeat the primary's watcher lifecycle.

## Wrapper attribution and composer boundary

On 2026-09-29, Herdr `pane process-info` reported a `python3.12` foreground wrapper.
On macOS, that response contains the process name, `argv0`, and PID but omits the full arguments.
Reading that exact PID with `ps -o command= -p <pid>` showed the managed `python3`, the managed `omnigent` entrypoint, and `codex --server` in order.
The shared classifier recognized that ordered shape.

A paired capture on 2026-09-29 found the native `›` glyph in Codex's own tmux screen and an underscore in the outer Herdr screen.
The attaching tmux client reported `client_utf8=0` under `LC_ALL=C`.
Reattaching that same terminal with `LC_ALL=en_US.UTF-8` restored the glyph; the unchanged shared composer classifier returned `empty`, and `fm-control exit` returned `stopped`.
Firstmate now selects an installed UTF-8 locale for the attaching client.
The portable fixture keeps an underscore composer `unknown` and proves that real drafts remain `pending` beside the Omnigent footer.
The live guard deliberately launches from an ASCII supervisor locale.
The current acceptance above confirms a fresh native launch and control exit from that ASCII supervisor locale.

### 2026-10-12 conversation footer

The initial live check used Darwin `23.6.0`, tmux `3.6b`, Claude Code `2.1.296`, and Omnigent `0.16.0.dev0 (5d0cf5e8, built 2026-10-12T21:28:49Z)`.
A bare empty `❯` fixture classified `empty` without the wrapper's conversation banner and `pending` with the banner directly below it before the fix.
[Conversation banner and draft protection](../omnigent.md#conversation-banner-and-draft-protection) owns the current wrapper contract.
`tests/fm-composer-lib.test.sh` covers classification and selected-content extraction for banner removal, rejected hostname aliases, and multiline drafts containing blank rows, prompt glyphs, shell examples, and box drawings, with and without a banner.
It also checks that later shells invalidate selection and later composers supersede the earlier native envelope.
`tests/fm-backend-herdr.test.sh` checks that the doorbell rings for the empty fixture and defers for ordinary and multiline drafts, including shell examples and box drawings.

Before the review correction, a real wrapped Claude session launched on a private tmux socket with `bin/fm-omnigent.sh run claude --dangerously-skip-permissions ''`.
The check captured the outer viewport with `tmux capture-pane -p -e`, then read `fm_composer_classify_screen` with `styled=1`, `cursor=0`, `identity=1`, and `claude<TAB>idle`.
The check typed a draft without Enter, captured it again, and deleted only that session's terminal resource during cleanup.
No model prompt was submitted.
This live check has not been repeated after the review correction.
Observed output:

```text
claude=2.1.296 (Claude Code) tmux=tmux 3.6b
wrapped cursorless verdict=empty
wrapped draft verdict=pending
```

The live refresh command for native composer shapes and a modeled conversation footer is:

```sh
FM_COMPOSER_MATRIX_LIVE=1 bin/fm-test-run.sh tests/fm-composer-matrix-live-e2e.test.sh
```

On this date, Codex `0.162.1` passed both the native idle check and the modeled footer check with `empty`.
Claude `2.1.296` and OpenCode `1.18.31` failed the native idle check with `pending` before reaching the modeled footer check.
Those native-guard failures remain open; the wrapped Claude check above is separate evidence and does not make the full matrix green.
Pi, Grok, Kimi, Muse, and Zellij were absent and were reported as unverified.
This check did not run Herdr lifecycle commands or repeat the Mac mini's parent-message recovery.

## Remaining live boundaries

| Check | Observed result |
|---|---|
| Codex turn-end notification and control exit | Passed on the 2026-10-01 runtime above; the current native-stop path has only [fixture coverage](#worker-session-lifecycle-verification). |
| Codex interrupt and recovery | The replacement launch path passed on an agent-free endpoint; interrupt and replacement of a running worker remain unverified. |
| Claude 2.1.284 wrapper | The real Python wrapper classified as alive; native startup stopped at external-import consent. |
| Claude native exit | Passed on `2.1.286` in the live guard below; busy hooks and steering were not exercised. |
| Kiro and Antigravity wrappers | Passed in the live guard below; Kiro exited natively, while Antigravity control safely refused its unknown composer. |
| Remote secondmate | Local fixtures cover propagation, destination service selection, and a wrapped parent relaunching a previously native secondmate; no live remote-host acceptance is claimed. |

These results do not establish complete wrapped supervision.
The existing Codex semantic busy-state boundary also remains `unknown`; wrapping does not supply a verified busy source.
The earlier Claude test terminal was closed through Omnigent's session-scoped terminal resource API with an empty terminal-list read-back.
That cleanup is not Claude native `fm-control` exit evidence.

## Portable regression commands

```sh
LC_ALL=C LC_CTYPE=C bin/fm-test-run.sh \
  tests/fm-omnigent.test.sh \
  tests/fm-omnigent-preflight.test.sh \
  tests/fm-omnigent-recorded-binding.test.sh \
  tests/fm-composer-lib.test.sh \
  tests/fm-remote-secondmate-trace-context.test.sh \
  tests/fm-remote-secondmate-relaunch.test.sh \
  tests/fm-secondmate-restart.test.sh \
  tests/fm-tmux-agent-liveness.test.sh
```

The local contract test executes the launch delivered to ship, scout, and secondmate panes and observes the explicit native arguments and environment at a service double.
It checks marker detection, home policy, malformed settings, service refusal before metadata publication, ordinary native launches, backend propagation, dispatch preservation, and the attaching client's UTF-8 locale.
It also checks readiness-selected web activation, retained headless rollback, fresh selection on full preflight paths, and refusal of malformed, oversized, unsafe, or inconsistent readiness data.
For the [worker preflight handoff](../omnigent.md), `tests/fm-omnigent-preflight.test.sh` covers single-use consumption, generation and launch-context refusals, executable changes, and health failure.
Its capability-cache fixtures cover reuse, per-harness separation, exact nanosecond identity beyond binary64 precision, invalidation, fresh status and readiness checks, unsupported capabilities, dry-run state preservation, and symlink refusal.
The SSH fixture executes the actual remote entrypoint and remote spawn, checks destination service resolution, and exercises both a wrapped parent's relaunch of a previously native secondmate and recovery without an inherited marker.
The relaunch metadata regression checks the destination-confirmed mode, and the restart regression checks that the parent's mode crosses the transport with its resolved profile.
The remote-server cases in `tests/fm-omnigent.test.sh` cover host identity, online-host confirmation, parent-server selection without a local Kit, binding propagation, and invalid preflight handoffs.
`tests/fm-omnigent-recorded-binding.test.sh` covers cleared-environment send and lifecycle requests, real-draft protection, unbound behavior, and session capture under record-lock contention for both local and HTTPS servers.
These fixture cases do not establish live remote-host acceptance.
The tmux test uses real Python processes with deliberately uninformative process names, plus server and unrelated-script negatives.
It covers both the observed script entrypoint and the supported exact `python -P -m omnigent.cli <harness>` form; the latter has no native-launch observation in this record.

### Launcher selection verification

On 2026-10-11, the schema-version `1` service double passed `bash bin/fm-test-run.sh tests/fm-omnigent.test.sh` with `FM_TEST_SUMMARY total=1 failed=0 skipped_gate=0`.
The test checks selection for Claude, Codex, Kiro, and Antigravity and observes the executed path through a primary launch.
This is portable contract evidence; live generation cutover and acceptance remain separate operator work.

## Live Herdr guard

```sh
HERDR_LAB_HELPER=/absolute/path/to/firstmate/bin/fm-herdr-lab.sh \
FM_OMNIGENT_LIVE=1 bin/fm-test-run.sh tests/fm-omnigent-live-e2e.test.sh
```

The guard uses a named non-default lab for every Herdr call, including control subprocesses, and tears it down through the same helper.
It checks installed Claude, Codex, Kiro, and Antigravity wrappers and reports absent optional harnesses explicitly.
It requires the actual Python wrapper to classify as an agent, then exercises native exit through `fm-control` for Claude, Codex, and Kiro.
Antigravity's shell-style composer remains `unknown`; the guard requires `fm-control` to refuse exit and leave the wrapper alive.
This verifies safe refusal, not Antigravity native exit or steering readiness.
Cleanup records the conversation from each test-owned pane and deletes only that conversation's terminal resources before removing the lab, including on failure.
Each conversation's terminal list must then be empty.
It submits no prompt and therefore makes no claim about busy hooks or export.
The token-free guard runs by default when its required tools are installed; `FM_OMNIGENT_LIVE=0` disables it.
An explicit `FM_OMNIGENT_LIVE=1` requires those tools and a healthy observation service.
On 2026-10-01, the guard passed with Claude `2.1.286`, Codex `0.159.2`, Kiro `2.26.1`, and Antigravity `1.2.14` on the managed runtime recorded above.
The command above, run under `LC_ALL=C LC_CTYPE=C` with `FM_TEST_SKIP_ORPHAN_REAP=1`, returned `exit=0` and `failed=0`.
Antigravity reported `liveness and safe exit refusal (native exit unverified)`; all four conversations reported `no terminal resources remain`.
With `FM_COMPOSER_CAPTURE_LINES=1`, the same guard deliberately failed Claude readiness with `exit=1`, then reported `no terminal resources remain` for its conversation.
Both runs removed their named labs and preserved the running default session.

## Pending approval supervision regression

On 2026-11-06, `bash tests/fm-omnigent.test.sh --probe` passed against the fake Omnigent session endpoint in `tests/omnigent-fixture.sh`.
The endpoint uses the `pending_elicitations` event shape from the Omnigent session API.
The focused output included:

```text
ok - watcher poll wakes immediately once per approval, with no clear/unknown/native alarms
ok - busy pane approval surfaces in the first complete watcher poll
ok - daemon consumes the durable approval wake immediately despite a declared wait
ok - approval snapshots expose safe summaries and distinguish unknown from cleared
```

The complete watcher process used a thirty-second poll interval and returned the approval wake within ten seconds, before a second poll could run.
The regression also verifies the parked crew-state reading and omission of command previews and unrecognized message bodies.
The daemon consumer drains the watcher's durable wake and preserves the task, endpoint, and safe heading in its escalation buffer despite a paused status.
This is protocol-fixture coverage; it does not establish a live harness approval result.
The [Omnigent guide](../omnigent.md#native-environment-and-supervision) owns current behavior.
