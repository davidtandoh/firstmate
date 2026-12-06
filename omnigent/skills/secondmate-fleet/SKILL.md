---
name: secondmate-fleet
description: Coordinate remote workers and remote Firstmate desks across connected Omnigent hosts without colliding with Bash Firstmate checkouts.
---

# Secondmate Fleet (Multi-Host Omnigent)

1. Read connected host IDs, harness availability, and Claude accounts from
   `CAPTAIN.md` in `FIRSTMATE_HOME` (default `~/firstmate-home`). Confirm
   live host readiness via `sys_session_get_info` or an existing session on
   the target host before dispatching remote work.
2. **Choose the right remote topology:**
   - **Direct remote worker (default):** For single tasks or independent
     checks on another host (for example, `david-k8-plus`), launch a worker
     directly with `sys_session_create(placement="host", host_id=...,
     agent_id=..., workspace="<target project repo>", git=...)`. Requires
     the server feature flag `OMNIGENT_FEATURES=scripted_sessions`.
   - **Remote Secondmate desk (multi-worker fan-out):** Only when a remote
     host needs multiple local parallel workers with push-inbox
     (`sys_session_send` + `sys_read_inbox`), launch one `firstmate` desk on
     that host in a clean home directory (for example,
     `/home/fm/firstmate-home`) and let it orchestrate local child workers.
3. **Follow-up and completion rules for `placement="host"`:**
   - `placement="host"` creates an independent top-level session, not a
     push-inbox child. Replies are not forwarded to `sys_read_inbox`.
   - Send follow-up turns with `sys_session_message` and inspect replies and
     status with `sys_session_get_history` / `sys_session_get_info`.
   - Every remote session appears in the shared Omnigent Web UI side panel.
4. **Never collide with Bash Firstmate checkouts:**
   - Do **not** launch Omnigent workers inside a Bash Firstmate repository
     checkout (such as `~/workspace/firstmate` or
     `/home/fm/workspace/firstmate-k8`) unless the captain explicitly asks
     to edit the Bash Firstmate codebase itself. Those directories install
     Bash Firstmate's `SessionStart` fleet-lock and `Stop` watcher hooks.
   - Always point remote workers at the target project repository or an
     isolated worktree, and point remote Omnigent desks at a clean
     `firstmate-home`.
5. **Safe worktree teardown after `sys_session_close`:**
   - `sys_session_close` tombstones the child conversation record only; it
     does not inspect or remove Git worktrees.
   - Before running `git worktree remove`, verify `git status --short` is
     clean and the verified commit SHA is recorded on the branch or stowed
     in `FIRSTMATE_HOME`. Never discard uncommitted or unpushed work without
     captain approval.
