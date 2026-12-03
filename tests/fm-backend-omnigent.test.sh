#!/usr/bin/env bash
# Exercise the real backend and lifecycle scripts against a loopback API and
# disposable Git worktrees. The Herdr CLI and Omnigent wrapper are tripwires.
set -euo pipefail

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-backend-omnigent)
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
server_pid=
task_ids=()
cleanup() {
  local task
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  for task in "${task_ids[@]+"${task_ids[@]}"}"; do
    rm -rf -- "/tmp/fm-$task"
  done
  fm_test_cleanup
}
trap cleanup EXIT
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS FM_BACKEND FM_OMNIGENT_SERVER FM_OMNIGENT_HOST
unset HERDR_ENV HERDR_PANE_ID HERDR_SESSION HERDR_SOCKET_PATH HERDR_TAB_ID HERDR_WORKSPACE_ID

export FM_HOME="$TMP_ROOT/home" HOME="$TMP_ROOT/user-home" CLAUDE_CONFIG_DIR=
export FM_STATE_OVERRIDE="$FM_HOME/state" FM_DATA_OVERRIDE="$FM_HOME/data"
export FM_CONFIG_OVERRIDE="$FM_HOME/config" FM_PROJECTS_OVERRIDE="$FM_HOME/projects"
export FM_SPAWN_NO_GUARD=1
fixture="$TMP_ROOT/fixture"
export FM_OMNI_FIXTURE="$fixture"
export FM_OMNI_LOG="$TMP_ROOT/http.jsonl"
fakebin=$(fm_fakebin "$TMP_ROOT")
export PATH="$fakebin:$PATH"
mkdir -p "$fixture" "$HOME" "$TMP_ROOT/code/bin"
fm_test_spawn_home "$FM_HOME" codex

# Isolate the spawn script's bin directory so we can observe every wrapper
# invocation, including a mode check that should be absent for direct launch.
for path in "$ROOT"/bin/*; do ln -s "$path" "$TMP_ROOT/code/bin/"; done
rm "$TMP_ROOT/code/bin/fm-omnigent.sh"
cat > "$TMP_ROOT/code/bin/fm-omnigent.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$FM_OMNI_FIXTURE/wrapper"
[ "$1" = mode ] || exit 99
exec "$FM_OMNI_REAL_WRAPPER" "$@"
STUB
chmod +x "$TMP_ROOT/code/bin/fm-omnigent.sh"
export FM_OMNI_REAL_WRAPPER="$ROOT/bin/fm-omnigent.sh" FM_ROOT_OVERRIDE="$ROOT"

cat > "$fakebin/treehouse" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$FM_OMNI_FIXTURE/treehouse"
case "$*" in
  'get --lease --lease-holder '*) cat "$FM_OMNI_FIXTURE/slot" ;;
  'return --force '*)
    jq -es 'any(.[]; .[0] == "PATCH" and .[2] == {"archived":true})' "$FM_OMNI_LOG" >/dev/null
    ;;
esac
STUB
cat > "$fakebin/herdr" <<'STUB'
#!/usr/bin/env bash
set -eu
d=$FM_OMNI_FIXTURE
printf '%s\n' "$*" >> "$d/herdr"
[ -f "$d/allow-herdr" ] || exit 98
case "${1:-} ${2:-}" in
  'status --json') printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":true}}\n' ;;
  'pane get')
    cwd=$(cat "$d/cwd")
    printf '{"result":{"pane":{"pane_id":"%s","cwd":"%s","foreground_cwd":"%s"}}}\n' "$3" "$cwd" "$cwd" ;;
  'workspace list') printf '{"result":{"workspaces":[]}}\n' ;;
  'workspace create') printf '{"result":{"workspace":{"workspace_id":"ws"},"tab":{"tab_id":"seed"},"root_pane":{"pane_id":"%%1"}}}\n' ;;
  'tab list') printf '{"result":{"tabs":[]}}\n' ;;
  'tab create') printf '{"result":{"tab":{"tab_id":"tab"},"root_pane":{"pane_id":"%%9"}}}\n' ;;
  'pane run'|'pane send-text')
    payload=${4:-}
    case "$payload" in
      'cd -- '*) path=${payload#cd -- }; path=${path#\'}; printf '%s' "${path%\'}" > "$d/cwd" ;;
      ". '"*"'") staged=${payload#". '"}; staged=${staged%"'"}
        if [ -f "$staged" ]; then cp "$staged" "$d/launch"; fi ;;
    esac ;;
  'agent get') printf '{"result":{"agent":{"agent_status":"idle"}}}\n' ;;
esac
STUB
chmod +x "$fakebin/treehouse" "$fakebin/herdr"
fm_test_fake_sleep_noop "$fakebin"
fm_fake_exit0 "$fakebin" claude codex

# The shell suite is also the CI runner entry point for the Python tests.
python3 "$ROOT/tests/fm-omnigent-api.test.py"
export FM_OMNIGENT_SERVER
start_loopback() {
  local url_file=$1
  python3 "$ROOT/tests/fm-omnigent-api.test.py" serve "$url_file" "$FM_OMNI_LOG" &
  server_pid=$!
  for _ in $(seq 1 100); do
    [ ! -s "$url_file" ] || break
    /bin/sleep 0.05
  done
  [ -s "$url_file" ] || fail "loopback fixture did not start"
  FM_OMNIGENT_SERVER=$(cat "$url_file")
}
start_loopback "$fixture/url"

# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"
fm_backend_validate_spawn omnigent
fm_backend_validate_harness omnigent claude
if fm_backend_validate_harness omnigent pi 2>/dev/null; then fail "unsupported harness admitted"; fi
assert_equals omnigent "$(FM_BACKEND=omnigent fm_backend_name)" "environment selection"
printf 'omnigent\n' > "$FM_CONFIG_OVERRIDE/backend"
assert_equals omnigent "$(fm_backend_name)" "config selection"
rm "$FM_CONFIG_OVERRIDE/backend"
[ "$(OMNIGENT=1 fm_backend_name)" != omnigent ] || fail "native marker auto-selected the direct backend"
pass "Omnigent backend registration requires an explicit selector"

id="omnigent-direct-$$"
task_ids+=("$id")
project="$TMP_ROOT/project"
slot="$TMP_ROOT/slot"
fm_git_worktree "$project" "$slot" "fm/$id"
printf '%s\n' "$slot" > "$fixture/slot"
fm_test_spawn_brief "$FM_HOME" "$id" "Exercise the direct Omnigent launch."
printf 'on\n' > "$FM_CONFIG_OVERRIDE/omnigent"
out=$(OMNIGENT=1 FM_OMNIGENT=on "$TMP_ROOT/code/bin/fm-spawn.sh" "$id" "$project" \
  --backend omnigent --scout --harness codex 2>&1) || fail "$out"
meta="$FM_STATE_OVERRIDE/$id.meta"
assert_equals omnigent "$(fm_backend_of_meta "$meta")" "direct backend metadata"
assert_equals "$FM_OMNIGENT_SERVER#conv-fixture" "$(fm_backend_target_of_meta "$meta")" "durable session target"
assert_absent "$fixture/wrapper" "direct launch invoked the wrapper"
assert_absent "$fixture/herdr" "direct launch invoked Herdr"
assert_grep "get --lease --lease-holder $id" "$fixture/treehouse" "task must lease its own worktree"
jq -es --arg slot "$slot" --arg id "$id" 'any(.[]; .[0] == "POST" and .[1] == "/v1/sessions" and .[2].workspace == $slot and .[2].title == ($id + " · project [scout]") and .[2].idle_timeout_s == 1800 and .[2].labels.fm_task == $id and .[2].labels.fm_repo == "project" and .[2].labels.fm_kind == "scout" and .[2].labels.fm_role == "worker") and
  any(.[]; .[2].type? == "message" and (.[2].data.content[0].text | contains("Exercise the direct Omnigent launch.")))' \
  "$FM_OMNI_LOG" >/dev/null || fail "the leased workspace, title/labels, idle_timeout_s, or launch brief did not reach Omnigent"
pass "direct spawn uses Treehouse and the Omnigent API with zero wrapper or Herdr calls"

out=$(FM_OMNIGENT_SERVER=http://127.0.0.1:1 "$ROOT/bin/fm-send.sh" "$id" "Check the inbox" 2>&1) || fail "$out"
jq -es 'any(.[]; .[2].type? == "message" and (.[2].data.content[0].text | contains("instructions")))' \
  "$FM_OMNI_LOG" >/dev/null || fail "steering inbox doorbell did not reach the recorded server"
out=$("$ROOT/bin/fm-crew-state.sh" "$id" 2>&1) || fail "$out"
assert_contains "$out" 'working' "session status should drive crew-state"
out=$("$ROOT/bin/fm-control.sh" "$id" interrupt 2>&1) || fail "$out"
assert_contains "$out" 'cancel=confirmed' "native interrupt requires an idle read-back"
printf 'report\n' > "$FM_DATA_OVERRIDE/$id/report.md"
printf 'decisions_reviewed=1\ndecision_keys=\n' >> "$meta"
: > "$TMP_ROOT/stall-stop"
if out=$("$ROOT/bin/fm-teardown.sh" "$id" 2>&1); then fail "teardown accepted an unconfirmed stop"; fi
assert_contains "$out" 'could not confirm' "teardown must identify the unconfirmed stop"
assert_present "$meta" "an unconfirmed stop must retain task metadata"
if rg -q 'return --force' "$fixture/treehouse"; then fail "teardown returned an unconfirmed owner lease"; fi
rm "$TMP_ROOT/stall-stop"
out=$("$ROOT/bin/fm-control.sh" "$id" exit 2>&1) || fail "$out"
assert_contains "$out" "stopped $id" "native stop was not proven"
out=$("$ROOT/bin/fm-teardown.sh" "$id" 2>&1) || fail "$out"
assert_absent "$meta" "teardown should remove task metadata"
assert_grep 'return --force' "$fixture/treehouse" "teardown must return the lease after archive"
assert_absent "$slot/.codex/config.toml" "session-provider environment must be removed before return"
pass "direct send, crew-state, interrupt, exit, and stop-before-return teardown"

id="omnigent-claude-$$"
task_ids+=("$id")
project="$TMP_ROOT/claude-project"
slot="$TMP_ROOT/claude-slot"
fm_git_worktree "$project" "$slot" "fm/$id"
printf '%s\n' "$slot" > "$fixture/slot"
fm_test_spawn_brief "$FM_HOME" "$id" "Exercise the isolated Claude account."
config_path="$HOME/.agents/state/observation/serve/omnigent/config"
mkdir -p "$config_path" "$HOME/.claude-isolated"
printf 'providers:\n  claude-isolated:\n    env:\n      CLAUDE_CONFIG_DIR: ~/.claude-isolated\n' > "$config_path/config.yaml"
fm_test_claude_home_trust "$FM_HOME" "$HOME/.claude-isolated/.claude.json"
printf 'omnigent\n' > "$FM_CONFIG_OVERRIDE/backend"
out=$(CLAUDE_CONFIG_DIR="$HOME/.claude-isolated" FM_OMNIGENT_WORKER_IDLE_TIMEOUT_S=900 "$TMP_ROOT/code/bin/fm-spawn.sh" "$id" "$project" \
  --scout --harness claude 2>&1) || fail "$out"
jq -es --arg slot "$slot" 'any(.[]; .[1] == "/v1/sessions" and .[2].workspace == $slot and
  .[2].agent_id == "ag-claude" and .[2].account == "isolated" and .[2].idle_timeout_s == 900)' "$FM_OMNI_LOG" >/dev/null \
  || fail "Claude launch lost its account selection or idle_timeout_s override"
assert_absent "$fixture/wrapper" "configured direct Claude launch invoked the wrapper"
assert_absent "$fixture/herdr" "configured direct Claude launch invoked Herdr"
printf 'report\n' > "$FM_DATA_OVERRIDE/$id/report.md"
printf 'decisions_reviewed=1\ndecision_keys=\n' >> "$FM_STATE_OVERRIDE/$id.meta"
out=$("$ROOT/bin/fm-teardown.sh" "$id" 2>&1) || fail "$out"
pass "config/backend=omnigent carries the isolated Claude account to session creation"

# Use a fresh home and server so any concurrent transcript probes are
# attributable to the recorded direct sessions, not this Herdr launch.
kill "$server_pid"
wait "$server_pid" 2>/dev/null || true
FM_OMNI_LOG="$TMP_ROOT/herdr-http.jsonl"
start_loopback "$fixture/herdr-url"
FM_HOME="$TMP_ROOT/herdr-home"
FM_STATE_OVERRIDE="$FM_HOME/state"
FM_DATA_OVERRIDE="$FM_HOME/data"
FM_CONFIG_OVERRIDE="$FM_HOME/config"
FM_PROJECTS_OVERRIDE="$FM_HOME/projects"
fm_test_spawn_home "$FM_HOME" codex
id="omnigent-off-$$"
task_ids+=("$id")
project="$TMP_ROOT/herdr-project"
slot="$TMP_ROOT/herdr-slot"
fm_git_init_commit "$project"
git clone -q "$project" "$slot"
printf '%s\n' "$slot" > "$fixture/slot"
printf '%s' "$project" > "$fixture/cwd"
fm_test_spawn_brief "$FM_HOME" "$id"
: > "$fixture/allow-herdr"
printf 'herdr\n' > "$FM_CONFIG_OVERRIDE/backend"
printf 'off\n' > "$FM_CONFIG_OVERRIDE/omnigent"
out=$(OMNIGENT=1 FM_OMNIGENT=on "$TMP_ROOT/code/bin/fm-spawn.sh" "$id" "$project" \
  --backend herdr --scout --harness codex 2>&1) || fail "$out"
assert_equals herdr "$(fm_backend_of_meta "$FM_STATE_OVERRIDE/$id.meta")" "Herdr worker metadata"
assert_equals mode "$(cat "$fixture/wrapper")" "Herdr should read policy without invoking a wrapper action"
assert_present "$fixture/launch" "Herdr should receive a native launch command"
if rg -q 'fm-omnigent.sh|__OMNIGENTHOME__' "$fixture/launch"; then fail "Herdr launch used the Omnigent wrapper"; fi
if [ -s "$FM_OMNI_LOG" ]; then
  jq -r '.[0:2] | @tsv' "$FM_OMNI_LOG" >&2
  fail "Herdr off reached the Omnigent API"
fi
pass "config/omnigent=off launches pure Herdr despite inherited Omnigent markers"
