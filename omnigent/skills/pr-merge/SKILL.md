---
name: pr-merge
description: Stateless PR merge preflight and Omnigent interactive approval flow for landing approved pull requests without touching Bash Firstmate's state/ directory.
---

# PR Merge (Omnigent Stateless + Interactive Approval)

`bin/fm-pr-merge.sh` belongs exclusively to Bash Firstmate (it acquires locks and
writes task metadata under `state/`). Do **not** invoke `bin/fm-pr-merge.sh`
from Omnigent Firstmate.

Instead, land captain-approved pull requests using this three-step stateless
flow:

1. **Run the read-only preflight (`zero state/ writes`):**
   ```bash
   bash bin/fm-pr-preflight.sh <pr-url> [--expected-head <full-sha>]
   ```
   - Checks live GitHub state: PR is `OPEN`, not a draft, `MERGEABLE`,
     conflict-free, every reported check is green (current-run supersession),
     and every classic/ruleset required context has reported with matching
     producer app at the exact live head commit.
   - If preflight exits non-zero, **stop immediately** and report every refusal
     to the captain. Never override a failing preflight silently.
   - Record the printed `head=<verified-sha>`.

2. **Execute the top-level `gh pr merge` command directly:**
   ```bash
   gh pr merge <pr-url> --merge --match-head-commit <verified-sha>
   ```
   - Default to `--merge` (merge commits, per `data/captain.md`) unless the
     captain explicitly asks for `--squash` or `--rebase`.
   - Always pass `--match-head-commit <verified-sha>` so a concurrent push
     cannot land unverified commits.
   - **Never wrap `gh pr merge` inside another shell script.** Running it as a
     top-level command ensures Omnigent's `merge_authority_guard(mode: ask)`
     intercepts the tool call and presents the captain with a 1-click
     Approve/Deny prompt for that repository, PR, and commit SHA.
   - Workers keep `mode: human_only` and must never attempt merges.

3. **Confirm landed state and record outcome in `data/`:**
   ```bash
   gh pr view <pr-url> --json state,mergedAt,mergeCommit
   ```
   - Confirm `state == "MERGED"` (or report if it entered a merge queue) and
     surface the merge commit SHA to the captain.
   - Update project/task notes under `data/` only — never touch `state/`.
