#!/usr/bin/env bash
# Deterministic tests for bin/fm-pr-preflight.sh (stateless GitHub PR preflight).
set -eu

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFLIGHT="$REPO_ROOT/bin/fm-pr-preflight.sh"
TMPDIR_TEST="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_TEST"' EXIT

STUB_BIN="$TMPDIR_TEST/bin"
STATE_DIR="$TMPDIR_TEST/state"
mkdir -p "$STUB_BIN"

HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
OTHER_SHA="fedcba9876543210fedcba9876543210fedcba98"
PR_URL="https://github.com/example/demo/pull/42"

cat <<'EOF' >"$STUB_BIN/gh"
#!/usr/bin/env bash
set -eu
STATE_FILE="${GH_STUB_STATE:?}"
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
  if [ -n "${GH_STUB_UNKNOWN_ONCE:-}" ] && [ ! -f "$STATE_FILE.seen" ]; then
    : >"$STATE_FILE.seen"
    cat "$STATE_FILE.unknown"
    exit 0
  fi
  cat "$STATE_FILE.pr"
  exit 0
fi
if [ "${1:-}" = "api" ]; then
  shift
  while [ "${1:-}" = "--paginate" ]; do shift; done
  path="${1:-}"
  case "$path" in
    repos/*/rules/branches/*)
      cat "$STATE_FILE.rules"
      exit 0
      ;;
    repos/*/branches/*)
      cat "$STATE_FILE.branch"
      exit 0
      ;;
    repos/*/commits/*/check-runs)
      cat "$STATE_FILE.runs"
      exit 0
      ;;
  esac
fi
echo "unexpected gh args: $*" >&2
exit 99
EOF
chmod +x "$STUB_BIN/gh"

write_fixture() {
  local pr_json=$1 branch_json=$2 rules_json=${3:-"[]"} runs_json=${4:-'{"check_runs":[]}'}
  printf '%s\n' "$pr_json" >"$TMPDIR_TEST/stub.pr"
  printf '%s\n' "$branch_json" >"$TMPDIR_TEST/stub.branch"
  printf '%s\n' "$rules_json" >"$TMPDIR_TEST/stub.rules"
  printf '%s\n' "$runs_json" >"$TMPDIR_TEST/stub.runs"
}

run_preflight() {
  PATH="$STUB_BIN:$PATH" \
    GH_STUB_STATE="$TMPDIR_TEST/stub" \
    FM_STATE_OVERRIDE="$STATE_DIR" \
    FM_PR_PREFLIGHT_UNKNOWN_DELAY=0 \
    bash "$PREFLIGHT" "$@"
}

# 1. Green open mergeable PR with required check passes and does not touch state/
write_fixture \
  '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"ci/test","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-12-06T10:00:00Z"}]}' \
  '{"protected":true,"protection":{"required_status_checks":{"checks":[{"context":"ci/test","app_id":null}],"contexts":[]}}}'

out=$(run_preflight "$PR_URL" --expected-head "$HEAD_SHA")
printf '%s\n' "$out" | grep -q '^PREFLIGHT_OK$'
printf '%s\n' "$out" | grep -q "^head=$HEAD_SHA$"
printf '%s\n' "$out" | grep -q "^merge_command=gh pr merge $PR_URL --merge --match-head-commit $HEAD_SHA$"
[ ! -e "$STATE_DIR" ]

# 2. Superseded earlier red CheckRun passes when newer green CheckRun exists
write_fixture \
  '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"ci/test","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-12-06T09:00:00Z"},{"__typename":"CheckRun","name":"ci/test","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-12-06T10:00:00Z"}]}' \
  '{"protected":false}'

out=$(run_preflight "$PR_URL")
printf '%s\n' "$out" | grep -q '^PREFLIGHT_OK$'

# 3. Draft PR refused
write_fixture \
  '{"state":"OPEN","isDraft":true,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[]}' \
  '{"protected":false}'

if err=$(run_preflight "$PR_URL" 2>&1); then
  echo "expected draft refusal" >&2
  exit 1
fi
printf '%s\n' "$err" | grep -q 'draft'

# 4. Red check refused
write_fixture \
  '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","name":"lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-12-06T10:00:00Z"}]}' \
  '{"protected":false}'

if err=$(run_preflight "$PR_URL" 2>&1); then
  echo "expected red check refusal" >&2
  exit 1
fi
printf '%s\n' "$err" | grep -q "check 'lint' is not green"

# 5. Missing required check refused
write_fixture \
  '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[]}' \
  '{"protected":true,"protection":{"required_status_checks":{"checks":[{"context":"required-build","app_id":null}],"contexts":[]}}}'

if err=$(run_preflight "$PR_URL" 2>&1); then
  echo "expected missing required check refusal" >&2
  exit 1
fi
printf '%s\n' "$err" | grep -q "required check 'required-build' has not reported"

# 6. Mismatched --expected-head refused
write_fixture \
  '{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[]}' \
  '{"protected":false}'

if err=$(run_preflight "$PR_URL" --expected-head "$OTHER_SHA" 2>&1); then
  echo "expected head mismatch refusal" >&2
  exit 1
fi
printf '%s\n' "$err" | grep -q 'does not match expected head'

# 7. Transient UNKNOWN mergeability retries and passes
printf '%s\n' '{"state":"OPEN","isDraft":false,"mergeable":"UNKNOWN","mergeStateStatus":"UNKNOWN","headRefOid":"'"$HEAD_SHA"'","baseRefName":"main","statusCheckRollup":[]}' >"$TMPDIR_TEST/stub.unknown"
rm -f "$TMPDIR_TEST/stub.seen"
out=$(GH_STUB_UNKNOWN_ONCE=1 run_preflight "$PR_URL")
printf '%s\n' "$out" | grep -q '^PREFLIGHT_OK$'

echo "test-fm-pr-preflight: 7/7 passed"
