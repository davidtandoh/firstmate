# Omnigent backend

Firstmate can launch a worker directly in Herdr or ask Omnigent to own the worker session. Treehouse supplies the isolated Git worktree in both cases.

| Path | Configuration | Session owner |
| --- | --- | --- |
| Standalone Herdr | `config/backend` = `herdr`, `config/omnigent` = `off` | Herdr runs the native harness in its own pane. |
| Direct Omnigent | `config/backend` = `omnigent` | Omnigent starts the native Claude or Codex session over HTTP. |
| Wrapped pane | See [Omnigent launch mode](configuration.md#omnigent-launch-mode-configomnigent--fm_omnigent). | The pane runs the existing Omnigent attach client. |

## Select the backend

Write one backend name into the Firstmate home's `config/backend`. Set `FM_BACKEND=omnigent` for a process or pass `--backend omnigent` to a single `fm-spawn.sh` invocation. The flag has highest precedence. Omnigent session markers never select the direct backend.

For standalone Herdr, set `config/omnigent` to `off` before spawning. It takes precedence over inherited wrapper mode and the Omnigent process marker. For direct Omnigent, Firstmate bypasses wrapper selection entirely. Each existing task continues to use the backend recorded when it was spawned.

## Direct setup

1. Use a running Omnigent server that provides native Claude and Codex sessions. The direct client needs Python 3.9 or later. Firstmate also uses Treehouse, jq, and Node for worktree and harness setup.
2. Run `bin/fm-omnigent-api.py status --harness claude` or use `--harness codex`. The helper reads the Kit serve record at `~/.agents/state/observation/serve/serve.json`. Set `FM_OMNIGENT_SERVER` to select a server explicitly. The helper prefers the named local online host, then a sole online host. Set `FM_OMNIGENT_HOST` to select a specific online host. The selected host needs access to the same absolute worktree paths as Firstmate.
3. Choose Claude or Codex when spawning a ship or scout. For a Claude account pin, configure its `claude-<name>` provider in the Kit server's `omnigent/config/config.yaml` with the corresponding `CLAUDE_CONFIG_DIR`. The helper sends the provider's account name and requires the session to confirm that selection before Firstmate sends the brief. For Codex, the server's Codex configuration must trust the project's main checkout so the worker loads its worktree settings.

The `status` probe checks discovery. The direct lifecycle also needs the session, event, and archive routes. Owner stop must be verifiable from session state. Builds that do not report a native terminal end need a positive stop acknowledgement and an idle snapshot of the same runner with that runner offline.

## Lifecycle

- Firstmate records the server origin and session ID before sending the brief. Direct worker sessions default to `idle_timeout_s=1800` (override with `FM_OMNIGENT_WORKER_IDLE_TIMEOUT_S`), while persistent secondmates default to `idle_timeout_s=0` (`FM_OMNIGENT_SUPERVISOR_IDLE_TIMEOUT_S`). Direct API callers can also pass `--initial-input` or `--initial-input-file` on `session-create` against servers that advertise `durable_initial_input`. `fm-send.sh` submits through the session API. If delivery is unconfirmed, inspect the session transcript before resending.
- `fm-crew-state.sh` and the watcher read the session's native state. An unreachable server yields an unknown reading. `fm-peek.sh` reads the conversation transcript.
- `fm-control.sh <id> interrupt` interrupts a turn. `fm-control.sh <id> exit` stops the owner and keeps the worktree. Direct Omnigent supports ship and scout workers. Use the normal task lifecycle to start a replacement after exit.
- Teardown stops and archives the session before releasing the lease. If Firstmate cannot verify the stop or archive, it retains the worktree and task record for recovery.

Run `bash tests/fm-backend-omnigent.test.sh` for the end-to-end fixture check. It includes the Python API suite and uses a loopback mock, disposable worktrees, and a simulated Herdr CLI.
