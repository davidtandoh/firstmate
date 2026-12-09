---
name: specialist-review
description: Collect independent Security, Performance, Architecture and UI findings against a pinned revision.
---

# Pattern 5 · Specialist review

1. Pin the base, head and diff digest. Select only the lenses relevant to
   the diff from Security (trust and authorization boundaries), Performance
   (work and memory at the stated load), Architecture (ownership and
   dependencies), and UI (interaction, accessibility and recovery) — for
   example, skip UI on backend-only diffs and skip Performance on docs/config
   changes. Give each selected fresh, read-only reviewer the same artifact and
   contract with one lens each.
2. Dispatch the selected reviews in parallel with `purpose: review`. Require a
   severity, concrete location, observable impact and supporting evidence.
   A lens with no findings returns its reviewed scope. Record skipped lenses
   with reasons in coverage; a missing requested lens stays marked incomplete.
3. Collect the board before editing. The desk freezes the findings into
   `.keel/evals/frozen-findings.jsonl` in the authorized project evidence
   workspace. Write one JSON object per finding with `id`, `lens`, `head`,
   `diff_sha256`, `severity`, `location`, `impact` and `evidence`. Preserve
   dissent and record coverage, including empty lenses, in the return record.
4. Validate each line as JSON and record the file digest in the Git-backed
   home. Preserve any previous board before creating a new one. Give the
   captain the findings and digest. Keel can consume the evidence externally.
