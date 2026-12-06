#!/usr/bin/env bash
# Stateless, read-only GitHub PR preflight for Omnigent Firstmate.
#
# Runs the same live GitHub merge-readiness checks as bin/fm-pr-merge.sh
# (open, non-draft, mergeable, conflict-free, every reported check green by
# current-run supersession, every classic/ruleset required context reported
# with matching producer app at the exact live head commit, optional
# --expected-head pin) WITHOUT reading or writing Bash Firstmate's state/
# directory and WITHOUT executing any merge.
#
# On success, prints the verified head SHA and the top-level `gh pr merge`
# command to run directly so Omnigent's merge_authority_guard(mode: ask)
# prompts the captain for interactive approval.
#
# Usage:
#   fm-pr-preflight.sh <pr-url> [--expected-head <full-sha>] [--method merge|squash|rebase]
#   fm-pr-preflight.sh -h | --help
set -eu

usage() {
  sed -n '2,/^set -eu$/s/^# \{0,1\}//p' "$0"
}

die() {
  printf 'fm-pr-preflight: %s\n' "$*" >&2
  exit 2
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

URL=
EXPECTED_HEAD=
METHOD=merge
RETRY_LIMIT="${FM_PR_PREFLIGHT_UNKNOWN_RETRIES:-5}"
RETRY_DELAY="${FM_PR_PREFLIGHT_UNKNOWN_DELAY:-2}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --expected-head)
      [ "$#" -ge 2 ] || die "--expected-head requires a 40- or 64-char hex commit SHA"
      EXPECTED_HEAD=$2
      shift 2
      ;;
    --method)
      [ "$#" -ge 2 ] || die "--method requires merge, squash, or rebase"
      METHOD=$2
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      [ -z "$URL" ] || die "unexpected extra argument: $1"
      URL=$1
      shift
      ;;
  esac
done

[ -n "$URL" ] || die "usage: fm-pr-preflight.sh <pr-url> [--expected-head <full-sha>] [--method merge|squash|rebase]"
case "$METHOD" in
  merge | squash | rebase) ;;
  *) die "unsupported --method '$METHOD' (expected merge, squash, or rebase)" ;;
esac
case "$RETRY_LIMIT" in
  '' | *[!0-9]*) die "FM_PR_PREFLIGHT_UNKNOWN_RETRIES must be a non-negative integer" ;;
esac
case "$RETRY_DELAY" in
  '' | *[!0-9]*) die "FM_PR_PREFLIGHT_UNKNOWN_DELAY must be a non-negative integer" ;;
esac
if [ -n "$EXPECTED_HEAD" ] && ! fm_pr_head_valid "$EXPECTED_HEAD"; then
  die "--expected-head must be a lowercase 40- or 64-character hex commit SHA"
fi

command -v gh >/dev/null 2>&1 || die "gh is required"
command -v jq >/dev/null 2>&1 || die "jq is required"

if ! fm_pr_url_parse "$URL" || [ "$FM_PR_PROVIDER" != github ]; then
  die "expected a GitHub pull-request URL"
fi

CANONICAL_URL="$FM_PR_URL"
PR_OWNER="${FM_PR_PATH%%/*}"
PR_REPO="${FM_PR_PATH#*/}"
export PR_OWNER PR_REPO
fm_pr_github_host_export "$FM_PR_HOST"

github_checks_not_green() {
  local json=$1
  printf '%s' "$json" | jq -r '
    def settled_at:
      if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
      then . else null end;
    if (.statusCheckRollup | type) != "array" then error("no check rollup") else . end
    | [ .statusCheckRollup
        | to_entries[]
        | .key as $i
        | .value
        | if .__typename == "CheckRun" then
            {
              kind: "check_run",
              name: (.name // ""),
              completed: (.status == "COMPLETED"),
              ok: (.status == "COMPLETED" and (.conclusion == "SUCCESS" or .conclusion == "NEUTRAL" or .conclusion == "SKIPPED")),
              at: (.startedAt | settled_at)
            }
            | . + {group: (if .name == "" then ["", $i] else [.name, -1] end)}
          else
            {kind: "status_context", name: (.context // ""), ok: (.state == "SUCCESS")}
          end
      ]
    | . as $entries
    | (
        ($entries[]
          | select(.kind == "status_context" and (.ok | not))
          | .name
        ),
        ($entries
          | [.[] | select(.kind == "check_run")]
          | group_by(.group)[]
          | {
              name: .[0].name,
              reds: [.[] | select(.ok | not)],
              newest_green: ([.[] | select(.ok) | .at | select(. != null)] | max)
            }
          | select(
              (.reds | length) > 0
              and (
                .newest_green == null
                or any(.reds[]; (.completed | not) or .at == null)
                or ([.reds[] | .at] | max) >= .newest_green
              )
            )
          | .name
        )
      )
    | if . == "" then "(unnamed check)" else . end
  ' 2>/dev/null || return 1
}

VERIFIED_HEAD=
VERIFIED_BASE=
VERIFIED_MERGE_STATE=

verify_once() {
  local json fields line red name missing
  local total=0 named=0 refusals='' mergeable_refusal=''
  local state='' draft='' mergeable='' merge_state='' live_head='' base=''

  if ! json=$(gh pr view "$CANONICAL_URL" \
    --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup 2>/dev/null) \
    || [ -z "$json" ]; then
    printf 'error: could not read GitHub pull request state for %s\n' "$CANONICAL_URL" >&2
    return 1
  fi

  if ! fields=$(printf '%s' "$json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "mergeable=" + ((.mergeable // "") | tostring),
        "merge_state=" + ((.mergeStateStatus // "") | tostring),
        "head=" + ((.headRefOid // "") | tostring),
        "base=" + ((.baseRefName // "") | tostring)
      else
        error("pull request payload is not an object")
      end' 2>/dev/null); then
    printf 'error: unreadable pull request payload for %s\n' "$CANONICAL_URL" >&2
    return 1
  fi

  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      mergeable=*) mergeable=${line#mergeable=} ;;
      merge_state=*) merge_state=${line#merge_state=} ;;
      head=*) live_head=${line#head=} ;;
      base=*) base=${line#base=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS

  if [ "$named" -ne 5 ] || [ "$total" -ne 5 ] || [ -z "$base" ]; then
    printf 'error: incomplete pull request fields for %s\n' "$CANONICAL_URL" >&2
    return 1
  fi

  draft=$(fm_pr_json_draft_state "$json")
  if ! fm_pr_head_valid "$live_head"; then
    printf 'error: could not read pull request head commit for %s\n' "$CANONICAL_URL" >&2
    return 1
  fi

  case "$state" in
    [oO][pP][eE][nN]) ;;
    *) refusals="${refusals}  - state is \"${state:-unreadable}\", not OPEN
" ;;
  esac

  if [ "$draft" != false ]; then
    refusals="${refusals}  - the pull request is a draft
"
  fi

  if [ "$mergeable" != MERGEABLE ]; then
    mergeable_refusal="  - mergeable is \"${mergeable:-unreadable}\", not MERGEABLE
"
  fi

  if [ "$merge_state" = DIRTY ]; then
    refusals="${refusals}  - mergeStateStatus is DIRTY (conflicts)
"
  fi

  if [ -n "$EXPECTED_HEAD" ] && [ "$live_head" != "$EXPECTED_HEAD" ]; then
    refusals="${refusals}  - live head $live_head does not match expected head $EXPECTED_HEAD
"
  fi

  if ! red=$(github_checks_not_green "$json"); then
    printf 'error: could not read check rollup for %s\n' "$CANONICAL_URL" >&2
    return 1
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    refusals="${refusals}  - check '$name' is not green
"
  done <<RED
$red
RED

  if ! github_read_required_contexts "$base"; then
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      refusals="${refusals}  - $line
"
    done <<REQERR
$FM_PR_GITHUB_REQUIRED_ERROR
REQERR
  fi
  if ! github_read_required_producers "$live_head"; then
    refusals="${refusals}  - required check producers at head $live_head could not be read
"
  fi
  if ! missing=$(github_required_checks_missing "$json" "$FM_PR_GITHUB_REQUIRED" "$FM_PR_GITHUB_PRODUCERS"); then
    refusals="${refusals}  - required checks could not be compared against the rollup
"
  else
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      refusals="${refusals}  - required check '$name' has not reported at head $live_head
"
    done <<MISSING
$missing
MISSING
  fi

  if [ -n "$mergeable_refusal" ]; then
    if [ -z "$refusals" ] && [ "$mergeable" = UNKNOWN ]; then
      return 3
    fi
    refusals="${refusals}${mergeable_refusal}"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: preflight refused %s\n%s' "$CANONICAL_URL" "$refusals" >&2
    return 1
  fi

  VERIFIED_HEAD=$live_head
  VERIFIED_BASE=$base
  VERIFIED_MERGE_STATE=$merge_state
  return 0
}

attempt=0
while true; do
  rc=0
  verify_once || rc=$?
  if [ "$rc" -eq 0 ]; then
    break
  elif [ "$rc" -eq 3 ] && [ "$attempt" -lt "$RETRY_LIMIT" ]; then
    attempt=$((attempt + 1))
    sleep "$RETRY_DELAY"
  elif [ "$rc" -eq 3 ]; then
    printf 'error: preflight refused %s\n  - mergeability is still UNKNOWN after %d retries\n' \
      "$CANONICAL_URL" "$RETRY_LIMIT" >&2
    exit 1
  else
    exit 1
  fi
done

printf 'PREFLIGHT_OK\n'
printf 'url=%s\n' "$CANONICAL_URL"
printf 'repo=%s/%s\n' "$PR_OWNER" "$PR_REPO"
printf 'base=%s\n' "$VERIFIED_BASE"
printf 'head=%s\n' "$VERIFIED_HEAD"
printf 'merge_state=%s\n' "$VERIFIED_MERGE_STATE"
printf 'merge_command=gh pr merge %s --%s --match-head-commit %s\n' \
  "$CANONICAL_URL" "$METHOD" "$VERIFIED_HEAD"
