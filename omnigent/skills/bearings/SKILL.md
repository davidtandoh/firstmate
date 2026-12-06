---
name: bearings
description: Orient the captain, stow a checkpoint or resume an away charter from the shared Firstmate operational home.
---

# Bearings

1. Resolve the operational home from `FIRSTMATE_HOME`, or use the current
   workspace when it contains `data/` and `projects/`, otherwise default to
   `~/workspace/firstmate`. Verify `data/` and `projects/` exist. Never
   mutate `state/` (owned by Bash Firstmate's lock and watcher scripts).
2. For `/bearings`, read the shared single-source-of-truth files in the
   operational home:
   - `data/projects.md` (registered projects and delivery modes)
   - `data/secondmates.md` (connected Secondmates, host IDs, scopes and hard rules)
   - `data/captain.md`, `data/captain-shared.md` and `data/learnings.md`
   - `data/backlog.md` (active tasks) and `config/crew-dispatch.json`
   Compare recorded revisions with project Git state under `projects/<project>`.
   Return the current objective, last verified result, next decision and open work.
3. For `/stow`, record the task, revision, verification evidence,
   outstanding Omnigent session IDs and next action under `data/<task>/`
   (or update `data/backlog.md` when appropriate). Note that `data/` and
   `config/` are gitignored runtime directories in `davidtandoh/firstmate`;
   do not commit gitignored runtime data into the `firstmate` code repo.
   When operating on a separate Git-backed captain home, stage only intended
   home files and commit the checkpoint cleanly.
4. Before `/afk`, obtain the captain's charter. Save the objective,
   repository, base revision, permitted actions and paths, deadline, budget,
   human gates and stop conditions under `data/charters/<id>.md`. A timer
   can wake the desk at the deadline. A timeout never grants a pending
   approval.
5. On return, read that charter and collect the children's inbox receipts.
   Save `data/returns/<id>.md` with completed and blocked steps, verified
   revisions, gate results, spend if known, remaining work and decisions.
   Exclude secrets and raw transcripts from all home records.
