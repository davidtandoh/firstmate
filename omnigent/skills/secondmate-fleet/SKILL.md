---
name: secondmate-fleet
description: Coordinate Mac mini Firstmate with remote Secondmate desks (such as K8 Secondmate on david-k8-plus) using data/secondmates.md and headroom-based heavy-work placement.
---

# Secondmate Fleet (Symmetrical Multi-Host Omnigent)

1. **Read fleet configuration:**
   - Read `data/secondmates.md` and `config/secondmate-harness` from
     `FIRSTMATE_HOME` (default `~/workspace/firstmate`).
   - Use the registered Omnigent host IDs (for example, `k8-builds` on
     `david-k8-plus`: `d5f2b09bd5744ef39fe34b4e58a35f5f`, workspace
     `/home/fm/workspace/firstmate-k8`), project lists, scope, and domain
     hard rules. Confirm live host readiness before dispatching.
2. **Use the Secondmate-as-interface topology (symmetrical):**
   - **Local crewmates on this host:** Spawn workers locally via
     `sys_session_send` with `args.workspace` set to the absolute target
     project or worktree path (`<home>/projects/<project>` or its worktree).
     This keeps push-inbox wakeups (`sys_read_inbox`), mirrored approvals,
     `protected_scope_guard`, and `sys_session_close`.
   - **Remote host work goes through its Secondmate desk:** Mac mini
     Firstmate does **not** spawn raw crewmates directly on K8. Instead,
     start or reuse the remote **K8 Secondmate** `firstmate` desk on
     `david-k8-plus` (`workspace="/home/fm/workspace/firstmate-k8"`, which is
     safe because the `firstmate` desk sets `skills: none` to skip Bash
     Firstmate's `.claude/settings.json` hooks) via
     `sys_session_create(placement="host", host_id="d5f2b09bd5744ef39fe34b4e58a35f5f", agent_id=<firstmate_agent_id>, workspace="/home/fm/workspace/firstmate-k8", account="guidex", ...)`.
   - **Choosing a Claude account (`account` vs `model`):** Repositories under
     `~/workspace/guidex` must use the GuideX Claude account
     (`account="guidex"`); other repositories use the default personal Claude
     login (omit `account`) unless explicitly pinned in `config/claude-accounts`.
     Never encode a Claude account name as a `model` prefix (such as
     `claude-guidex/claude-opus-5-5`). Pass `account="guidex"` (or omit
     `account` for the host's default Claude login) on `sys_session_create`.
     Because `firstmate` uses `claude-native`, Omnigent maps `account` to the
     host's configured `CLAUDE_CONFIG_DIR` and propagates it to `claude_code`
     children automatically.
   - **K8 Secondmate owns its own local crewmates:** Once handed a task, K8
     Secondmate inspects its local `projects/<project>`, creates worktrees as
     needed, and dispatches local K8 crewmates via `sys_session_send` with
     `args.workspace="/home/fm/workspace/firstmate-k8/projects/<repo>/..."`.
   - Only launch a direct raw worker on a remote host if the captain
     explicitly approves a one-off exception.
3. **Headroom-based heavy-work placement:**
   - Before launching heavy builds, large test suites, Docker/Linux jobs, or
     concurrent multi-worker bursts on the Mac mini, check local memory/CPU
     headroom and active worker count.
   - Keep lightweight, macOS-specific, iOS/Xcode, or interactive tasks on the
     Mac mini.
   - Route heavy compilation, large test runs, Linux-native builds, or
     overflow bursts to K8 Secondmate so the Mac mini stays responsive.
4. **Communicating with a remote Secondmate desk (`placement="host"`):**
   - `placement="host"` requires `OMNIGENT_FEATURES=scripted_sessions` on the
     Omnigent server and creates an independent top-level session (replies
     are not pushed to `sys_read_inbox`).
   - Send briefs and follow-ups with `sys_session_message` and inspect
     replies and completion with `sys_session_get_history` /
     `sys_session_get_info`.
   - Nothing wakes the desk when a remote desk finishes. Before ending a
     turn with remote work outstanding, set a timer to check it.
   - Every remote Secondmate desk and its local crewmates appear in the
     shared Omnigent Web UI side panel.
5. **Never spawn workers with cwd at a Bash Firstmate root checkout:**
   - Workers (unlike the `firstmate` desk) load repo-level hooks
     (`.codex/hooks.json`, `.claude/settings.json`).
   - Always pass `args.workspace` pointing at `<home>/projects/<repo>` or its
     worktree on every `sys_session_send` call from a Firstmate desk, unless
     explicitly editing the Firstmate repository itself.
6. **Safe worktree teardown after `sys_session_close`:**
   - `sys_session_close` tombstones the child conversation record only; it
     does not inspect or remove Git worktrees.
   - Before running `git worktree remove`, verify `git status --short` is
     clean and the verified commit SHA is preserved on the branch. Never
     discard uncommitted or unpushed work without captain approval.
