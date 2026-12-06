---
name: secondmate-fleet
description: Coordinate remote workers and remote Firstmate desks across connected Omnigent hosts using data/secondmates.md without colliding with Bash Firstmate hooks.
---

# Secondmate Fleet (Multi-Host Omnigent)

1. Read `data/secondmates.md` and `config/secondmate-harness` from
   `FIRSTMATE_HOME` (default `~/workspace/firstmate`). These files carry
   each host's registered Omnigent host ID (for example, `k8-builds` on
   `david-k8-plus`: `d5f2b09bd5744ef39fe34b4e58a35f5f`), project list,
   scope and domain hard rules. Confirm live readiness before dispatching.
2. **Choose the right remote topology:**
   - **Direct remote worker (default):** For single tasks or independent
     checks on another host (for example, `david-k8-plus`), launch a worker
     directly with `sys_session_create(placement="host", host_id=...,
     agent_id=..., workspace="<remote project checkout>", git=...)`.
     Requires `OMNIGENT_FEATURES=scripted_sessions` on the Omnigent server.
   - **Remote Secondmate desk (multi-worker fan-out):** Only when a remote
     host needs multiple local parallel workers with push-inbox
     (`sys_session_send` + `sys_read_inbox`), launch one `firstmate` desk on
     that host (`workspace="/home/fm/workspace/firstmate-k8"`, which is safe
     because the `firstmate` desk sets `skills: none` to skip Bash
     Firstmate's `.claude/settings.json` hooks) and let it spawn local
     child workers inside `projects/<project>`.
3. **Follow-up and completion rules for `placement="host"`:**
   - `placement="host"` creates an independent top-level session, not a
     push-inbox child. Replies are not forwarded to `sys_read_inbox`.
   - Send follow-up turns with `sys_session_message` and inspect replies and
     status with `sys_session_get_history` / `sys_session_get_info`.
   - Every remote session appears in the shared Omnigent Web UI side panel.
4. **Never launch workers inside a Bash Firstmate root checkout:**
   - Workers (unlike the `firstmate` desk) load repo-level hooks. Do **not**
     launch Omnigent workers with `workspace` set to a Bash Firstmate root
     checkout (such as `~/workspace/firstmate` or
     `/home/fm/workspace/firstmate-k8`) unless explicitly editing the Bash
     Firstmate codebase. Always point workers at
     `<firstmate-home>/projects/<repo>` or an isolated worktree.
5. **Safe worktree teardown after `sys_session_close`:**
   - `sys_session_close` tombstones the child conversation record only; it
     does not inspect or remove Git worktrees.
   - Before running `git worktree remove`, verify `git status --short` is
     clean and the verified commit SHA is preserved on the branch. Never
     discard uncommitted or unpushed work without captain approval.
