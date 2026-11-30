#!/usr/bin/env bash
# Contracts for the Omnigent launch boundary and its observed process shapes.
# Run with --claude-accounts for focused Claude account boundary checks.
# Run with --probe for focused session-probe and supervision checks.
# Run with --polling for focused snapshot request-budget checks.
# Run with --launch for early identity and launch readiness checks.
# Run with --receipt-lock for the receipt publication-contention regression.
# Run with --early-host for early identity before remote host binding.
# Run with --stop-proof for saved native-stop and never-attempted launch proof.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$ROOT/bin/fm-agent-process-lib.sh"

if [ "${1:-}" != --claude-accounts ] && [ "${1:-}" != --probe ]; then
for harness in claude codex kiro agy antigravity; do
  got=$(fm_agent_process_classify_name python3.12 python3 "/home/user/serve/runtime/bin/python3 /home/user/serve/runtime/bin/omnigent $harness --server http://127.0.0.1:6767")
  [ "$got" = agent ] || fail "Omnigent $harness Python wrapper should be an agent, got $got"
  got=$(fm_agent_process_classify_name python3.12 python3 "/home/user/serve/runtime/bin/python3 -P -m omnigent.cli $harness --server http://127.0.0.1:6767")
  [ "$got" = agent ] || fail "Omnigent $harness module wrapper should be an agent, got $got"
done
for args in \
  'python3 -P -m omnigent.cli server' \
  'python3 -P -m omnigent.cli --version' \
  'python3 -P -m omnigent.host._daemon_entry --local' \
  'python3 -P -m omnigent.cli codex-helper' \
  'python3 -P -m omnigent.client codex' \
  'python3 /tmp/probe.py -P -m omnigent.cli codex' \
  'python3 /home/user/bin/omnigent server' \
  'python3 /home/user/bin/omnigent host' \
  'python3 /tmp/probe.py omnigent codex' \
  'python3 -c print(omnigent) codex' \
  'python3 /tmp/not-omnigent codex'; do
  got=$(fm_agent_process_classify_name python3.12 python3 "$args")
  [ "$got" = other ] || fail "non-agent command was classified $got: $args"
done
pass 'only native Omnigent launch commands identify an agent'
fi

TMP_ROOT=$(fm_test_tmproot fm-omnigent)
native_pid=''
cleanup() {
  if [ -n "$native_pid" ]; then
    kill -TERM "$native_pid" 2>/dev/null || true
    wait "$native_pid" 2>/dev/null || true
  fi
  fm_test_cleanup
}
trap cleanup EXIT
mkdir -p "$TMP_ROOT/home" "$TMP_ROOT/config" "$TMP_ROOT/tools" "$TMP_ROOT/serve/runtime/bin"
export HOME="$TMP_ROOT/home"
export FM_HOME="$TMP_ROOT/home"
unset FM_STATE_OVERRIDE FM_OMNIGENT_PREFLIGHT FM_OMNIGENT_RECORD_META FM_OMNIGENT_RECORD_GEN
OMNI="$ROOT/bin/fm-omnigent.sh"
if [ "${1:-}" != --claude-accounts ] && [ "${1:-}" != --probe ]; then
mode() { env -u FM_OMNIGENT -u OMNIGENT "$OMNI" mode "$TMP_ROOT/config"; }
[ "$(mode)" = off ] || fail 'ordinary sessions must stay native'
[ "$(OMNIGENT=1 "$OMNI" mode "$TMP_ROOT/config")" = on ] || fail 'verified Omnigent marker must enable wrapping'
printf 'off\n' > "$TMP_ROOT/config/omnigent"
for marker in 0 1; do
  if OMNIGENT="$marker" "$OMNI" mode "$TMP_ROOT/config" > "$TMP_ROOT/error" 2>&1; then fail 'removed home opt-out accepted'; fi
done
printf 'on\n' > "$TMP_ROOT/config/omnigent"
[ "$(mode)" = on ] || fail 'home opt-in must work without detection'
printf 'auto\n' > "$TMP_ROOT/config/omnigent"
[ "$(FM_OMNIGENT=on "$OMNI" mode "$TMP_ROOT/config")" = on ] || fail 'inherited session mode must reach a secondmate'
[ "$(FM_OMNIGENT=off OMNIGENT=1 "$OMNI" mode "$TMP_ROOT/config")" = on ] || fail 'inherited native mode disabled detection'
[ "$(env -u OMNIGENT FM_OMNIGENT=off "$OMNI" mode "$TMP_ROOT/config")" = off ] || fail 'ordinary inherited native mode changed'
if FM_OMNIGENT=typo "$OMNI" mode "$TMP_ROOT/config" > "$TMP_ROOT/error" 2>&1; then fail 'invalid inherited mode accepted'; fi
printf 'typo\n' > "$TMP_ROOT/config/omnigent"
if mode > "$TMP_ROOT/error" 2>&1; then fail 'invalid home policy accepted'; fi
rm "$TMP_ROOT/config/omnigent"
ln -s "$TMP_ROOT/home" "$TMP_ROOT/config/omnigent"
if mode > "$TMP_ROOT/error" 2>&1; then fail 'symlink home policy accepted'; fi
rm "$TMP_ROOT/config/omnigent"
pass 'session detection, explicit home policy, and inherited mode fail closed'
fi

. "$ROOT/tests/omnigent-fixture.sh"
fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
export PATH="$TMP_ROOT/tools:$PATH"
OMNI_STATUS="$TMP_ROOT/serve/status.json"
OMNI_RESULT="$TMP_ROOT/serve/result.json"
early_host_checks() {
  local -x HOME="$TMP_ROOT/early-home" FM_HOME="$TMP_ROOT/early-home"
  local -x PATH="$TMP_ROOT/early-tools:$PATH"
  local OMNI_RESULT="$TMP_ROOT/early-serve/result.json"
  local -x FM_TEST_SEAM=1 FM_TEST_OMNIGENT_NAMING_BUDGET=12
  local -x FM_OMNIGENT_SERVER=https://omnigent.example.ts.net FM_OMNIGENT_HOST=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  local -x FM_OMNIGENT_RECORD_META="$HOME/state/early.meta" FM_OMNIGENT_RECORD_GEN=early.remote.1
  (
  fm_test_omnigent_service "$TMP_ROOT/early-serve" "$TMP_ROOT/early-tools"
  mkdir -p "$HOME/state"
  printf '{"argv":["codex"]}\n' > "$OMNI_RESULT"
  reset_early() {
    rm -f "$TMP_ROOT/serve/host-read-count"
    printf 'spawn_gen=early.remote.1\nomnigent=on\nomnigent_remote_server=%s\n' "$FM_OMNIGENT_SERVER" > "$FM_OMNIGENT_RECORD_META"
  }
  title_early() { bash "$OMNI" _title-session "$FM_OMNIGENT_SERVER" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa codex fixture "$(date +%s)"; }
  reset_early
  if title_early > "$TMP_ROOT/early.out" 2>&1; then fail 'an unbound host became verified'; fi
  grep -q '^omnigent_unnamed=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ' "$FM_OMNIGENT_RECORD_META" \
    || fail 'early remote session was discarded before host binding'
  reset_early
  OMNI_SESSION_HOST_AFTER=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb title_early > "$TMP_ROOT/early.out" 2>&1 \
    || fail "expected host never became verified: $(cat "$TMP_ROOT/early.out")"
  grep -qx 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$FM_OMNIGENT_RECORD_META" || fail 'expected host binding was not recorded'
  reset_early
  if OMNI_SESSION_HOST=cccccccccccccccccccccccccccccccc title_early > "$TMP_ROOT/early.out" 2>&1; then fail 'foreign host was accepted'; fi
  ! grep -Eq '^omnigent_(session|unnamed)=' "$FM_OMNIGENT_RECORD_META" || fail 'foreign host identity was kept'
  reset_early
  printf 'omnigent_retired_gen=early.remote.1\n' >> "$FM_OMNIGENT_RECORD_META"
  title_early > "$TMP_ROOT/early.out" 2>&1 || true
  ! grep -q '^omnigent_unnamed=' "$FM_OMNIGENT_RECORD_META" || fail 'late unverified identity changed a retired record'
  reset_early
  sed 's/early.remote.1/newer.remote.2/' "$FM_OMNIGENT_RECORD_META" > "$TMP_ROOT/newer.meta"
  mv "$TMP_ROOT/newer.meta" "$FM_OMNIGENT_RECORD_META"
  OMNI_SESSION_HOST=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb title_early > "$TMP_ROOT/early.out" 2>&1 || true
  ! grep -Eq '^omnigent_(session|unnamed)=' "$FM_OMNIGENT_RECORD_META" || fail 'old identity changed a superseding record'
  pass 'early remote identity survives absent host binding and rejects foreign or stale ownership'
  )
}
case "${1:-}" in ''|--early-host) early_host_checks ;; esac
[ "${1:-}" != --early-host ] || exit 0
receipt_lock_checks() (
  . "$ROOT/bin/fm-wake-lib.sh"
  mkdir -p "$HOME/state"
  meta="$HOME/state/worker.meta"
  printf 'spawn_gen=lock.1\nomnigent_launch_deadline=%s\n' "$(($(date +%s) + 60))" > "$meta"
  lock=$(fm_meta_lock_path "$meta")
  fm_lock_acquire_wait "$lock"
  bash "$OMNI" ack-launch "$meta" lock.1 > "$TMP_ROOT/receipt.out" 2>&1 &
  receipt_pid=$!
  sleep 12
  fm_lock_release "$lock"
  wait "$receipt_pid" || fail 'a valid receipt failed during ordinary spawn publication contention'
  grep -qx 'omnigent_launch_ack=lock.1' "$meta" || fail 'contended receipt was not recorded'
  pass 'receipt lock wait respects the launch readiness budget'
)
case "${1:-}" in ''|--receipt-lock) receipt_lock_checks ;; esac
[ "${1:-}" != --receipt-lock ] || exit 0
launch_checks() {
  local -x HOME="$TMP_ROOT/launch-home" FM_HOME="$TMP_ROOT/launch-home"
  local -x PATH="$TMP_ROOT/launch-tools:$PATH"
  (
  fm_test_omnigent_service "$TMP_ROOT/launch-serve" "$TMP_ROOT/launch-tools"
  state="$HOME/state"
  mkdir -p "$state" "$TMP_ROOT/worktree"
  now=$(date +%s)
  gen=s$now.1.1
  meta="$state/worker.meta"
  printf 'harness=codex\nkind=scout\nworktree=%s\nomnigent=on\nspawn_gen=%s\nomnigent_launch_deadline=%s\n' \
    "$TMP_ROOT/worktree" "$gen" "$((now + 360))" > "$meta"
  export FM_OMNIGENT_RECORD_META="$meta" FM_OMNIGENT_RECORD_GEN="$gen"
  rc=0
  OMNI_RECORD_MODE=early-failure bash "$OMNI" run codex 'brief' 2> "$TMP_ROOT/error" || rc=$?
  [ "$rc" = 1 ] || fail 'binding failure lost the native exit status'
  for _ in $(seq 1 100); do grep -q '^omnigent_session=' "$meta" && break; sleep 0.1; done
  grep -qx 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$meta" \
    || fail 'binding failure lost its early session identity'
  pass 'fragmented early session identity survives a later binding failure'

  readiness() { bash "$OMNI" launch-status "$meta"; }
  printf 'spawn_gen=legacy.1\n' | bash "$OMNI" launch-fields > "$TMP_ROOT/fields"
  [ ! -s "$TMP_ROOT/fields" ] || fail 'legacy route invented readiness fields'
  for invalid in \
    $'spawn_gen=g1\nomnigent_launch_deadline=1\nomnigent_launch_deadline=2' \
    $'spawn_gen=g1\nomnigent_launch_deadline=bad' \
    $'spawn_gen=g1\nomnigent_launch_deadline=1\nomnigent_launch_ack=g2' \
    $'spawn_gen=g1\nomnigent_launch_deadline=1\nomnigent_launch_future=unknown'; do
    if printf '%s\n' "$invalid" | bash "$OMNI" launch-fields > "$TMP_ROOT/fields" 2> "$TMP_ROOT/fields-error"; then
      fail 'malformed remote launch fields were accepted'
    fi
    [ ! -s "$TMP_ROOT/fields" ] || fail 'rejected launch fields produced a partial route'
  done
  for _ in $(seq 1 100); do grep -q '^omnigent_launch_error=' "$meta" && break; sleep 0.1; done
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "failed" and .reason == "launch-ended-unconfirmed"' "$TMP_ROOT/result" >/dev/null \
    || fail 'ended launch was not reported failed'
  # A fresh generation cannot inherit the previous failure or acknowledgement.
  gen=s$now.2.2
  printf 'harness=codex\nkind=scout\nworktree=%s\nomnigent=on\nspawn_gen=%s\nomnigent_launch_deadline=%s\n' \
    "$TMP_ROOT/worktree" "$gen" "$((now + 360))" > "$meta"
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "launch-pending"' "$TMP_ROOT/result" >/dev/null || fail 'submission was reported started'
  FM_HOME="$HOME" bash "$ROOT/bin/fm-crew-state.sh" worker > "$TMP_ROOT/crew"
  grep -q 'source: omnigent.*launch-pending' "$TMP_ROOT/crew" || fail 'supervisor hid pending launch'
  if bash "$OMNI" ack-launch "$meta" old.gen; then fail 'stale acknowledgement accepted'; fi
  bash "$OMNI" ack-launch "$meta" "$gen"
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "launch-pending"' "$TMP_ROOT/result" >/dev/null || fail 'ack without verified session reported started'
  printf 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nomnigent_server=http://127.0.0.1:6767\n' >> "$meta"
  printf 'omnigent_launch_verified_at=%s\n' "$now" >> "$meta"
  readiness > "$TMP_ROOT/result"
  jq -e --arg gen "$gen" '.outcome == "started" and .generation == $gen' "$TMP_ROOT/result" >/dev/null \
    || fail 'verified session plus brief acknowledgement did not report started'
  bash "$OMNI" ack-launch "$meta" "$gen"
  printf 'omnigent_retired_gen=%s\n' "$gen" >> "$meta"
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "started"' "$TMP_ROOT/result" >/dev/null || fail 'retirement rewrote successful launch history'
  if bash "$OMNI" ack-launch "$meta" "$gen"; then fail 'retired acknowledgement accepted'; fi
  sed '/^omnigent_retired_gen=/d' "$meta" > "$TMP_ROOT/meta"
  mv "$TMP_ROOT/meta" "$meta"
  # Recording an identity after the deadline cannot turn failure into started.
  sed 's/^omnigent_launch_verified_at=.*/omnigent_launch_verified_at=9999999999/; s/^omnigent_launch_deadline=.*/omnigent_launch_deadline=1/' \
    "$meta" > "$TMP_ROOT/meta"
  mv "$TMP_ROOT/meta" "$meta"
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "failed" and .reason == "readiness-timeout"' "$TMP_ROOT/result" >/dev/null \
    || fail 'late identity verification revived expired readiness'
  pass 'launch readiness requires this generation and both identity and brief consumption'

  sed '/^omnigent_launch_ack=/d; s/^omnigent_launch_deadline=.*/omnigent_launch_deadline=1/' "$meta" > "$TMP_ROOT/meta"
  mv "$TMP_ROOT/meta" "$meta"
  readiness > "$TMP_ROOT/result"
  jq -e '.outcome == "failed" and .reason == "readiness-timeout" and .session == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' \
    "$TMP_ROOT/result" >/dev/null || fail 'timeout hid failed readiness or its retained session'
  FM_HOME="$HOME" bash "$ROOT/bin/fm-crew-state.sh" worker > "$TMP_ROOT/crew"
  grep -q '^state: failed.*source: omnigent.*readiness-timeout' "$TMP_ROOT/crew" || fail 'supervisor hid launch failure'
  if bash "$OMNI" ack-launch "$meta" "$gen"; then fail 'late acknowledgement accepted'; fi
  pass 'unconfirmed launch fails within its budget without discarding its session'
  )
}
case "${1:-}" in
  ''|--launch) launch_checks ;;
esac
[ "${1:-}" != --launch ] || exit 0
# Locked cleanup for a wrapped task, as teardown reaches it after taking the
# lifecycle and record locks. Prints the helper's output; returns its status.
close_locked() ( # <task meta> <task id>
  SCRIPT_DIR="$ROOT/bin"
  . "$ROOT/bin/fm-backend.sh"
  . "$ROOT/bin/fm-timing-lib.sh"
  . "$ROOT/bin/fm-control-exit-lib.sh"
  FM_CONTROL_EXIT_WAIT=2 FM_CONTROL_POLL=0.05 fm_control_omnigent_close_locked "$1" "$2" 2>&1
)
stop_proof_checks() {
  local -x FM_HOME="$TMP_ROOT/stop-proof" FM_STATE_OVERRIDE="$TMP_ROOT/stop-proof/state"
  (
  . "$ROOT/bin/fm-wake-lib.sh"
  state=$FM_STATE_OVERRIDE
  mkdir -p "$state"
  meta="$state/worker.meta"
  session=5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a server=http://127.0.0.1:6767 gen=s9.1.1
  receipt="$state/omnigent-retirements/worker.stop"
  service="$TMP_ROOT/serve"
  printf '{"argv":["codex"]}\n' > "$service/result.json"
  bind() { # [generation] [session] [server]
    printf 'omnigent=on\nharness=codex\nspawn_gen=%s\nomnigent_session=%s\nomnigent_server=%s\n' \
      "${1:-$gen}" "${2:-$session}" "${3:-$server}" > "$meta"
  }
  reset() {
    rm -rf "$state/omnigent-retirements"
    rm -f "$service/native-stopped.json" "$service/requests.jsonl" "$service/archived.jsonl"
    bind
  }
  fresh() { bash "$OMNI" probe --fresh "$meta"; }
  stop() { bash "$OMNI" _stop-codex "$meta" "$session" "$server" "$gen"; }
  confirm() { bash "$OMNI" _confirm-exit "$meta" "$session" "$server" "$gen" native-stop; }
  stops() { jq -s '[.[] | select(.method == "POST")] | length' "$service/requests.jsonl"; }
  verified_stop() {
    reset
    stop || fail 'exact native stop was not acknowledged'
    [ "$(confirm)" = dead ] || fail 'acknowledged stop was not confirmed in its own attempt'
  }

  # The saved reproduction: a later process must still see the verified stop.
  reset
  [ "$(fresh)" = alive ] || fail 'running native owner did not probe alive'
  stop || fail 'exact native stop was not acknowledged'
  [ "$(fresh)" = unknown ] || fail 'an acknowledgement alone proved the native owner ended'
  [ "$(confirm)" = dead ] || fail 'acknowledged stop was not confirmed in its own attempt'
  [ "$(fresh)" = dead ] || fail 'a later fresh probe forgot the verified native stop'
  [ "$(bash "$OMNI" probe "$meta")" = unknown ] || fail 'a cached consult reused stop proof without a fresh session read'
  mode=$(. "$ROOT/bin/fm-pr-lib.sh"; fm_pr_file_mode "$receipt")
  [ "$mode" = 600 ] || fail "stop receipt is not owner-only: $mode"
  jq -e --arg session "$session" --arg gen "$gen" --arg server "$server" --arg home "$(cd "$FM_HOME" && pwd -P)" '
    .schema == 1 and .completed == true and .runner == "runner_token_ffffffffffffffffffffffffffffffff" and
    .key == {generation:$gen,home:$home,server:$server,session:$session,task:"worker"}' "$receipt" >/dev/null \
    || fail 'stop receipt does not bind the exact incarnation'
  out=$(close_locked "$meta" worker) || fail "locked cleanup refused a saved verified stop: $out"
  [ "$(stops)" = 1 ] || fail 'cleanup sent a second native stop'
  jq -se --arg id "$session" 'length == 1 and .[0].id == $id' "$service/archived.jsonl" >/dev/null \
    || fail 'cleanup did not archive the stopped session'
  [ "$(fresh)" = dead ] || fail 'confirmed archive erased stop proof while the task record remains'
  pass 'a verified native stop survives its exit command for later probes and locked cleanup'

  verified_stop
  out=$(OMNI_ARCHIVE_MODE=http-error close_locked "$meta" worker) || fail "failed archive blocked a proven stop: $out"
  [ "$(fresh)" = dead ] || fail 'failed archive erased stop proof'
  [ "$(find "$state/omnigent-retirements" -name '*.json' | wc -l | tr -d ' ')" = 1 ] || fail 'failed archive lost its retry receipt'
  pass 'stop proof survives archive success and failure independently of the archive retry'

  verified_stop
  refuses() { # <label> <NAME=value for the later process>
    local label=$1 got
    got=$(env "$2" bash "$OMNI" probe --fresh "$meta")
    [ "$got" != dead ] || fail "$label reused the stop receipt"
    out=$(export "${2?}"; close_locked "$meta" worker) \
      && fail "$label released a native owner through locked cleanup: $out"
    assert_contains "$out" 'native owner is unknown' "$label lost the preserved-owner refusal"
    assert_contains "$out" 'only Omnigent can stop that owner or prove it gone' "$label refusal does not name what is missing"
  }
  refuses 'an active response' OMNI_STOP_MODE=active
  refuses 'an unreachable API' OMNI_HEALTH=down
  refuses 'an unreadable session' OMNI_SESSION_STATE=server-error
  refuses 'another runner incarnation' OMNI_SESSION_RUNNER=runner_token_00000000000000000000000000000000
  printf '{"argv":["claude"]}\n' > "$service/result.json"
  refuses 'another wrapper' OMNI_SESSION_STATE=runner-gone
  printf '{"argv":["codex"]}\n' > "$service/result.json"
  bind s9.2.2
  refuses 'a stale generation' OMNI_SESSION_STATE=runner-gone
  bind "$gen" 6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b
  refuses 'another session' OMNI_SESSION_STATE=runner-gone
  bind "$gen" "$session" http://127.0.0.1:6768
  refuses 'another server' OMNI_SESSION_STATE=runner-gone
  bind
  [ "$(env FM_HOME="$TMP_ROOT" bash "$OMNI" probe --fresh "$meta")" = unknown ] || fail 'another home reused the stop receipt'
  [ "$(fresh)" = dead ] || fail 'refusal checks damaged the valid receipt'
  rm -f "$service/native-stopped.json"
  [ "$(fresh)" = alive ] || fail 'a restarted native owner still read as stopped'
  pass 'a changed generation, session, server, runner, wrapper, response or owner state invalidates stop proof'

  verified_stop
  printf 'omnigent_attach_pid=%s\nomnigent_attach_start=%s\n' "$$" "$(fm_pid_start_time "$$")" >> "$meta"
  [ "$(fresh)" = unknown ] || fail 'stop proof was reused while the recorded attach client still runs'
  bind
  printf 'omnigent_attach_pid=%s\nomnigent_attach_start=%s\n' "$$" 'Thu Jan  1 00:00:00 1970' >> "$meta"
  [ "$(fresh)" = dead ] || fail 'an ended attach client with a reused pid blocked stop proof'
  bind
  printf 'omnigent_attach_pid=bad\nomnigent_attach_start=x\n' >> "$meta"
  [ "$(fresh)" = unknown ] || fail 'an unreadable attach identity was treated as ended'
  pass 'stop proof needs a dead or absent recorded attach client'

  verified_stop
  good=$(cat "$receipt")
  rewrite() { (umask 077; printf '%s\n' "$1" > "$receipt"); }
  # The caller has already damaged the receipt; restore it afterwards.
  rejected() { # <label>
    [ "$(fresh)" = unknown ] || fail "$1 stop receipt was accepted"
    rm -rf "$receipt"
    rewrite "$good"
    [ "$(fresh)" = dead ] || fail "restoring the receipt after the $1 case failed"
  }
  rewrite "$(printf '%s' "$good" | jq -c '.completed = false')"; rejected pending
  rewrite '{"schema":1'; rejected truncated
  rewrite "$(printf '%s' "$good" | jq -c '.extra = 1')"; rejected extended
  rewrite "$(printf '%s' "$good" | jq -c '.schema = 2')"; rejected unversioned
  rewrite "$(printf '%s' "$good" | jq -c --arg pad "$(printf '%09000d' 0)" '.runner = $pad')"; rejected oversized
  chmod 640 "$receipt"; rejected group-readable
  mv "$receipt" "$TMP_ROOT/elsewhere.stop"
  ln -s "$TMP_ROOT/elsewhere.stop" "$receipt"; rejected symlinked
  rm -f "$receipt"; rejected missing
  reset
  bash "$OMNI" retire "$meta"
  [ "$(OMNI_SESSION_STATE=runner-gone bash "$OMNI" probe --fresh "$meta")" = unknown ] \
    || fail 'retirement intent and an idle snapshot were backfilled into stop proof'
  pass 'only a complete, exact, owner-only receipt is stop proof; intent and idle snapshots are not'

  # The owner stopped but its acknowledgement was lost: nothing may be saved.
  reset
  if OMNI_STOP_MODE=lost-ack stop; then fail 'a lost acknowledgement was accepted'; fi
  [ ! -e "$receipt" ] || fail 'a lost acknowledgement left a stop receipt'
  [ "$(confirm)" = unknown ] || fail 'an idle session confirmed a stop that was never acknowledged'
  [ "$(fresh)" = unknown ] || fail 'a lost acknowledgement was treated as stop proof'
  # A stop verified in memory but never saved must not be claimed as success.
  reset
  stop || fail 'exact native stop was not acknowledged'
  chmod 770 "$state/omnigent-retirements"
  [ "$(confirm)" = unknown ] || fail 'an unsaved stop receipt was reported as a confirmed stop'
  chmod 700 "$state/omnigent-retirements"
  [ "$(fresh)" = unknown ] || fail 'an interrupted confirmation left consumable stop proof'
  reset
  mkdir -p "$TMP_ROOT/foreign-store"
  ln -s "$TMP_ROOT/foreign-store" "$state/omnigent-retirements"
  if stop; then fail 'a stop whose acknowledgement could not be saved was reported acknowledged'; fi
  [ -z "$(ls -A "$TMP_ROOT/foreign-store")" ] || fail 'a stop receipt was written through a symlinked store'
  rm "$state/omnigent-retirements"
  pass 'a lost acknowledgement or an unsaved receipt refuses the success claim'
  )
}
never_attempted_checks() {
  local -x FM_HOME="$TMP_ROOT/never" FM_STATE_OVERRIDE="$TMP_ROOT/never/state"
  (
  . "$ROOT/bin/fm-wake-lib.sh"
  state=$FM_STATE_OVERRIDE
  mkdir -p "$state" "$TMP_ROOT/never-worktree"
  meta="$state/worker.meta"
  gen=s8.1.1
  service="$TMP_ROOT/serve"
  handoff="$state/.worker.omnigent.$gen.meta"
  record() { # [generation]
    printf 'harness=codex\nkind=scout\nworktree=%s\nomnigent=on\nspawn_gen=%s\nomnigent_launch_deadline=%s\n' \
      "$TMP_ROOT/never-worktree" "${1:-$gen}" "$(($(date +%s) + 360))" > "$meta"
  }
  fresh() { bash "$OMNI" probe --fresh "$meta"; }
  launches() { jq -s '[.[] | select(.event == "launch")] | length' "$service/requests.jsonl"; }
  # A bound launch whose single-use preflight result is missing fails before
  # the runtime is executed, like the selected-account handoff failure.
  failed_launch() {
    FM_OMNIGENT_RECORD_META="$meta" FM_OMNIGENT_RECORD_GEN="$gen" \
      FM_OMNIGENT_PREFLIGHT="$state/.worker.omnigent-preflight.$gen.json" \
      bash "$OMNI" run codex 'brief' > "$TMP_ROOT/never.out" 2>&1
  }
  rm -f "$service/requests.jsonl"
  : > "$service/requests.jsonl"
  record
  [ "$(fresh)" = unknown ] || fail 'an empty binding alone proved no session exists'
  if failed_launch; then fail 'a launch without its preflight result succeeded'; fi
  assert_grep 'invalid preflight handoff' "$TMP_ROOT/never.out" 'the launch did not fail at the preflight boundary'
  [ "$(launches)" = 0 ] || fail 'a launch that failed before the runtime still made a create request'
  if ! grep -qx "spawn_gen=$gen" "$handoff" || ! grep -qx 'omnigent_launch_attempt=never-attempted:preflight' "$handoff"; then
    fail 'a failure before any create request left no generation-bound never-attempted receipt'
  fi
  if ! grep -Eq '^omnigent_launcher_pid=[0-9]+$' "$handoff" || ! grep -q '^omnigent_launcher_start=.' "$handoff"; then
    fail 'the never-attempted receipt does not name its launcher'
  fi
  mode=$(. "$ROOT/bin/fm-pr-lib.sh"; fm_pr_file_mode "$handoff")
  [ "$mode" = 600 ] || fail "never-attempted receipt is not owner-only: $mode"
  [ "$(fresh)" = dead ] || fail 'a never-attempted launch with an ended launcher stayed unknown'
  [ "$(bash "$OMNI" probe "$meta")" = unknown ] || fail 'a cached consult accepted the never-attempted receipt'
  bash "$OMNI" launch-status "$meta" > "$TMP_ROOT/never.status"
  jq -e --arg gen "$gen" '.outcome == "failed" and .reason == "never-attempted" and .generation == $gen and .session == ""' \
    "$TMP_ROOT/never.status" >/dev/null || fail 'supervision was not told the launch never started'
  bash "$ROOT/bin/fm-crew-state.sh" worker > "$TMP_ROOT/never.crew"
  grep -q '^state: failed.*source: omnigent.*never-attempted' "$TMP_ROOT/never.crew" || fail 'crew state hid the never-attempted launch'
  good=$(cat "$handoff")
  out=$(close_locked "$meta" worker) || fail "locked cleanup refused a never-attempted launch: $out"
  [ "$(launches)" = 0 ] || fail 'cleanup of a never-attempted launch contacted the runtime'
  pass 'a launch that failed before any create request can be cleaned up from its receipt'

  restore() { rm -rf "$handoff"; (umask 077; printf '%s\n' "$good" > "$handoff"); record; }
  # The caller has already staged the condition. Without a handoff file the
  # locked capture waits ten seconds for one, so those cases stop at the probe.
  refuses() { # <label> [probe-only]
    [ "$(fresh)" = unknown ] || fail "$1 was accepted as a never-attempted launch"
    if [ "${2:-}" != probe-only ]; then
      out=$(close_locked "$meta" worker) && fail "$1 released an unproven launch through locked cleanup: $out"
      assert_contains "$out" 'native owner is unknown' "$1 lost the preserved-owner refusal"
    fi
    restore
    [ "$(fresh)" = dead ] || fail "restoring the receipt after the $1 case failed"
  }
  retry_refuses() {
    cp "$handoff" "$TMP_ROOT/retry.receipt"
    if failed_launch; then fail "$1 allowed a retry"; fi
    cmp -s "$handoff" "$TMP_ROOT/retry.receipt" || fail "$1 was overwritten by a retry"
    if grep -q 'invalid preflight handoff' "$TMP_ROOT/never.out"; then fail "$1 reached preflight"; fi
    [ "$(launches)" = 0 ] || fail "$1 reached the runtime"
  }
  restore
  record s8.2.2; refuses 'a changed generation' probe-only
  rm -f "$handoff"; refuses 'an absent receipt' probe-only
  printf 'spawn_gen=%s\n' "$gen" > "$handoff"; retry_refuses 'a truncated receipt'; refuses 'a truncated receipt'
  printf '%s\nomnigent_session=%s\n' "$good" 7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c > "$handoff"; refuses 'a receipt beside a session'
  printf '%s\n' "$good" | sed 's/^omnigent_launch_attempt=.*/omnigent_launch_attempt=never-attempted:guess/' > "$handoff"; refuses 'an unknown failed boundary'
  printf '%s\n' "$good" | sed 's/^omnigent_launch_attempt=.*/omnigent_launch_attempt=create-possible/' > "$handoff"; refuses 'a launch that may have created a session'
  { printf '%s\n' "$good"; head -c 5000 /dev/zero | tr '\0' '#'; printf '\n'; } > "$handoff"; refuses 'an oversized receipt'
  chmod 640 "$handoff"; retry_refuses 'a group-readable receipt'; refuses 'a group-readable receipt'
  mv "$handoff" "$TMP_ROOT/elsewhere.handoff"; ln -s "$TMP_ROOT/elsewhere.handoff" "$handoff"; retry_refuses 'a symlinked receipt'; refuses 'a symlinked receipt'
  printf '%s\n' "$good" | sed "s/^omnigent_launcher_pid=.*/omnigent_launcher_pid=$$/; s/^omnigent_launcher_start=.*/omnigent_launcher_start=$(fm_pid_start_time "$$")/" > "$handoff"
  refuses 'a launcher that is still running'
  printf 'omnigent_unnamed=%s http://127.0.0.1:6767 codex-native-ui 1 -\n' 7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c >> "$meta"; refuses 'a late unverified session'
  printf 'omnigent_launch_ack=%s\n' "$gen" >> "$meta"; refuses 'an acknowledged brief'
  printf 'spawn_gen=%s\nomnigent_unnamed=%s http://127.0.0.1:6767 codex-native-ui 1 -\nomnigent_remote_server=\n' \
    "$gen" 7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c > "$handoff"; refuses 'a late session handoff'
  printf '%s\n' "$good" | sed "s/^omnigent_launcher_pid=.*/omnigent_launcher_pid=$$/" > "$handoff"
  [ "$(fresh)" = dead ] || fail 'an ended launcher whose pid was reused blocked cleanup'
  printf '%s\n' "$good" | sed "s/^omnigent_launcher_pid=.*/omnigent_launcher_pid=$$/; s/^omnigent_launch_attempt=.*/omnigent_launch_attempt=create-possible/" > "$handoff"
  retry_refuses 'a reused launcher pid with a different start time'
  restore
  pass 'a changed generation, absent or unsafe receipt, late session, or live launcher keeps the launch unknown'

  # Retirement can race the launch: the launcher then refuses before create.
  restore
  rm -f "$handoff"
  bash "$OMNI" retire "$meta"
  if failed_launch; then fail 'a retired generation launched'; fi
  [ "$(launches)" = 0 ] || fail 'a retired generation made a create request'
  [ "$(fresh)" = dead ] || fail 'concurrent retirement hid the never-attempted receipt'
  # A later launcher of the same generation that reaches the runtime replaces
  # the earlier receipt, so the generation is fenced before any create request.
  record
  rc=0
  FM_OMNIGENT_RECORD_META="$meta" FM_OMNIGENT_RECORD_GEN="$gen" OMNI_RECORD_MODE=missing OMNI_EXIT=1 \
    bash "$OMNI" run codex 'brief' > "$TMP_ROOT/never.out" 2>&1 || rc=$?
  [ "$rc" = 1 ] || fail "a launch that ended without a session record lost its exit status: $rc"
  [ "$(launches)" = 1 ] || fail 'the runtime was not executed'
  grep -qx 'omnigent_launch_attempt=create-possible' "$handoff" || fail 'a launch that reached the runtime kept a never-attempted receipt'
  [ "$(fresh)" = unknown ] || fail 'a launch that may have created a session was treated as never attempted'
  cp "$handoff" "$TMP_ROOT/create-possible.receipt"
  if failed_launch; then fail 'a retry over a possible create succeeded'; fi
  assert_grep 'earlier attempt may have created a session; use the separate owner-stop path' "$TMP_ROOT/never.out" 'the retry did not explain the required recovery path'
  if grep -q 'invalid preflight handoff' "$TMP_ROOT/never.out"; then fail 'the refused retry reached preflight'; fi
  cmp -s "$handoff" "$TMP_ROOT/create-possible.receipt" || fail 'a retry changed the earlier launcher receipt'
  [ "$(launches)" = 1 ] || fail 'a refused retry reached the runtime'
  [ "$(fresh)" = unknown ] || fail 'a refused retry erased uncertainty about the first launch'
  for _ in $(seq 1 100); do grep -q '^omnigent_launch_error=' "$meta" && break; sleep 0.1; done
  out=$(close_locked "$meta" worker) && fail "cleanup released a launch that may have created a session: $out"
  bash "$OMNI" launch-status "$meta" > "$TMP_ROOT/never.status"
  jq -e '.outcome == "failed" and .reason == "launch-ended-unconfirmed"' "$TMP_ROOT/never.status" >/dev/null \
    || fail 'a launch that reached the runtime was reported never attempted'
  # The first session identity of a launch that fails after create survives.
  record
  rm -f "$handoff"
  rc=0
  FM_OMNIGENT_RECORD_META="$meta" FM_OMNIGENT_RECORD_GEN="$gen" OMNI_RECORD_MODE=early-failure \
    bash "$OMNI" run codex 'brief' > "$TMP_ROOT/never.out" 2>&1 || rc=$?
  [ "$rc" = 1 ] || fail 'a binding failure lost the native exit status'
  for _ in $(seq 1 100); do grep -q '^omnigent_session=' "$meta" && break; sleep 0.1; done
  grep -qx 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$meta" || fail 'a failure after create lost its session identity'
  [ ! -e "$handoff" ] || ! grep -q '^omnigent_launch_attempt=never-attempted' "$handoff" \
    || fail 'a failure after create was recorded as never attempted'
  [ "$(OMNI_SESSION_STATE=runner-gone fresh)" = unknown ] || fail 'a created session with an offline runner was treated as stopped'
  # A stopped attach client says nothing about a surviving native owner.
  [ "$(fresh)" = alive ] || fail 'a surviving native owner was hidden by its stopped attach client'
  [ "$(. "$ROOT/bin/fm-backend.sh"; fm_backend_omnigent_agent_state dead "$meta")" = unknown ] \
    || fail 'a stopped attach client proved its native owner ended'
  pass 'a launch that reached the runtime keeps its identity and stays protected'

  # An unbound launch has no task record to protect and writes nothing.
  rm -f "$handoff"
  if FM_OMNIGENT_PREFLIGHT="$state/.missing.json" bash "$OMNI" run codex 'brief' > "$TMP_ROOT/never.out" 2>&1; then
    fail 'an unbound launch without its preflight result succeeded'
  fi
  [ -z "$(find "$state" -name '.*.omnigent.*.meta')" ] || fail 'an unbound launch wrote a launch receipt'
  pass 'only a task-bound launch records its attempt'
  )
}
retirement_checks() (
  . "$ROOT/bin/fm-backend.sh"
  export FM_HOME="$TMP_ROOT/retirement" FM_STATE_OVERRIDE="$TMP_ROOT/retirement/state"
  mkdir -p "$FM_STATE_OVERRIDE"
  meta="$FM_STATE_OVERRIDE/retired.meta"
  receipts="$FM_STATE_OVERRIDE/omnigent-retirements"
  binding() {
    printf 'spawn_gen=%s\nomnigent=on\nomnigent_session=%s\nomnigent_server=http://127.0.0.1:6767\n' "$1" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$meta"
  }
  count() { find "$receipts" -name '*.json' | wc -l | tr -d ' '; }
  binding old.1
  if OMNI_ARCHIVE_MODE=http-error "$OMNI" archive "$meta"; then fail 'archive failure accepted'; fi
  [ -d "$receipts" ] && [ "$(count)" = 1 ] || fail 'failed archive lost retirement receipt'
  binding new.2
  requests_before=$(wc -l < "$TMP_ROOT/serve/requests.jsonl")
  "$OMNI" reconcile-retirements --dry-run "$FM_STATE_OVERRIDE" 10
  [ "$(wc -l < "$TMP_ROOT/serve/requests.jsonl")" = "$requests_before" ] || fail 'retirement preview called the API'
  [ "$(count)" = 1 ] && [ ! -e "$receipts/.cursor" ] || fail 'retirement preview changed inventory'
  time_flag=''
  if [ -x /usr/bin/time ]; then
    if LC_ALL=C /usr/bin/time -l bash -c ':' 2> "$TMP_ROOT/retirement-baseline.time"; then
      time_flag=-l
    elif LC_ALL=C /usr/bin/time -v bash -c ':' 2> "$TMP_ROOT/retirement-baseline.time"; then
      time_flag=-v
    fi
  fi
  receipt_bytes=$(wc -c "$receipts/"*.json | awk 'END {print $1}')
  requests_before=$(wc -l < "$TMP_ROOT/serve/requests.jsonl")
  before=$SECONDS
  if [ -n "$time_flag" ]; then
    LC_ALL=C /usr/bin/time "$time_flag" bash "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10 \
      2> "$TMP_ROOT/retirement-sweep.time"
    rss_bytes() {
      awk '/maximum resident set size/ {print $1; found=1}
        /Maximum resident set size \(kbytes\)/ {printf "%.0f\n", $NF * 1024; found=1}
        END {if (!found) exit 1}' "$1"
    }
    baseline_rss=$(rss_bytes "$TMP_ROOT/retirement-baseline.time") || fail 'interpreter peak RSS was not measured'
    sweep_rss=$(rss_bytes "$TMP_ROOT/retirement-sweep.time") || fail 'reconciler peak RSS was not measured'
    rss_delta=$((sweep_rss - baseline_rss))
    printf 'retirement RSS: baseline=%s peak=%s delta=%s bytes\n' "$baseline_rss" "$sweep_rss" "$rss_delta"
    [ "$rss_delta" -lt $((16 * 1024 * 1024)) ] || fail 'reconciler exceeded additional 16 MiB RSS budget'
  else
    printf 'SKIP retirement peak RSS: /usr/bin/time supports neither -l nor -v\n'
    "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10
  fi
  elapsed=$((SECONDS - before))
  request_count=$(( $(wc -l < "$TMP_ROOT/serve/requests.jsonl") - requests_before ))
  printf 'retirement sweep: elapsed=%ss requests=%s receipt_bytes=%s\n' "$elapsed" "$request_count" "$receipt_bytes"
  [ "$elapsed" -le 11 ] || fail 'measured retirement sweep exceeded home budget'
  [ "$request_count" = 1 ] || fail 'measured retirement sweep exceeded request budget'
  [ "$(count)" = 0 ] || fail 'later sweep did not clear confirmed archive'
  [ "$(fm_meta_get "$meta" spawn_gen)" = new.2 ] || fail 'retry changed replacement generation'
  pass 'failed archive survives binding replacement and succeeds on a later sweep'

  binding unknown.3
  "$OMNI" retire "$meta"
  rm -f "$TMP_ROOT/serve/archived.jsonl"
  for state in runner-gone failed server-error alive; do
    OMNI_SESSION_STATE=$state "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10
    [ "$(count)" = 1 ] || fail 'unknown stop receipt disappeared'
    [ ! -f "$TMP_ROOT/serve/archived.jsonl" ] || fail 'unknown stop triggered archive'
  done
  # A new process models restart: no retry state may live only in the watcher.
  rm "$meta"
  OMNI_SESSION_STATE=runner-gone bash "$ROOT/bin/fm-inactive-reconcile.sh" scan --startup
  [ "$(count)" = 1 ] || fail 'restart lost pending receipt'
  pass 'unknown stop stays pending across independent reconciliation processes'
  receipt=$(find "$receipts" -name '*.json')
  [ "$(wc -c < "$receipt")" -le 8192 ] || fail 'receipt exceeded byte budget'
  mkdir -p "$TMP_ROOT/foreign/state"
  mkdir -m 700 "$TMP_ROOT/foreign/state/omnigent-retirements"
  cp "$receipt" "$TMP_ROOT/foreign/state/omnigent-retirements/"
  FM_HOME="$TMP_ROOT/foreign" "$OMNI" reconcile-retirements "$TMP_ROOT/foreign/state" 10
  [ ! -f "$TMP_ROOT/serve/archived.jsonl" ] || fail 'foreign home receipt triggered archive'
  pass 'receipts stay within byte budget and a foreign home cannot replay them'
  binding unknown.3
  for owner in probe retirement; do
    rm -f "$FM_STATE_OVERRIDE/.retired.omnigent-snapshot.json" \
      "$TMP_ROOT/serve/identity-read.started" "$TMP_ROOT/serve/identity-read.release"
    : > "$TMP_ROOT/serve/requests.jsonl"
    if [ "$owner" = probe ]; then
      OMNI_TITLE_MODE=wait-identity "$OMNI" probe "$meta" > "$TMP_ROOT/retirement-probe" &
    else
      OMNI_TITLE_MODE=wait-identity "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10 > "$TMP_ROOT/retirement-retry" &
    fi
    first=$!
    for ((attempt=0; attempt<100; attempt++)); do
      [ -e "$TMP_ROOT/serve/identity-read.started" ] && break
      sleep 0.05
    done
    [ -e "$TMP_ROOT/serve/identity-read.started" ] || fail 'concurrent retirement fixture did not start its GET'
    if [ "$owner" = probe ]; then
      "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10
    else
      [ "$("$OMNI" probe "$meta")" = unknown ] || fail 'probe trusted an in-flight retirement refresh'
    fi
    touch "$TMP_ROOT/serve/identity-read.release"
    wait "$first"
    [ "$(jq -s '[.[] | select(.method == "GET")] | length' "$TMP_ROOT/serve/requests.jsonl")" = 1 ] \
      || fail 'concurrent probe and retirement multiplied session GETs'
    [ "$(count)" = 1 ] || fail 'contending refresh lost pending retirement'
  done
  pass 'probe and retirement share one in-flight session refresh in either order'
  lifecycle_read() (
    SCRIPT_DIR="$ROOT/bin"
    case "$1" in
      fresh) "$OMNI" probe --fresh "$meta" ;;
      cleanup)
        . "$SCRIPT_DIR/fm-wake-lib.sh"
        . "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
        . "$SCRIPT_DIR/fm-control-exit-lib.sh"
        record_lock=$(fm_meta_lock_path "$meta")
        control_lock="$FM_STATE_OVERRIDE/.control-retired.lock"
        fm_lock_acquire_wait_bounded "$control_lock" 6 || exit 1
        trap 'fm_lock_release "$control_lock"; [ -z "${record_lock:-}" ] || fm_lock_release "$record_lock"' EXIT
        fm_lock_acquire_wait_bounded "$record_lock" 6 || { record_lock=''; exit 1; }
        fm_control_omnigent_close_locked "$meta" retired "$FM_HOME"
        ;;
      exit-confirmation)
        . "$SCRIPT_DIR/fm-control-exit-lib.sh"
        META=$meta BACKEND=tmux T=fixture VERIFY_OMNIGENT_STOP=1 OMNIGENT_EXIT_DELIVERED=1
        OMNIGENT_EXIT_SESSION=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        OMNIGENT_EXIT_SERVER=http://127.0.0.1:6767 OMNIGENT_EXIT_GEN=unknown.3
        fm_backend_agent_state() { printf dead; }
        agent_state
        ;;
      naming)
        FM_OMNIGENT_RECORD_META="$meta" FM_OMNIGENT_RECORD_GEN=unknown.3 \
          "$OMNI" _title-session http://127.0.0.1:6767 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa claude serialized 1
        ;;
    esac
  )
  for reader in fresh cleanup exit-confirmation naming; do
    "$OMNI" retire "$meta"
    rm -f "$TMP_ROOT/serve/identity-read.started" "$TMP_ROOT/serve/identity-read.release" \
      "$TMP_ROOT/lifecycle-read.finished" "$TMP_ROOT/session-get.overlap"
    : > "$TMP_ROOT/serve/requests.jsonl"
    OMNI_SESSION_GET_GUARD="$TMP_ROOT/session-get" OMNI_TITLE_MODE=wait-identity \
      "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10 > "$TMP_ROOT/retirement-retry" &
    first=$!
    for ((attempt=0; attempt<100; attempt++)); do
      [ -e "$TMP_ROOT/serve/identity-read.started" ] && break
      sleep 0.05
    done
    [ -e "$TMP_ROOT/serve/identity-read.started" ] || fail 'retirement did not hold the refresh boundary'
    (
      OMNI_SESSION_GET_GUARD="$TMP_ROOT/session-get" \
        OMNI_SESSION_STATE="$(if [ "$reader" = naming ]; then echo alive; else echo missing; fi)" \
        lifecycle_read "$reader" > "$TMP_ROOT/lifecycle-read.result"
      touch "$TMP_ROOT/lifecycle-read.finished"
    ) &
    second=$!
    sleep 1
    [ ! -e "$TMP_ROOT/lifecycle-read.finished" ] || fail "$reader bypassed the in-flight retirement read"
    touch "$TMP_ROOT/serve/identity-read.release"
    wait "$first"
    wait "$second"
    [ ! -e "$TMP_ROOT/session-get.overlap" ] || fail "$reader overlapped a retirement session GET"
    [ "$(jq -s '[.[] | select(.method == "GET")] | length' "$TMP_ROOT/serve/requests.jsonl")" = 2 ] \
      || fail "$reader did not perform its own fresh read after retirement"
    case "$reader" in
      fresh|exit-confirmation)
        [ "$(cat "$TMP_ROOT/lifecycle-read.result")" = dead ] || fail "$reader lost its fresh result"
        ;;
      cleanup) [ "$(count)" = 0 ] || fail 'serialized cleanup did not retire the stopped binding' ;;
    esac
  done
  pass 'fresh reads, cleanup, exit confirmation and naming serialize with retirement'
  rm -f "$TMP_ROOT/serve/archived.jsonl"
  rm -f "$receipts/"*.json
  binding concurrent.4
  if OMNI_ARCHIVE_MODE=http-error "$OMNI" archive "$meta" >/dev/null 2>&1; then fail 'archive failure accepted'; fi
  before=$SECONDS
  OMNI_SESSION_DELAY=30 "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 1
  [ $((SECONDS - before)) -le 3 ] || fail 'slow archive exceeded sweep deadline'
  [ "$(count)" = 1 ] || fail 'deadline evicted pending receipt'
  OMNI_SESSION_DELAY=1 "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10 &
  first=$!
  OMNI_SESSION_DELAY=1 "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10 &
  second=$!
  wait "$first"
  wait "$second"
  jq -se 'length == 1' "$TMP_ROOT/serve/archived.jsonl" >/dev/null || fail 'concurrent sweeps duplicated archive attempt'
  [ "$(count)" = 0 ] || fail 'concurrent sweep did not retire confirmed archive'
  pass 'slow archive respects sweep deadline and concurrent sweeps coalesce per binding'
  for ((n=1; n<=21; n++)); do
    binding "bound.$n"
    if OMNI_ARCHIVE_MODE=http-error "$OMNI" archive "$meta" >/dev/null 2>&1; then fail 'archive failure accepted'; fi
  done
  # Isolate the count bound from wall-clock expiry. Unsetting Bash's SECONDS
  # removes its clock behavior; BASH_ENV applies only to this invocation and
  # its children. The deadline assertions above keep the real clock.
  printf '%s\n' 'unset SECONDS' 'SECONDS=0' > "$TMP_ROOT/count-clock.sh"
  BASH_ENV="$TMP_ROOT/count-clock.sh" "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 30
  [ "$(count)" = 1 ] || fail 'sweep did not stop at twenty receipts'
  "$OMNI" reconcile-retirements "$FM_STATE_OVERRIDE" 10
  [ "$(count)" = 0 ] || fail 'next sweep did not finish remainder'
  pass 'receipt sweeps process at most twenty bindings'
)
if [ "${1:-}" = --retirement ]; then
  retirement_checks
  exit
fi
if [ "${1:-}" = --stop-proof ]; then
  stop_proof_checks
  never_attempted_checks
  exit
fi
polling_checks() (
  poll_state="$TMP_ROOT/poll/state"
  mkdir -p "$poll_state"
  poll_meta="$poll_state/bound.meta"
  printf 'spawn_gen=poll.1\nomnigent=on\nomnigent_session=%s\nomnigent_server=http://127.0.0.1:6767\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$poll_meta"
  export FM_TEST_SEAM=1 FM_TEST_OMNIGENT_SNAPSHOT_NOW=1000
  requests() { jq -s '[.[] | select(.method == "GET" and (.url | contains("/v1/sessions/")))] | length' "$TMP_ROOT/serve/requests.jsonl"; }
  for tick in 1000 1015 1030 1045; do
    export FM_TEST_OMNIGENT_SNAPSHOT_NOW=$tick
    [ "$("$OMNI" approvals "$poll_meta")" = '[]' ] || fail 'healthy snapshot lost cleared approvals'
    [ "$("$OMNI" probe "$poll_meta")" = alive ] || fail 'healthy snapshot lost runner liveness'
  done
  [ "$(requests)" = 2 ] || fail "one worker minute made $(requests) session GETs instead of 2"
  [ "$(jq -s '[.[] | select(.url? | endswith("/health"))] | length' "$TMP_ROOT/serve/requests.jsonl")" = 0 ] || fail 'healthy session still required health polling'
  pass 'one worker minute shares two session reads across approval and liveness checks'
  export FM_TEST_OMNIGENT_SNAPSHOT_NOW=1060
  pending='[{"elicitation_id":"new","params":{"message":"Claude wants to call **Bash**\nsecret command","content_preview":"SECRET"}}]'
  [ "$(OMNI_PENDING="$pending" "$OMNI" approvals "$poll_meta" | jq -r '.[0].id')" = new ] || fail 'TTL boundary hid a new approval'
  snapshot="$poll_state/.bound.omnigent-snapshot.json"
  if rg -q 'secret|SECRET|content_preview|params' "$snapshot"; then fail 'snapshot persisted private prompt content'; fi
  [ "$(OMNI_SESSION_STATE=missing "$OMNI" probe --fresh "$poll_meta")" = dead ] || fail 'fresh consult reused cached live runner'
  [ "$("$OMNI" probe "$poll_meta")" = alive ] || fail 'fresh consult overwrote the shared snapshot'
  printf 'spawn_gen=poll.2\nomnigent=on\nomnigent_session=%s\nomnigent_server=http://127.0.0.1:6767\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$poll_meta"
  [ "$(OMNI_PENDING='[]' "$OMNI" approvals "$poll_meta")" = '[]' ] || fail 'new generation reused old approval'
  printf 'spawn_gen=poll.2\nomnigent=on\nomnigent_session=%s\nomnigent_server=http://localhost:6767\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb > "$poll_meta"
  [ "$(OMNI_SESSION_STATE=missing "$OMNI" probe "$poll_meta")" = dead ] || fail 'new binding reused old liveness'
  printf 'omnigent_attach_pid=%s\nomnigent_attach_start=unused\n' "$$" >> "$poll_meta"
  before=$(requests)
  if "$OMNI" stop-attach "$poll_meta"; then fail 'cached dead verdict authorized stopping a now-live attach client'; fi
  [ "$(requests)" = "$((before + 1))" ] || fail 'stop-attach did not require a fresh session read'
  pass 'expiry, relaunch and binding changes refresh while lifecycle checks bypass snapshots'

  rm "$snapshot"
  : > "$TMP_ROOT/serve/requests.jsonl"
  export OMNI_SESSION_STATE=server-error
  for tick in 2000 2015 2030 2089 2090 2209 2210; do
    export FM_TEST_OMNIGENT_SNAPSHOT_NOW=$tick
    [ "$("$OMNI" approvals "$poll_meta")" = unknown ] || fail 'failed read reused expired approvals'
    [ "$("$OMNI" probe "$poll_meta")" = unknown ] || fail 'server error supplied a liveness verdict'
    case "$tick" in
      2000|2015) expected=1 ;;
      2030|2089) expected=2 ;;
      2090|2209) expected=3 ;;
      *) expected=4 ;;
    esac
    [ "$(requests)" = "$expected" ] || fail "backoff at $tick made $(requests) requests instead of $expected"
  done
  export FM_TEST_OMNIGENT_SNAPSHOT_NOW=2330
  unset OMNI_SESSION_STATE
  [ "$("$OMNI" probe "$poll_meta")" = alive ] || fail 'server recovery did not restore liveness'
  export FM_TEST_OMNIGENT_SNAPSHOT_NOW=2360
  [ "$("$OMNI" approvals "$poll_meta")" = '[]' ] || fail 'server recovery did not restore approvals'
  [ "$(requests)" = 6 ] || fail 'recovery did not reset the normal cadence'
  rm "$snapshot"
  [ "$(OMNI_HEALTH=down "$OMNI" probe "$poll_meta")" = unknown ] || fail 'unreachable server falsely proved worker death'
  pass 'failed reads back off for 30/60/120 seconds, preserve unknown and recover'

  rm "$snapshot"
  : > "$TMP_ROOT/serve/requests.jsonl"
  for tick in 2500 2530; do
    export FM_TEST_OMNIGENT_SNAPSHOT_NOW=$tick
    [ "$(OMNI_SESSION_DELAY=3 "$OMNI" probe "$poll_meta")" = alive ] || fail 'slow successful read lost liveness'
  done
  export FM_TEST_OMNIGENT_SNAPSHOT_NOW=2589
  [ "$("$OMNI" approvals "$poll_meta")" = '[]' ] || fail 'slow successful read lost approvals'
  [ "$(requests)" = 2 ] || fail 'slow successful reads did not back off'
  printf '{broken' > "$snapshot"
  [ "$("$OMNI" probe "$poll_meta")" = alive ] || fail 'malformed snapshot prevented recovery'
  [ "$(requests)" = 3 ] || fail 'malformed snapshot did not refresh once'
  chmod 666 "$snapshot"
  [ "$("$OMNI" probe "$poll_meta")" = unknown ] || fail 'writable cache was trusted'
  [ "$(requests)" = 3 ] || fail 'unsafe permissions caused an uncached polling fallback'
  chmod 600 "$snapshot"
  pass 'slow successful reads back off and invalid snapshots fail safely'

  rm "$snapshot"
  : > "$TMP_ROOT/serve/requests.jsonl"
  export FM_TEST_OMNIGENT_SNAPSHOT_NOW=3000
  OMNI_SESSION_DELAY=1 "$OMNI" approvals "$poll_meta" > "$TMP_ROOT/concurrent-first" &
  first=$!
  # The fixture logs the GET before its delay, proving refresh holds the lock.
  for ((attempt=0; attempt<100; attempt++)); do
    [ -s "$TMP_ROOT/serve/requests.jsonl" ] && break
    sleep 0.1
  done
  [ "$("$OMNI" probe "$poll_meta")" = unknown ] || fail 'contending refresh was treated as authoritative'
  wait "$first"
  [ "$("$OMNI" probe "$poll_meta")" = alive ] || fail 'completed refresh was not shared'
  [ "$(requests)" = 1 ] || fail 'concurrent callers multiplied session reads'
  rm "$snapshot"
  ln -s "$TMP_ROOT/protected" "$snapshot"
  [ "$("$OMNI" probe "$poll_meta")" = unknown ] || fail 'symlink cache was accepted'
  [ ! -e "$TMP_ROOT/protected" ] || fail 'cache wrote through a symlink'
  [ "$(requests)" = 1 ] || fail 'unsafe cache caused an uncached polling fallback'
  pass 'concurrent refreshes coalesce and unsafe cache paths fail closed'
)
if [ "${1:-}" != --claude-accounts ]; then
  polling_checks
fi
[ "${1:-}" != --polling ] || exit 0
if [ "${1:-}" != --claude-accounts ]; then
probe_home="$TMP_ROOT/probe/state"
mkdir -p "$probe_home"
printf 'omnigent=on\nomnigent_session=%s\nomnigent_server=http://127.0.0.1:6767\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$probe_home/bound.meta"
printf 'harness=codex\nomnigent=on\n' > "$probe_home/newer.meta"
# Connectivity loss cannot prove that the native owner ended.
probe() { "$OMNI" probe --fresh "$probe_home/bound.meta"; }
[ "$(probe)" = alive ] || fail 'live session did not probe alive'
# Real records exceed 150 KB. Bound the entire probe, including shell parsing.
. "$ROOT/bin/fm-timeout-lib.sh"
for state in alive runner-gone; do
  expected=alive
  [ "$state" != runner-gone ] || expected=unknown
  result=$(OMNI_SESSION_PADDING=170000 OMNI_SESSION_STATE="$state" \
    fm_run_timed 6 bash "$OMNI" probe --fresh "$probe_home/bound.meta") \
    || fail "large $state session probe exceeded its completion bound"
  [ "$result" = "$expected" ] || fail "large $state session probed $result instead of $expected"
done
pass 'large session records return the correct supervision verdict within six seconds'
[ "$(OMNI_SESSION_STATE=missing probe)" = dead ] || fail 'confirmed absent session did not probe dead'
for degraded in runner-gone failed archived; do
  [ "$(OMNI_SESSION_STATE=$degraded probe)" = unknown ] || fail "$degraded falsely proved native end"
done
[ "$(OMNI_HEALTH=down probe)" = unknown ] || fail 'unreachable server falsely proved native end'
[ "$(OMNI_SESSION_STATE=server-error probe)" = unknown ] || fail 'unproven session reply was treated as a verdict'
[ "$("$OMNI" probe "$probe_home/newer.meta")" = unknown ] || fail 'record without a session was given a verdict'
(
. "$ROOT/bin/fm-backend.sh"
[ "$(OMNI_SESSION_STATE=missing fm_backend_omnigent_agent_state alive "$probe_home/bound.meta")" = dead ] \
  || fail 'supervision view kept a wrapped worker with a gone session alive'
[ "$(fm_backend_omnigent_agent_state alive "$probe_home/bound.meta")" = alive ] || fail 'supervision view changed a live wrapped worker'
[ "$(OMNI_SESSION_STATE=runner-gone fm_backend_omnigent_agent_state alive "$probe_home/bound.meta")" = unknown ] || fail 'disconnected native owner was not unknown'
[ "$(fm_backend_omnigent_agent_state dead "$probe_home/bound.meta")" = unknown ] || fail 'attach exit counted as native end'
[ "$(OMNI_SESSION_STATE=missing fm_backend_omnigent_agent_state dead "$probe_home/bound.meta")" = dead ] || fail 'confirmed absence did not permit recovery'

[ "$(OMNI_SESSION_STATE=missing "$OMNI" probe "$probe_home/bound.meta")" = dead ] || fail 'could not seed dead supervision snapshot'
[ "$(fm_backend_omnigent_agent_state alive "$probe_home/bound.meta")" = alive ] || fail 'recovery reader trusted cached death'
[ "$(fm_backend_omnigent_agent_state alive "$probe_home/bound.meta" --cached)" = dead ] || fail 'supervision reader did not share snapshot'
rm "$probe_home/.bound.omnigent-snapshot.json"
[ "$(OMNI_HEALTH=down fm_backend_omnigent_agent_state missing "$probe_home/bound.meta")" = unknown ] \
  || fail 'missing attach endpoint falsely proved native end'
[ "$(OMNI_HEALTH=down fm_backend_omnigent_agent_state alive "$probe_home/newer.meta")" = unknown ] \
  || fail 'supervision view probed a record without a session'
)
pass 'supervision separates native absence from connectivity loss and attach state'
fi
if [ "${1:-}" != --claude-accounts ]; then
export OMNI_PENDING='[{"type":"response.elicitation_request","elicitation_id":"approval-1","params":{"message":"Claude wants to call **Bash**\nsecret command","content_preview":"SECRET"}}]'
approvals=$("$OMNI" approvals --fresh "$probe_home/bound.meta")
printf '%s' "$approvals" | jq -e 'length == 1 and .[0].summary == "Claude wants to call Bash"' >/dev/null \
  || fail 'pending approval did not report its safe prompt summary'
case "$approvals" in *secret*|*SECRET*) fail 'approval leaked command details' ;; esac
[ "$(OMNI_TITLE_MODE=http-error "$OMNI" approvals --fresh "$probe_home/bound.meta")" = unknown ] || fail 'failed HTTP request reported an approval'
[ "$(OMNI_PENDING='[{"elicitation_id":null,"params":{"message":"bad"}}]' "$OMNI" approvals --fresh "$probe_home/bound.meta")" = unknown ] || fail 'malformed approval did not report unknown'
[ "$(OMNI_SESSION_PADDING=170000 "$OMNI" approvals --fresh "$probe_home/bound.meta")" = "$approvals" ] || fail 'large session changed approval result'
[ "$(OMNI_SESSION_STATE=server-error "$OMNI" approvals --fresh "$probe_home/bound.meta")" = unknown ] || fail 'unreachable session was treated as parked'
[ "$(OMNI_PENDING='[]' "$OMNI" approvals --fresh "$probe_home/bound.meta")" = '[]' ] || fail 'cleared prompt remained parked'
[ "$("$OMNI" approvals "$probe_home/newer.meta")" = unknown ] || fail 'unbound session was treated as parked'
# Drive the sourced poll check with a wake recorder to test receipt reuse.
# The complete watcher subprocess below checks its real exit behavior.
check_watcher_approvals() (
  . "$ROOT/bin/fm-watch.sh"
  wake() { printf '%s\n' "$1"; }
  # A stopped attach endpoint is not a stopped native owner either.
  fm_backend_agent_state() { printf '%s' "$attach_state"; }
  for attach_state in alive dead missing; do
    rm -f "$probe_home/.bound.omnigent-snapshot.json"
    if OMNI_SESSION_STATE=runner-gone wedge_dead_record session:fm-bound "$probe_home/since" fixture 300 hash bound > "$TMP_ROOT/degraded-wake"; then
      fail "$attach_state attach state reported disconnected native work dead"
    fi
    [ ! -s "$TMP_ROOT/degraded-wake" ] || fail 'disconnect produced a worker-death wake'
  done
  rm -f "$probe_home/.bound.omnigent-snapshot.json"
  omnigent_approval_check session:fm-bound bound > "$TMP_ROOT/first-approval"
  [ "$(cat "$TMP_ROOT/first-approval")" = 'check: bound parked on Omnigent approval at session:fm-bound: Claude wants to call Bash' ] || fail 'first poll did not wake with task, endpoint, and safe heading'
  omnigent_approval_check session:fm-bound bound > "$TMP_ROOT/repeated-approval"
  [ ! -s "$TMP_ROOT/repeated-approval" ] || fail 'same approval woke twice'
  rm "$probe_home/.bound.omnigent-snapshot.json"
  OMNI_PENDING=$(printf '%s' "$OMNI_PENDING" | sed 's/approval-1/approval-2/') \
    omnigent_approval_check session:fm-bound bound > "$TMP_ROOT/new-approval"
  [ -s "$TMP_ROOT/new-approval" ] || fail 'new approval did not wake'
  rm "$probe_home/.bound.omnigent-snapshot.json"
  if OMNI_PENDING='[]' omnigent_approval_check session:fm-bound bound; then fail 'cleared prompt stayed parked'; fi
  rm "$probe_home/.bound.omnigent-snapshot.json"
  if OMNI_SESSION_STATE=server-error omnigent_approval_check session:fm-bound bound; then fail 'unreachable session alarmed'; fi
  printf 'backend=tmux\nharness=claude\n' > "$probe_home/native.meta"
  if omnigent_approval_check session:fm-native native; then fail 'non-Omnigent task alarmed'; fi
  pass 'watcher poll wakes immediately once per approval, with no clear/unknown/native alarms'
)
FM_STATE_OVERRIDE="$probe_home" check_watcher_approvals
rm "$probe_home/.bound.omnigent-snapshot.json"
printf 'worktree=%s\nkind=scout\n' "$TMP_ROOT" >> "$probe_home/bound.meta"
state=$(FM_STATE_OVERRIDE="$probe_home" bash "$ROOT/bin/fm-crew-state.sh" bound)
case "$state" in 'state: parked'*'source: omnigent'*'Claude wants to call Bash'*) ;; *) fail "crew state did not show parked: $state" ;; esac
[ "$(OMNI_PENDING='[{"elicitation_id":"x","params":{"message":"Approve running secret command?"}}]' "$OMNI" approvals --fresh "$probe_home/bound.meta" | jq -r '.[0].summary')" = 'approval prompt (open Omnigent for details)' ] || fail 'unrecognized message was exposed or dropped'
(
  . "$ROOT/tests/watch-triage-helpers.sh"
  dir=$(make_case approval-first-poll)
  cp "$probe_home/bound.meta" "$dir/state/bound.meta"
  printf 'window=test:fm-bound\nharness=claude\n' >> "$dir/state/bound.meta"
  # Thirty seconds between polls: a ten-second exit proves the first poll.
  watch_bg "$dir/state" "$dir/fakebin" "$dir/wake" env FM_POLL=30 \
    FM_FAKE_TMUX_WINDOW=test:fm-bound FM_FAKE_TMUX_CURRENT_COMMAND=claude \
    FM_FAKE_CREW_STATE='state: working · source: pane · harness busy'
  pid=$!
  wait_for_exit "$pid" 100 || fail 'watcher missed approval on its first poll'
  reason='check: bound parked on Omnigent approval at test:fm-bound: Claude wants to call Bash'
  [ "$(cat "$dir/wake")" = "$reason" ] || fail 'watcher did not surface approval'
  pass 'busy pane approval surfaces in the first complete watcher poll'
  check_daemon_approval() (
    . "$ROOT/bin/fm-supervise-daemon.sh"
    LOG="$dir/daemon.log"
    printf '[2026-11-06T00:00:00Z] paused: intentional wait\n' > "$dir/state/bound.status"
    FM_ESCALATE_BATCH_SECS=999 handle_durable_wakes 'heartbeat' "$dir/state"
    [ "$(cat "$dir/state/.subsuper-escalations")" = "$reason" ] || fail 'daemon deferred approval or lost its task, endpoint, or heading'
    [ ! -e "$dir/state/.subsuper-stale-bound" ] || fail 'daemon treated approval as a transient stale'
    [ ! -e "$dir/state/.subsuper-paused-bound" ] || fail 'daemon deferred approval as a declared wait'
    pass 'daemon consumes the durable approval wake immediately despite a declared wait'
  )
  FM_HOME="$dir" FM_STATE_OVERRIDE="$dir/state" FM_DATA_OVERRIDE="$dir/data" FM_CONFIG_OVERRIDE="$dir/config" \
    check_daemon_approval
)
unset OMNI_PENDING
pass 'approval snapshots expose safe summaries and distinguish unknown from cleared'
fi
if [ "${1:-}" = --probe ]; then
  exit 0
fi

"$OMNI" check codex
cp "$OMNI_STATUS" "$TMP_ROOT/enforcing-status.json"
legacy_help='  --env KEY=VALUE'
new_capability_generation() {
  local runtime="$TMP_ROOT/serve/runtime/bin/omnigent"
  cp -p "$runtime" "$runtime.new"
  mv "$runtime.new" "$runtime"
}
new_capability_generation
OMNI_HELP="$legacy_help" CLAUDE_CONFIG_DIR='' "$OMNI" run claude 'personal default'
jq -e '.environment | has("CLAUDE_CONFIG_DIR") | not' "$OMNI_RESULT" >/dev/null || fail 'legacy personal launch received an account override'
if OMNI_HELP="$legacy_help" CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" check claude > "$TMP_ROOT/error" 2>&1; then fail 'legacy daemon accepted GuideX'; fi
grep -q 'running daemon lacks verified exact Claude account enforcement' "$TMP_ROOT/error" || fail 'legacy account refusal omitted requirement'
cp "$TMP_ROOT/enforcing-status.json" "$OMNI_STATUS"
new_capability_generation
CLAUDE_CONFIG_DIR="$HOME/.claude_b/" "$OMNI" check claude
# An unknown fork commit reuses capabilities from the same executable identity.
jq '.omnigent.commit="4bcd9fbf71d38290d7d4915ace697cd08cf515d8"' "$TMP_ROOT/enforcing-status.json" > "$OMNI_STATUS"
: > "$TMP_ROOT/serve/runtime/bin/help.log"
CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" run claude 'GuideX account'
jq -e --arg root "$HOME/.claude_b" '.environment.CLAUDE_CONFIG_DIR == $root' "$OMNI_RESULT" >/dev/null \
  || fail 'capable daemon build did not receive the selected Claude account'
[ "$(wc -l < "$TMP_ROOT/serve/runtime/bin/help.log" | tr -d ' ')" = 0 ] || fail 'unchanged runtime repeated the help probe'
new_capability_generation
OMNI_HELP="$legacy_help
Capabilities:
  claude-account-enforcement" CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" check claude
for help in \
  "$legacy_help
  claude-account-enforcement" \
  "$legacy_help
Capabilities:
  claude-account-enforcement-extra" \
  "$legacy_help
Capabilities:
  other-capability
Examples:
  claude-account-enforcement"; do
  new_capability_generation
  if OMNI_HELP="$help" CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" check claude > "$TMP_ROOT/error" 2>&1; then
    fail 'non-capability text accepted as Claude account enforcement'
  fi
done
new_capability_generation
jq '.omnigent.repository="https://github.com/other/omnigent.git"' "$TMP_ROOT/enforcing-status.json" > "$OMNI_STATUS"
if CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" check claude > "$TMP_ROOT/error" 2>&1; then fail 'foreign repository accepted for account enforcement'; fi
pass 'exact advertised capability admits new fork builds and preserves provenance and single-probe boundaries'
cp "$TMP_ROOT/enforcing-status.json" "$OMNI_STATUS"
CLAUDE_CONFIG_DIR='' "$OMNI" run claude 'personal default'
jq -e '.environment | has("CLAUDE_CONFIG_DIR") | not' "$OMNI_RESULT" >/dev/null || fail 'empty personal selector reached the daemon boundary'
env -u CLAUDE_CONFIG_DIR "$OMNI" run claude 'unconfigured default'
jq -e '.environment | has("CLAUDE_CONFIG_DIR") | not' "$OMNI_RESULT" >/dev/null || fail 'unset default selector was changed at the daemon boundary'

# A login folder that a configured Omnigent account owns is selected by name.
omni_config="$TMP_ROOT/serve/config/config.yaml"
mkdir -p "${omni_config%/*}"
selected_by_env() { # <selector>
  jq -e --arg root "$1" '.environment.CLAUDE_CONFIG_DIR == $root and (.argv | index("--account") | not)' "$OMNI_RESULT" >/dev/null
}
printf '{"host":{"name":"fixture"}}\n' > "$omni_config"
CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" run claude 'no providers'
selected_by_env "$HOME/.claude_b" || fail 'config without providers changed the selector transport'
jq -n --arg dir "$HOME/.claude_b" '{providers:{"claude-subscription":{kind:"subscription",cli:"claude"},
  "claude-guidex":{kind:"subscription",cli:"claude",config_dir:$dir}}}' > "$omni_config"
CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" run claude 'GuideX account'
jq -e '(.argv | index("--account")) as $at | $at != null and .argv[$at + 1] == "guidex" and
  (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
  || fail 'configured GuideX folder did not launch with --account guidex alone'
CLAUDE_CONFIG_DIR="$HOME/.claude_other" "$OMNI" run claude 'other folder'
selected_by_env "$HOME/.claude_other" || fail 'unconfigured folder lost its environment selector'
CLAUDE_CONFIG_DIR="$HOME/.claude_b/" "$OMNI" run claude 'differently spelled folder'
selected_by_env "$HOME/.claude_b/" || fail 'a folder the runner would not match was selected by account'
for selector in unset empty; do
  if [ "$selector" = unset ]; then env -u CLAUDE_CONFIG_DIR "$OMNI" run claude 'default account'
  else CLAUDE_CONFIG_DIR='' "$OMNI" run claude 'default account'; fi
  jq -e '(.argv | index("--account") | not) and (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
    || fail "$selector default account received an account selector"
done
printf '{bad JSON\n' > "$omni_config"
rm -f "$OMNI_RESULT"
if CLAUDE_CONFIG_DIR="$HOME/.claude_b" "$OMNI" run claude 'unreadable config' > "$TMP_ROOT/error" 2>&1; then fail 'failed account lookup launched'; fi
[ ! -e "$OMNI_RESULT" ] || fail 'failed account lookup reached the native wrapper'
grep -q 'cannot resolve the Omnigent account for the selected Claude login' "$TMP_ROOT/error" || fail 'failed account lookup omitted its refusal'
! grep -q 'bad JSON' "$TMP_ROOT/error" || fail 'failed account lookup printed config content'
rm "$omni_config"
pass 'a configured Claude account folder launches by account name; other selectors keep their transport'


# The CLI double emits its own fresh session record on stderr. Drive the real
# launcher, then observe the API requests rather than inspecting launcher text.
wait_title() {
  local attempt
  for ((attempt = 1; attempt <= 80; attempt++)); do
    [ ! -f "$TMP_ROOT/serve/title.json" ] || return 0
    sleep 0.1
  done
  fail 'launch did not PATCH its session title'
}
reset_title() { rm -f "$TMP_ROOT/serve/title.json" "$TMP_ROOT/serve/requests.jsonl" "$TMP_ROOT/serve/first-request.done"; }
if [ "${1:-}" != --claude-accounts ]; then
for harness in claude codex; do
  reset_title
  env -u FM_TASK_ID -u FM_PUBLIC_FOLLOWUP_PRIMARY_HOME FM_HOME="$TMP_ROOT/main" \
    "$OMNI" start "$harness" 2> "$TMP_ROOT/title-error"
  wait_title
  jq -e '.title == "firstmate"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'main title differs'
  jq -se 'length == 4 and .[0].url == "http://127.0.0.1:6767/health" and
    .[1].event == "launch" and .[2].method == "GET" and .[3].method == "PATCH" and
    .[2].url == "http://127.0.0.1:6767/v1/sessions/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and
    .[3].url == .[2].url and .[3].body == {title:"firstmate"}' \
    "$TMP_ROOT/serve/requests.jsonl" >/dev/null || fail 'title requests escaped exact launch ordering or target'
  printf 'Web UI: http://127.0.0.1:6767/c/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$TMP_ROOT/expected-stderr"
  cmp "$TMP_ROOT/expected-stderr" "$TMP_ROOT/title-error" || fail 'native stderr changed'
done
reset_title
env -u FM_TASK_ID -u FM_PUBLIC_FOLLOWUP_PRIMARY_HOME FM_HOME="$TMP_ROOT/main" FM_FRESH_TOKEN=handoff-proof \
  "$OMNI" run claude 'Continue Firstmate' 2> "$TMP_ROOT/title-error"
wait_title
jq -e '.title == "firstmate"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'fresh primary title differs'
jq -e '.environment.FM_FRESH_TOKEN == "handoff-proof" and .environment.FM_TASK_ID == "" and
  (.argv | index("--prompt")) != null' "$OMNI_RESULT" >/dev/null || fail 'fresh launch lost token or initial prompt'
pass 'fresh primary launch keeps the firstmate title and forwards its handoff token'

for harness in claude codex kiro agy; do
  reset_title
  native=('literal prompt')
  [ "$harness" != kiro ] || native=(chat 'literal prompt')
  [ "$harness" != agy ] || native=(--prompt-interactive 'literal prompt')
  FM_HOME="$TMP_ROOT/worker-home" FM_TASK_ID=title-task "$OMNI" run "$harness" "${native[@]}" 2> "$TMP_ROOT/title-error"
  wait_title
  jq -e '.title == "worker-home · title-task"' "$TMP_ROOT/serve/title.json" >/dev/null || fail "$harness worker title differs"
done
reset_title
env -u FM_TASK_ID FM_HOME="$TMP_ROOT/secondmate" FM_PUBLIC_FOLLOWUP_PRIMARY_HOME="$TMP_ROOT/main" \
  "$OMNI" run codex '' 2> "$TMP_ROOT/title-error"
wait_title
jq -e '.title == "secondmate · firstmate"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'secondmate primary title differs'
pass 'main, every wrapped worker, and secondmate primary receive exact role titles'

for title_mode in http-error wrong-id wrong-harness old-session wrong-title invalid-json oversized slow; do
  reset_title
  rc=0
  FM_TEST_OMNIGENT_NAMING_BUDGET=6 OMNI_TITLE_MODE=$title_mode OMNI_EXIT=37 \
    "$OMNI" start codex 2> "$TMP_ROOT/title-error" || rc=$?
  [ "$rc" = 37 ] || fail 'naming changed native exit status'
  for _ in $(seq 1 160); do
    if grep -q 'error: Omnigent session title:' "$TMP_ROOT/title-error"; then break; fi
    sleep 0.1
  done
  grep -q 'error: Omnigent session title:' "$TMP_ROOT/title-error" || fail "$title_mode did not report bounded naming failure"
  if [ "$title_mode" != wrong-title ]; then
    [ ! -f "$TMP_ROOT/serve/title.json" ] || fail "$title_mode renamed an unverified session"
  fi
done
for record_mode in missing wrong-server malformed early-wrong-server; do
  reset_title
  OMNI_RECORD_MODE=$record_mode "$OMNI" start codex 2> "$TMP_ROOT/title-error"
  for _ in $(seq 1 80); do
    if grep -q 'error: Omnigent session title:' "$TMP_ROOT/title-error"; then break; fi
    sleep 0.1
  done
  grep -q 'error: Omnigent session title:' "$TMP_ROOT/title-error" || fail "$record_mode did not report missing launch identity"
  [ ! -f "$TMP_ROOT/serve/title.json" ] || fail "$record_mode renamed a session"
  jq -se 'length == 2 and .[0].url == "http://127.0.0.1:6767/health" and .[1].event == "launch"' \
    "$TMP_ROOT/serve/requests.jsonl" >/dev/null || fail "$record_mode issued a session API request without launch identity"
done
pass 'naming fails visibly within bounds and preserves the native launch exit status'

# A loaded server delays or drops the first request; naming still completes.
for title_mode in slow-first fail-first; do
  reset_title
  OMNI_TITLE_MODE=$title_mode "$OMNI" start codex 2> "$TMP_ROOT/title-error"
  for _ in $(seq 1 300); do [ ! -f "$TMP_ROOT/serve/title.json" ] || break; sleep 0.1; done
  jq -e '.title == "firstmate"' "$TMP_ROOT/serve/title.json" >/dev/null 2>&1 \
    || fail "$title_mode server left the session unnamed: $(cat "$TMP_ROOT/title-error")"
  ! grep -q 'error: Omnigent session title:' "$TMP_ROOT/title-error" || fail "$title_mode reported a naming failure"
done
jq -se '[.[] | select(.method == "GET" and (.url | contains("/v1/sessions/")))] | length == 2' \
  "$TMP_ROOT/serve/requests.jsonl" >/dev/null || fail 'failed first naming GET was not retried exactly once'
pass 'naming outlasts a slow first response and retries a failed one'

reset_title
OMNI_RECORD_MODE=fragmented OMNI_STDOUT_RECORD=1 "$OMNI" start codex > "$TMP_ROOT/native-stdout" 2> "$TMP_ROOT/title-error"
wait_title
jq -e '.id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'stdout decoy selected another session'
grep -q bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb "$TMP_ROOT/native-stdout" || fail 'native stdout changed'
printf '\r\033[2KWeb UI: http://127.0.0.1:6767/c/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$TMP_ROOT/expected-stderr"
cmp "$TMP_ROOT/expected-stderr" "$TMP_ROOT/title-error" || fail 'fragmented stderr bytes changed'

reset_title
OMNI_HOLD=1 "$OMNI" start codex > "$TMP_ROOT/native-stdout" 2> "$TMP_ROOT/title-error" &
native_pid=$!
wait_title
jq -e --argjson pid "$native_pid" '.pid == $pid' "$OMNI_RESULT" >/dev/null || fail 'launcher stopped execing the native wrapper'
kill -TERM "$native_pid"
rc=0
wait "$native_pid" || rc=$?
native_pid=''
[ "$rc" = 143 ] || fail 'TERM or its exit status was intercepted by title observation'

reset_title
FM_TEST_OMNIGENT_TITLE_WAIT=1 OMNI_RECORD_MODE=missing OMNI_HOLD=1 \
  "$OMNI" start codex > "$TMP_ROOT/native-stdout" 2> "$TMP_ROOT/title-error" &
native_pid=$!
for _ in $(seq 1 80); do
  if grep -q 'timed out waiting' "$TMP_ROOT/title-error"; then break; fi
  sleep 0.1
done
grep -q 'timed out waiting' "$TMP_ROOT/title-error" || fail 'missing record was not bounded while native launch stayed alive'
kill -0 "$native_pid" || fail 'record deadline stopped the native session'
kill -TERM "$native_pid"
wait "$native_pid" || true
native_pid=''
pass 'private stderr observation preserves bytes, foreground exec identity, signals and bounded record waiting'

# Unbound operations select afresh while the retained executable stays present.
readiness="$TMP_ROOT/serve/readiness.json"
cp "$readiness" "$TMP_ROOT/headless.json"
web="$TMP_ROOT/serve/generations/web/runtime/bin/omnigent"
mkdir -p "$(dirname "$web")"
cp "$TMP_ROOT/serve/runtime/bin/omnigent" "$web"
jq --arg executable "$web" '.status="ready" | .reasons=[] | .runtime.executable=$executable' \
  "$readiness" > "$TMP_ROOT/web.json"
for selected in web headless web; do
  cp "$TMP_ROOT/$selected.json" "$readiness"
  expected=$(jq -r .runtime.executable "$readiness")
  for harness in claude codex kiro agy; do
    "$OMNI" check "$harness"
    "$OMNI" run --dry-run "$harness" > "$TMP_ROOT/preview.json"
    jq -e --arg expected "$expected" '.executable == $expected' "$TMP_ROOT/preview.json" >/dev/null || fail 'dry run cached a generation'
  done
  "$OMNI" start codex
  jq -e --arg expected "$expected" '.executable == $expected' "$OMNI_RESULT" >/dev/null || fail 'launch used the wrong generation'
done
pass 'unbound check, dry run, and start select web activation and retained rollback afresh'
for invalid in \
  'del(.runtime.executable)' \
  '.runtime.executable=null' \
  '.runtime.executable="relative/omnigent"' \
  '.runtime.executable="/tmp/omnigent"' \
  '.runtime.executable += "/../omnigent"' \
  '.runtime.executable += "\n"' \
  '.runtime.executable += "-missing"' \
  '.managed_status.status="stopped"' \
  '.managed_service.server_url="http://127.0.0.1:9999"' \
  '.reasons=["serve_runtime_identity_mismatch"]' \
  '.status="failed"'; do
  jq "$invalid" "$TMP_ROOT/web.json" > "$readiness"
  if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail "invalid readiness accepted: $invalid"; fi
done
for malformed in '{bad json' '{} {}' '[]'; do
  printf '%s' "$malformed" > "$readiness"
  if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'malformed readiness accepted'; fi
done
# Oversized output must refuse even when its prefix is a complete valid report.
cat "$TMP_ROOT/web.json" > "$readiness"
head -c 131073 /dev/zero | tr '\000' ' ' >> "$readiness"
if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'oversized readiness accepted'; fi
cp "$TMP_ROOT/web.json" "$readiness"
chmod -x "$web"
if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'nonexecutable selection accepted'; fi
chmod +x "$web"
mv "$web" "$web.saved"
ln -s "$web.saved" "$web"
if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'symlink executable accepted'; fi
rm "$web"
mv "$web.saved" "$web"
cp "$OMNI_STATUS" "$TMP_ROOT/running.json"
jq '.status="stopped"' "$OMNI_STATUS" > "$TMP_ROOT/stopped.json"
cp "$TMP_ROOT/stopped.json" "$OMNI_STATUS"
rm "$OMNI_RESULT"
if "$OMNI" start codex > "$TMP_ROOT/error" 2>&1; then fail 'ready runtime bypassed stopped service'; fi
[ ! -e "$OMNI_RESULT" ] || fail 'stopped service launched selected executable'
cp "$TMP_ROOT/running.json" "$OMNI_STATUS"
cp "$TMP_ROOT/headless.json" "$readiness"
pass 'malformed, unsafe, inconsistent readiness and stopped service refuse'
LC_ALL=C "$OMNI" run codex 'locale probe'
jq -e '.client_encoding == "UTF-8"' "$OMNI_RESULT" >/dev/null \
  || fail 'Omnigent attach must preserve native glyphs under an ASCII supervisor locale'
cat > "$TMP_ROOT/tools/locale" <<'SHIM'
#!/usr/bin/env bash
printf 'C\nPOSIX\n'
SHIM
chmod +x "$TMP_ROOT/tools/locale"
rm "$OMNI_RESULT"
if LC_ALL=C "$OMNI" run codex 'locale probe' > "$TMP_ROOT/error" 2>&1; then
  fail 'launch without an installed UTF-8 locale was accepted'
fi
[ ! -e "$OMNI_RESULT" ] || fail 'missing locale launched Omnigent'
grep -q 'UTF-8 locale' "$TMP_ROOT/error" || fail 'missing locale refusal is not actionable'
rm "$TMP_ROOT/tools/locale"
pass 'Omnigent attach uses UTF-8 or refuses before native launch'
# shellcheck disable=SC2016 # Literal shell syntax must survive the launch unchanged.
env -u FM_ROOT_OVERRIDE FM_HOME="$TMP_ROOT/secondmate" COMPACT_ADVISER_DISABLE=1 FM_OMNIGENT=on \
  "$OMNI" run codex --model chosen-model -c 'model_reasoning_effort="high"' --disable hooks 'literal $HOME; $(false)'
jq -e --arg home "FM_HOME=$TMP_ROOT/secondmate" '
  .config_home != null and
  (.argv | index($home)) != null and
  (.argv | index("COMPACT_ADVISER_DISABLE=1")) != null and
  (.argv | index("FM_OMNIGENT=on")) != null and
  (.argv | index("FM_ROOT_OVERRIDE=")) != null and
  (.argv | index("chosen-model")) != null and
  (.argv | index("model_reasoning_effort=\"high\"")) != null and
  (.argv | index("literal $HOME; $(false)")) != null
' "$OMNI_RESULT" >/dev/null || fail 'launch lost native arguments or owned environment'
pass 'managed executable receives exact arguments and explicit worker environment'

# Git refuses to run when GIT_CONFIG_COUNT names an entry it cannot find, so
# the native environment receives the complete counted set or none of it.
GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=fixture \
  GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/hooks "$OMNI" run codex 'git env'
jq -e '.environment.GIT_CONFIG_COUNT == "2" and
  .environment.GIT_CONFIG_KEY_0 == "credential.helper" and .environment.GIT_CONFIG_VALUE_0 == "fixture" and
  .environment.GIT_CONFIG_KEY_1 == "core.hooksPath" and .environment.GIT_CONFIG_VALUE_1 == "/hooks"' \
  "$OMNI_RESULT" >/dev/null || fail 'counted git configuration was not forwarded completely'
env -u GIT_CONFIG_KEY_1 -u GIT_CONFIG_VALUE_1 \
  GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/hooks "$OMNI" run codex 'git env'
jq -e '.environment | (has("GIT_CONFIG_COUNT") or has("GIT_CONFIG_KEY_0")) | not' "$OMNI_RESULT" >/dev/null \
  || fail 'incomplete git configuration reached the native environment'
env -u GIT_CONFIG_COUNT "$OMNI" run codex 'git env'
jq -e '.environment | has("GIT_CONFIG_COUNT") | not' "$OMNI_RESULT" >/dev/null || fail 'absent git configuration was invented'
pass 'native git configuration is forwarded as a complete counted set or not at all'

# A spawn-supplied binding records the verified session in its own task
# record and labels it; a record that names another generation is untouched.
binding_home="$TMP_ROOT/binding/state"
mkdir -p "$binding_home"
printf 'harness=codex\nomnigent=on\nspawn_gen=s1.1.1\n' > "$binding_home/bound.meta"
printf 'omnigent_session=%s\nomnigent_server=http://127.0.0.1:6767\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$binding_home/expected.meta"
cat "$binding_home/bound.meta" >> "$binding_home/expected.meta"
home_hash=$(printf '%0.s0123456789abcdef' 1 2 3 4)
reset_title
FM_OMNIGENT_RECORD_META="$binding_home/bound.meta" FM_OMNIGENT_RECORD_GEN=s1.1.1 FM_OMNIGENT_HOME_ID="$home_hash" \
  FM_OMNIGENT_TASK=bound FM_HOME="$TMP_ROOT/worker-home" FM_TASK_ID=bound "$OMNI" run codex 'bind' 2> "$TMP_ROOT/title-error"
wait_title
jq -e --arg home "$home_hash" '.labels["firstmate.home"] == $home and .labels["firstmate.task"] == "bound" and
  .labels["omnigent.wrapper"] == "codex-native-ui"' "$TMP_ROOT/serve/title.json" >/dev/null \
  || fail 'launch did not merge Firstmate identity labels'
attach_pid=$(sed -n 's/^omnigent_attach_pid=//p' "$binding_home/bound.meta")
attach_start=$(sed -n 's/^omnigent_attach_start=//p' "$binding_home/bound.meta")
[[ "$attach_pid" =~ ^[0-9]+$ ]] && [ -n "$attach_start" ] || fail 'launch did not bind its attach process identity'
sed '/^omnigent_attach_/d' "$binding_home/bound.meta" > "$binding_home/actual.meta"
cmp "$binding_home/expected.meta" "$binding_home/actual.meta" || fail 'verified session was not recorded exactly once'
printf 'harness=codex\nomnigent=on\nspawn_gen=s2.2.2\n' > "$binding_home/newer.meta"
cp "$binding_home/newer.meta" "$binding_home/newer.expected"
reset_title
FM_OMNIGENT_RECORD_META="$binding_home/newer.meta" FM_OMNIGENT_RECORD_GEN=s1.1.1 FM_OMNIGENT_HOME_ID="$home_hash" \
  FM_OMNIGENT_TASK=newer FM_HOME="$TMP_ROOT/worker-home" FM_TASK_ID=newer "$OMNI" run codex 'stale' 2> "$TMP_ROOT/title-error"
for _ in $(seq 1 80); do grep -q 'no longer names this launch' "$TMP_ROOT/title-error" && break; sleep 0.1; done
cmp "$binding_home/newer.expected" "$binding_home/newer.meta" || fail 'superseded launch overwrote a newer task record'
grep -q 'no longer names this launch' "$TMP_ROOT/title-error" || fail 'superseded launch did not report its skipped record'
reset_title
OMNI_TITLE_MODE=drop-labels FM_OMNIGENT_HOME_ID="$home_hash" FM_OMNIGENT_TASK=bound \
  FM_HOME="$TMP_ROOT/worker-home" FM_TASK_ID=bound "$OMNI" run codex 'labels' 2> "$TMP_ROOT/title-error"
for _ in $(seq 1 80); do grep -q 'Firstmate labels' "$TMP_ROOT/title-error" && break; sleep 0.1; done
grep -q 'did not confirm the Firstmate labels' "$TMP_ROOT/title-error" || fail 'unconfirmed labels were not reported'
pass 'launch records its verified session only in its own generation and confirms merged identity labels'

# Archive targets exactly the recorded session, never its worktree, and a
# failure only warns. Records without a binding send nothing.
rm -f "$TMP_ROOT/serve/archived.jsonl" "$TMP_ROOT/serve/requests.jsonl"
"$OMNI" archive --dry-run "$binding_home/bound.meta" > "$TMP_ROOT/out"
grep -qx 'would archive Omnigent session http://127.0.0.1:6767/v1/sessions/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$TMP_ROOT/out" || fail 'archive preview omitted its target'
[ ! -e "$TMP_ROOT/serve/requests.jsonl" ] || fail 'archive preview contacted the service'
"$OMNI" archive "$binding_home/bound.meta" > "$TMP_ROOT/out"
jq -se 'length == 1 and .[0].id == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .[0].body == {archived:true}' \
  "$TMP_ROOT/serve/archived.jsonl" >/dev/null || fail 'archive did not PATCH exactly archived=true for the recorded session'
jq -se 'length == 1 and .[0].method == "PATCH" and
  .[0].url == "http://127.0.0.1:6767/v1/sessions/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' \
  "$TMP_ROOT/serve/requests.jsonl" >/dev/null || fail 'archive sent requests beyond its one PATCH'
rm -f "$TMP_ROOT/serve/requests.jsonl"
"$OMNI" archive "$binding_home/newer.meta" > "$TMP_ROOT/out"
[ ! -s "$TMP_ROOT/out" ] && [ ! -e "$TMP_ROOT/serve/requests.jsonl" ] || fail 'archive without a recorded session contacted the service'
rc=0
OMNI_ARCHIVE_MODE=http-error "$OMNI" archive "$binding_home/bound.meta" > "$TMP_ROOT/out" 2> "$TMP_ROOT/error" || rc=$?
[ "$rc" = 1 ] || fail 'failed archive did not exit 1'
grep -q 'warning: Omnigent archive' "$TMP_ROOT/error" || fail 'failed archive did not warn'
printf 'omnigent_session=../other\nomnigent_server=http://127.0.0.1:6767\n' > "$binding_home/forged.meta"
rm -f "$TMP_ROOT/serve/requests.jsonl"
if "$OMNI" archive "$binding_home/forged.meta" > "$TMP_ROOT/out" 2>&1; then fail 'malformed recorded session was archived'; fi
[ ! -e "$TMP_ROOT/serve/requests.jsonl" ] || fail 'malformed recorded session reached the service'
pass 'archive PATCHes only the recorded session and reports failure without blocking'

# A spawn-bound launch whose identity GET never answers keeps its own Web UI
# session for cleanup and reports the unnamed session in the task status log.
unnamed_launch() { # <task> <title mode>
  printf 'harness=codex\nomnigent=on\nspawn_gen=s3.3.3\n' > "$binding_home/$1.meta"
  rm -f "$binding_home/$1.status"
  reset_title
  FM_TEST_OMNIGENT_NAMING_BUDGET=6 OMNI_TITLE_MODE=$2 FM_OMNIGENT_RECORD_META="$binding_home/$1.meta" \
    FM_OMNIGENT_RECORD_GEN=s3.3.3 FM_OMNIGENT_HOME_ID="$home_hash" FM_OMNIGENT_TASK="$1" \
    FM_HOME="$TMP_ROOT/worker-home" FM_TASK_ID="$1" "$OMNI" run codex 'unnamed' 2> "$TMP_ROOT/title-error"
  for _ in $(seq 1 100); do [ ! -s "$binding_home/$1.status" ] || break; sleep 0.1; done
  grep -Eq '^omnigent-unnamed \[at=[0-9]+\]: Omnigent session a{32} is unnamed: ' "$binding_home/$1.status" \
    || fail "$2 naming failure was not reported in the task status log"
}
unnamed_launch unnamed http-error
grep -qx "omnigent_unnamed=$(printf 'a%.0s' $(seq 1 32)) http://127.0.0.1:6767 codex-native-ui [0-9]* -" "$binding_home/unnamed.meta" \
  || fail 'unanswered identity GET did not keep the launch session for cleanup'
[ -z "$(sed -n 's/^omnigent_session=//p' "$binding_home/unnamed.meta")" ] || fail 'unverified session became the recorded binding'
grep -q 'cleanup verifies and archives it' "$binding_home/unnamed.status" || fail 'status omitted the cleanup fallback'
unnamed_launch refuted wrong-harness
! grep -q '^omnigent_unnamed=' "$binding_home/refuted.meta" || fail 'refuted session was kept for cleanup'
cp "$binding_home/unnamed.meta" "$binding_home/unnamed.kept"

"$OMNI" archive --dry-run "$binding_home/unnamed.meta" > "$TMP_ROOT/out"
grep -qx "would verify and archive unnamed Omnigent session http://127.0.0.1:6767/v1/sessions/$(printf 'a%.0s' $(seq 1 32))" "$TMP_ROOT/out" \
  || fail 'unnamed archive preview omitted its target'
rm -f "$TMP_ROOT/serve/archived.jsonl" "$TMP_ROOT/serve/requests.jsonl"
rc=0
FM_TEST_OMNIGENT_UNNAMED_POLL=0 "$OMNI" archive "$binding_home/unnamed.meta" > "$TMP_ROOT/out" 2> "$TMP_ROOT/error" || rc=$?
{ [ "$rc" = 1 ] && grep -q 'not proven to be this stopped launch' "$TMP_ROOT/error"; } || fail 'unnamed session with an online runner was not refused'
[ ! -e "$TMP_ROOT/serve/archived.jsonl" ] || fail 'unnamed session with an online runner was archived'
jq -se 'length == 6 and all(.[]; .method == "GET")' "$TMP_ROOT/serve/requests.jsonl" >/dev/null \
  || fail 'online-runner wait was not bounded to six reads'
cp "$binding_home/unnamed.kept" "$binding_home/unnamed.meta"
rm -f "$TMP_ROOT/serve/archived.jsonl"
OMNI_SESSION_STATE=runner-gone "$OMNI" archive "$binding_home/unnamed.meta" > "$TMP_ROOT/out"
jq -se --arg id "$(printf 'a%.0s' $(seq 1 32))" 'length == 1 and .[0].id == $id and .[0].body == {archived:true}' \
  "$TMP_ROOT/serve/archived.jsonl" >/dev/null || fail 'verified stopped unnamed session was not archived'
cp "$binding_home/unnamed.kept" "$binding_home/unnamed.meta"
cp "$OMNI_RESULT" "$TMP_ROOT/result.kept"
printf '{"argv":["claude"]}\n' > "$OMNI_RESULT"
rm -f "$TMP_ROOT/serve/archived.jsonl"
rc=0
OMNI_SESSION_STATE=runner-gone "$OMNI" archive "$binding_home/unnamed.meta" > "$TMP_ROOT/out" 2> "$TMP_ROOT/error" || rc=$?
{ [ "$rc" = 1 ] && [ ! -e "$TMP_ROOT/serve/archived.jsonl" ]; } || fail 'unnamed session from another wrapper was archived'
mv "$TMP_ROOT/result.kept" "$OMNI_RESULT"
sed 's/ codex-native-ui / codex-native-ui extra /' "$binding_home/unnamed.kept" > "$binding_home/unnamed.meta"
if "$OMNI" archive "$binding_home/unnamed.meta" > "$TMP_ROOT/out" 2>&1; then fail 'malformed unnamed session was accepted'; fi
pass 'an unanswered naming call keeps its own session, and cleanup archives it only once proven stopped'

if OMNI_HEALTH=down "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'unreachable server accepted'; fi
printf '{"status":"stopped","reason":"not_started"}\n' > "$OMNI_STATUS"
if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'stopped server accepted'; fi
grep -q 'not_started' "$TMP_ROOT/error" || fail 'refusal omitted concrete service reason'
printf '{bad json' > "$OMNI_STATUS"
if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail 'malformed service response accepted'; fi
if "$OMNI" check pi > "$TMP_ROOT/error" 2>&1; then fail 'unverified wrapped harness accepted'; fi
pass 'missing, unreachable, malformed service and unverified harness refuse'
fi

. "$ROOT/tests/fixtures.sh"
spawn_home="$TMP_ROOT/spawn-home"
spawn_project="$TMP_ROOT/project"
spawn_wt="$TMP_ROOT/worktree"
spawn_tools=$(fm_test_make_spawn_fakebin "$TMP_ROOT/spawn-tools")
fm_test_spawn_home "$spawn_home" codex
fm_git_worktree "$spawn_project" "$spawn_wt" omni-fixture
if [ "${1:-}" != --claude-accounts ]; then
fm_test_spawn_brief "$spawn_home" omni-test
printf '{"status":"stopped","reason":"not_started"}\n' > "$OMNI_STATUS"
if FM_OMNIGENT=on FM_FAKE_LAUNCH_LOG="$TMP_ROOT/launch.log" \
  fm_test_run_spawn "$spawn_home" "$spawn_wt" "$spawn_tools" omni-test "$spawn_project" --mode no-mistakes --yolo off > "$TMP_ROOT/error" 2>&1; then
  fail 'spawn proceeded with a stopped Omnigent server'
fi
[ ! -e "$spawn_home/state/omni-test.meta" ] || fail 'refused spawn published task metadata'
grep -q not_started "$TMP_ROOT/error" || fail 'spawn did not report service refusal'
pass 'spawn refuses before endpoint publication when tracing is unavailable'
fi

# Execute the launch the pane received, using the service double to observe
# the native argv and environment beyond the daemon boundary.
fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
launch_log="$TMP_ROOT/launch.log"
pane_log="$TMP_ROOT/pane.log"
spawn() {
  : > "$launch_log"; : > "$pane_log"
  FM_FAKE_LAUNCH_LOG="$launch_log" FM_FAKE_PANE_LOG="$pane_log" \
    fm_test_run_spawn "$spawn_home" "$spawn_wt" "$spawn_tools" "$@"
}
execute_launch() {
  local launch preamble
  launch=$(cat "$launch_log")
  preamble=$(grep '^export ' "$pane_log" || true)
  env -i HOME="$TMP_ROOT/home" PATH="$spawn_tools:$PATH" TERM=xterm OMNI_ACK_LAUNCH="${OMNI_ACK_LAUNCH:-}" /bin/sh -c "$preamble
$launch"
}
if [ "${1:-}" != --claude-accounts ]; then
for kind in ship scout; do
  id="omni-$kind"
  fm_test_spawn_brief "$spawn_home" "$id"
  args=(--mode no-mistakes --yolo off)
  [ "$kind" != scout ] || args=(--scout)
  FM_OMNIGENT=on spawn "$id" "$spawn_project" "${args[@]}" --harness codex --model gpt-5.4 --effort high > "$TMP_ROOT/output" 2>&1 || fail "wrapped $kind spawn: $(cat "$TMP_ROOT/output")"
  grep -q "^launch-pending $id " "$TMP_ROOT/output" || fail "$kind submission claimed a started worker"
  "$OMNI" launch-status "$spawn_home/state/$id.meta" > "$TMP_ROOT/readiness.json"
  jq -e '.outcome == "launch-pending"' "$TMP_ROOT/readiness.json" >/dev/null || fail "$kind submission lost pending readiness"
  : > "$TMP_ROOT/serve/agent-kit.log"
  : > "$TMP_ROOT/serve/runtime/bin/help.log"
  OMNI_ACK_LAUNCH=1 execute_launch
  [ ! -s "$TMP_ROOT/serve/agent-kit.log" ] || fail "$kind pane repeated status/readiness"
  [ ! -s "$TMP_ROOT/serve/runtime/bin/help.log" ] || fail "$kind pane repeated capability probing"
  wait_title
  jq -e --arg expected "spawn-home · $id" '.title == $expected' "$TMP_ROOT/serve/title.json" >/dev/null || fail "$kind title lost dispatched home/task"
  jq -e '.argv[0] == "codex" and (.argv | index("gpt-5.4")) != null and
    (.argv | index("model_reasoning_effort=\"high\"")) != null and
    (.argv | any(.[]; startswith("notify="))) and
    .environment.FM_OMNIGENT == "on" and .environment.COMPACT_ADVISER_DISABLE == "1"' "$OMNI_RESULT" >/dev/null || fail "$kind lost dispatch, turn-end notification, or session propagation"
  grep -qx 'omnigent=on' "$spawn_home/state/$id.meta" || fail "$kind metadata lost wrapping"
  grep -qx 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$spawn_home/state/$id.meta" || fail "$kind did not record its session"
  "$OMNI" launch-status "$spawn_home/state/$id.meta" > "$TMP_ROOT/readiness.json"
  jq -e '.outcome == "started"' "$TMP_ROOT/readiness.json" >/dev/null || fail "$kind delivered receipt did not confirm start"
  expected_home=$(printf '%s' "$(cd "$spawn_home" && pwd -P)" | shasum -a 256 | awk '{print $1}')
  jq -e --arg home "$expected_home" --arg task "$id" '.labels["firstmate.home"] == $home and .labels["firstmate.task"] == $task' \
    "$TMP_ROOT/serve/title.json" >/dev/null || fail "$kind session lacks its home and task labels"
done
pass 'ship and scout pane launches preserve dispatch, notify, and explicit session environment, and record their labelled session'

printf 'on\n' > "$spawn_home/config/omnigent"
sm="$TMP_ROOT/secondmate"
mkdir -p "$sm/bin" "$sm/data"
printf '# Firstmate\n' > "$sm/AGENTS.md"
printf 'omni-sm\n' > "$sm/.fm-secondmate-home"
printf 'Test charter\n' > "$sm/data/charter.md"
printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$sm/.gitignore"
git -C "$sm" init -q -b main
FM_OMNIGENT=on spawn omni-sm "$sm" --secondmate > "$TMP_ROOT/output" 2>&1 || fail "secondmate spawn: $(cat "$TMP_ROOT/output")"
: > "$TMP_ROOT/serve/agent-kit.log"
OMNI_ACK_LAUNCH=1 execute_launch
[ "$(wc -l < "$TMP_ROOT/serve/agent-kit.log" | tr -d ' ')" = 2 ] || fail 'secondmate pane skipped its independent preflight'
wait_title
jq -e '.title == "secondmate · firstmate"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'spawned secondmate title lost its isolated primary identity'
"$OMNI" launch-status "$spawn_home/state/omni-sm.meta" | jq -e '.outcome == "started"' >/dev/null \
  || fail 'secondmate charter copy lost the launch receipt'
jq -e --arg home "$sm" '.environment.FM_HOME == $home and .environment.FM_OMNIGENT == "on" and
  .environment.FM_ROOT_OVERRIDE == "" and (.argv | index("hooks")) == null' "$OMNI_RESULT" >/dev/null || fail 'secondmate lost its home, inherited mode, or primary hooks'
# This is the mode the child spawn resolves, with no native marker or parent env.
[ "$(cat "$sm/config/omnigent")" = on ] || fail 'home policy was not inherited'
child_mode=$(jq -r .environment.FM_OMNIGENT "$OMNI_RESULT")
[ "$(env -u OMNIGENT FM_OMNIGENT="$child_mode" "$OMNI" mode "$sm/config")" = on ] || fail 'secondmate cannot propagate to its own workers'
pass 'local secondmate receives its isolated home and passes mode to its own workers'

printf 'auto\n' > "$spawn_home/config/omnigent"
printf '{"status":"stopped","reason":"not_started"}\n' > "$OMNI_STATUS"
fm_test_spawn_brief "$spawn_home" omni-native
spawn omni-native "$spawn_project" --mode no-mistakes --yolo off > "$TMP_ROOT/output" 2>&1 || fail 'ordinary native launch refused with stopped serve'
cat > "$spawn_tools/codex" <<'PROBE'
#!/bin/sh
printf 'native-codex\n'
PROBE
chmod +x "$spawn_tools/codex"
[ "$(execute_launch)" = native-codex ] || fail 'ordinary native launch did not execute the original harness'
pass 'ordinary sessions preserve direct launch while serve is unavailable'
fi

# Restrictions must refuse before launching and must not weaken either policy.
printf 'on\n' > "$spawn_home/config/omnigent"
fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
: > "$spawn_home/config/launch-env-allowlist"
fm_test_spawn_brief "$spawn_home" omni-restricted
if spawn omni-restricted "$spawn_project" --mode no-mistakes --yolo off > "$TMP_ROOT/error" 2>&1; then fail 'environment clearing contract was silently weakened'; fi
grep -q 'cannot enforce config/launch-env-allowlist' "$TMP_ROOT/error" || fail 'allowlist refusal omitted requirement'
rm "$spawn_home/config/launch-env-allowlist"
printf 'personal\n' > "$spawn_home/config/claude-account"
if spawn omni-restricted "$spawn_project" --mode no-mistakes --yolo off --harness claude > "$TMP_ROOT/error" 2>&1; then fail 'account removal contract was silently weakened'; fi
grep -q 'cannot enforce config/claude-account' "$TMP_ROOT/error" || fail 'account refusal omitted requirement'
[ "$(cat "$spawn_home/config/claude-account")" = personal ] || fail 'spawn altered the account pin'
pass 'wrapped launches refuse guarantees the additive daemon environment cannot enforce'

# An active Omnigent upgrade window defers a wrapped launch with 75 before any
# record exists; the same spawn proceeds once the window has expired.
window_obs="$TMP_ROOT/upgrade-observation"
mkdir -p "$window_obs/serve"
write_upgrade_window() { # <expires-offset>
  jq -n --argjson exp "$(( $(date +%s) + $1 ))" \
    '{schema_version:"1", job:"job-w", phase:"pausing", outcome:null, expires_at:$exp, interrupted_sessions:[]}' \
    > "$window_obs/serve/upgrade-window.json"
}
write_upgrade_window 600
fm_test_spawn_brief "$spawn_home" omni-window
window_rc=0
AGENT_KIT_OBSERVATION_DIR="$window_obs" spawn omni-window "$spawn_project" --mode no-mistakes --yolo off > "$TMP_ROOT/error" 2>&1 || window_rc=$?
[ "$window_rc" = 75 ] || fail "spawn during an upgrade window exited $window_rc: $(cat "$TMP_ROOT/error")"
grep -q '^deferred: an Omnigent upgrade (job job-w' "$TMP_ROOT/error" || fail 'upgrade deferral was not explained'
[ ! -e "$spawn_home/state/omni-window.meta" ] || fail 'deferred spawn published task metadata'
[ ! -s "$launch_log" ] || fail 'deferred spawn launched a pane'
[ "$(cat "$spawn_home/state/.upgrade-window-deferred")" = job-w ] || fail 'deferred spawn did not record the job'
write_upgrade_window -1
AGENT_KIT_OBSERVATION_DIR="$window_obs" spawn omni-window "$spawn_project" --mode no-mistakes --yolo off > "$TMP_ROOT/output" 2>&1 \
  || fail "spawn after the window expired: $(cat "$TMP_ROOT/output")"
grep -qx 'omnigent=on' "$spawn_home/state/omni-window.meta" || fail 'post-window spawn was not wrapped'
pass 'an active Omnigent upgrade window defers a wrapped spawn before any record, and expiry admits it'

rm "$spawn_home/config/claude-account"
spawn_project="$spawn_home/user-home/workspace/guidex/app"
spawn_wt="$TMP_ROOT/guidex-worktree"
fm_git_worktree "$spawn_project" "$spawn_wt" guidex-fixture
mkdir -p "$spawn_home/projects" "$spawn_home/user-home/.claude_b"
ln -s "$spawn_project" "$spawn_home/projects/guidex_app"
cat > "$spawn_tools/claude" <<SH
#!/usr/bin/env bash
set -euo pipefail
if [ "\$*" = 'auth status' ]; then
  printf '%s|%s|%s\n' "\${CLAUDE_CONFIG_DIR-unset}" "\${USER-missing}" "\${LOGNAME-missing}" >> '$TMP_ROOT/claude-auth'
  [ ! -e '$TMP_ROOT/claude-signed-out' ]
else
  printf 'Claude Code fixture\n'
fi
SH
chmod +x "$spawn_tools/claude"
personal_project="$TMP_ROOT/personal-project"
fm_git_worktree "$personal_project" "$TMP_ROOT/personal-worktree" personal-fixture
for lane in guidex home; do
  if [ "$lane" = guidex ]; then
    project=projects/guidex_app
    spawn_wt="$TMP_ROOT/guidex-worktree"
    expected_root="$spawn_home/user-home/.claude_b"
  else
    project=$personal_project
    spawn_wt="$TMP_ROOT/personal-worktree"
    expected_root=''
  fi
  for kind in ship scout; do
    id="omni-$lane-$kind"
    fm_test_spawn_brief "$spawn_home" "$id"
    args=(--mode no-mistakes --yolo off)
    [ "$kind" != scout ] || args=(--scout)
    : > "$TMP_ROOT/serve/agent-kit.log"
    USER=fixture-user LOGNAME=fixture-user spawn "$id" "$project" "${args[@]}" --harness claude --model sonnet > "$TMP_ROOT/error" 2>&1 || fail "automatic Omnigent $lane $kind refused: $(cat "$TMP_ROOT/error")"
    [ "$(grep -cx 'observe serve status --json' "$TMP_ROOT/serve/agent-kit.log")" = 1 ] \
      || fail "$lane $kind spawn did not run exactly one spawn-side preflight"
    OMNI_ACK_LAUNCH=1 execute_launch
    wait_title
    "$OMNI" launch-status "$spawn_home/state/$id.meta" | jq -e '.outcome == "started"' >/dev/null \
      || fail "Claude $lane $kind record-backed brief lost the launch receipt"
    if [ -n "$expected_root" ]; then
      jq -e --arg root "$expected_root" '.environment.CLAUDE_CONFIG_DIR == $root' "$OMNI_RESULT" >/dev/null || fail "$lane $kind lost the exact selected account at the daemon boundary"
    else
      jq -e '.environment | has("CLAUDE_CONFIG_DIR") | not' "$OMNI_RESULT" >/dev/null || fail "$lane $kind forwarded a personal account selector"
    fi
  done
done
jq -n --arg root "$spawn_home/user-home/.claude_b" \
  '{providers:{"claude-work":{kind:"subscription",cli:"claude",config_dir:$root}}}' \
  > "$TMP_ROOT/serve/config/config.yaml"
printf '%s\nordinary\n' "$spawn_home/user-home/.claude_b" > "$spawn_home/config/claude-accounts"
for kind in ship scout; do
  for entry in "$spawn_home/user-home/.claude_b" ordinary; do
    id="omni-declared-$kind-${entry##*/}"
    fm_test_spawn_brief "$spawn_home" "$id"
    args=(--mode no-mistakes --yolo off)
    [ "$kind" != scout ] || args=(--scout)
    FM_TEST_CLAUDE_CONFIG_DIR=/ambient/account spawn "$id" "$personal_project" "${args[@]}" \
      --harness claude --account "$entry" > "$TMP_ROOT/error" 2>&1 \
      || fail "declared Omnigent $kind refused: $(cat "$TMP_ROOT/error")"
    meta="$spawn_home/state/$id.meta"
    generation=$(sed -n 's/^spawn_gen=//p' "$meta")
    handoff="$spawn_home/state/.$id.omnigent-preflight.$generation.json"
    expected_root=$entry
    [ "$entry" != ordinary ] || expected_root=''
    jq -e --arg root "$expected_root" '.selector == $root and .capabilities.claude_account_enforcement' "$handoff" >/dev/null \
      || fail "declared $kind preflight handoff lost selected account $entry"
    if CLAUDE_CONFIG_DIR=/different/account FM_OMNIGENT_PREFLIGHT="$handoff" \
      FM_OMNIGENT_RECORD_GEN="$generation" FM_OMNIGENT_RECORD_META="$meta" \
      "$OMNI" run --dry-run claude > "$TMP_ROOT/error" 2>&1; then
      fail 'declared account handoff accepted a different launch selector'
    fi
    grep -q 'invalid preflight handoff' "$TMP_ROOT/error" || fail 'selector mismatch refused for the wrong reason'
    execute_launch
    wait_title
    if [ "$entry" = ordinary ]; then
      jq -e '(.argv | index("--account") | not) and (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
        || fail 'ordinary declared account retained an ambient selector'
    else
      jq -e '(.argv | index("--account")) as $at | $at != null and .argv[$at + 1] == "work" and
        (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
        || fail 'declared account did not reach the native wrapper as --account work'
    fi
    grep -qx 'omnigent_session=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$meta" || fail 'declared account launch did not record a session'
  done
done
for invalid in undeclared missing signed-out; do
  entry="$TMP_ROOT/$invalid-account"
  case "$invalid" in
    missing) printf '%s\n' "$entry" >> "$spawn_home/config/claude-accounts" ;;
    signed-out)
      mkdir -p "$entry"
      printf '%s\n' "$entry" >> "$spawn_home/config/claude-accounts"
      touch "$TMP_ROOT/claude-signed-out" ;;
  esac
  id="omni-declared-$invalid"
  fm_test_spawn_brief "$spawn_home" "$id"
  if spawn "$id" "$personal_project" --mode no-mistakes --yolo off --harness claude --account "$entry" > "$TMP_ROOT/error" 2>&1; then
    fail "$invalid declared account accepted"
  fi
  [ ! -e "$spawn_home/state/$id.meta" ] || fail "$invalid account published metadata"
  [ ! -s "$launch_log" ] || fail "$invalid account launched a pane"
done
rm "$TMP_ROOT/claude-signed-out"
pass 'declared Claude accounts bind ship and scout handoffs to the exact launch selector and refuse invalid entries'

# A Claude secondmate in that home launches on its own per-secondmate pin,
# which is also the fresh launch automatic recovery performs. `ordinary`
# needs no selector; a pinned folder reaches the daemon as its configured
# account. No pin, and a folder pin on a daemon without exact account
# enforcement, refuse before any record exists.
printf 'ordinary\n%s\n' "$spawn_home/user-home/.claude_b" > "$spawn_home/config/claude-accounts"
for pin in none ordinary declared unenforced; do
  id="omni-sm-$pin"
  sm="$TMP_ROOT/secondmate-$pin"
  mkdir -p "$sm/bin" "$sm/data"
  printf '# Firstmate\n' > "$sm/AGENTS.md"
  printf '%s\n' "$id" > "$sm/.fm-secondmate-home"
  printf 'Test charter\n' > "$sm/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$sm/.gitignore"
  git -C "$sm" init -q -b main
  mate_pin="$spawn_home/config/secondmate-accounts/$id/claude-account"
  mkdir -p "${mate_pin%/*}"
  case "$pin" in
    none) rmdir "${mate_pin%/*}" ;;
    ordinary) printf 'ordinary\n' > "$mate_pin" ;;
    *) printf '%s\n' "$spawn_home/user-home/.claude_b" > "$mate_pin" ;;
  esac
  rm -f "$spawn_home/state/.omnigent-capabilities-claude.json"
  help=$'  --env KEY=VALUE\nCapabilities:\n  claude-account-enforcement --env CLAUDE_CONFIG_DIR=<dir> selects the'
  [ "$pin" != unenforced ] || help='  --env KEY=VALUE'
  if [ "$pin" = none ] || [ "$pin" = unenforced ]; then
    if OMNI_HELP=$help FM_OMNIGENT=on spawn "$id" "$sm" --secondmate --harness claude > "$TMP_ROOT/error" 2>&1; then
      fail "$pin secondmate account accepted"
    fi
    needle="secondmate $id needs its own pin in config/secondmate-accounts/$id/claude-account"
    [ "$pin" = none ] || needle='lacks verified exact Claude account enforcement'
    grep -qF "$needle" "$TMP_ROOT/error" || fail "$pin secondmate refusal omitted its reason: $(cat "$TMP_ROOT/error")"
    [ ! -e "$spawn_home/state/$id.meta" ] || fail "$pin secondmate refusal published metadata"
    [ ! -s "$launch_log" ] || fail "$pin secondmate refusal launched a pane"
    continue
  fi
  OMNI_HELP=$help FM_OMNIGENT=on spawn "$id" "$sm" --secondmate --harness claude > "$TMP_ROOT/error" 2>&1 \
    || fail "$pin Omnigent secondmate refused: $(cat "$TMP_ROOT/error")"
  grep -qx "account=$(cat "$mate_pin")" "$spawn_home/state/$id.meta" || fail "$pin secondmate record lost its pin"
  OMNI_HELP=$help execute_launch
  wait_title
  if [ "$pin" = ordinary ]; then
    jq -e '(.argv | index("--account") | not) and (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
      || fail 'ordinary secondmate pin retained an account selector'
  else
    jq -e '(.argv | index("--account")) as $at | $at != null and .argv[$at + 1] == "work" and
      (.environment | has("CLAUDE_CONFIG_DIR") | not)' "$OMNI_RESULT" >/dev/null \
      || fail 'declared secondmate pin did not reach the native wrapper as --account work'
  fi
done
rm -f "$spawn_home/state/.omnigent-capabilities-claude.json"
rm -r "$spawn_home/config/secondmate-accounts"
rm "$spawn_home/config/claude-accounts" "$TMP_ROOT/serve/config/config.yaml"
pass 'a Claude secondmate under Omnigent launches on its own ordinary or enforced pin and refuses a missing pin or unenforced folder'
jq 'del(.omnigent)' "$OMNI_STATUS" > "$TMP_ROOT/legacy-status.json"
cp "$OMNI_STATUS" "$TMP_ROOT/current-status.json"
cp "$TMP_ROOT/legacy-status.json" "$OMNI_STATUS"
fm_test_spawn_brief "$spawn_home" omni-legacy-guidex
spawn_wt="$TMP_ROOT/guidex-worktree"
if spawn omni-legacy-guidex projects/guidex_app --mode no-mistakes --yolo off --harness claude --model sonnet > "$TMP_ROOT/error" 2>&1; then fail 'legacy daemon spawn accepted GuideX'; fi
[ ! -e "$spawn_home/state/omni-legacy-guidex.meta" ] || fail 'legacy refusal published metadata'
cp "$TMP_ROOT/current-status.json" "$OMNI_STATUS"
cat > "$spawn_tools/quota-axi" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
weekly=80 all=50
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then weekly=20 all=70; fi
jq -n --argjson weekly "$weekly" --argjson all "$all" '{schemaVersion:5,providers:[{provider:"claude",state:{status:"fresh"},windows:[{id:"model:fable",kind:"model",windowSeconds:604800,percentRemaining:$weekly}],quotaSemantics:{status:"known",effectiveAvailability:[{scope:"all_models",status:"known",effectivePercentRemaining:$all,runway:{status:"through_reset"}},{scope:"model:fable",status:"known",effectivePercentRemaining:$weekly,runway:{status:"through_reset"}}]}}]}'
SH
chmod +x "$spawn_tools/quota-axi"
fm_test_spawn_brief "$spawn_home" omni-floor
spawn omni-floor projects/guidex_app --mode no-mistakes --yolo off --harness claude --model fable --claude-floor '{"scope":"all_models","min_percent":60}' > "$TMP_ROOT/error" 2>&1 || fail "floor spawn refused: $(cat "$TMP_ROOT/error")"
execute_launch
wait_title
jq -e --arg root "$spawn_home/user-home/.claude_b" '.environment.CLAUDE_CONFIG_DIR == $root' "$OMNI_RESULT" >/dev/null || fail 'spawn spent personal allowance below its selected reserve'
sed -n 's/^claude_floor=//p' "$spawn_home/state/omni-floor.meta" | jq -e '. == [{scope:"all_models",min_percent:60}]' >/dev/null || fail 'spawn did not persist the selected floor'
grep -q "^$spawn_home/user-home/.claude_b|fixture-user|fixture-user$" "$TMP_ROOT/claude-auth" || fail 'GuideX sign-in check lost the selector or login environment'
touch "$TMP_ROOT/claude-signed-out"
fm_test_spawn_brief "$spawn_home" omni-signed-out
spawn_wt="$TMP_ROOT/guidex-worktree"
if spawn omni-signed-out projects/guidex_app --mode no-mistakes --yolo off --harness claude --model sonnet > "$TMP_ROOT/error" 2>&1; then fail 'signed-out automatic account accepted'; fi
[ ! -e "$spawn_home/state/omni-signed-out.meta" ] || fail 'signed-out account published metadata'
pass 'Omnigent ships and scouts forward exact automatic accounts and refuse signed-out logins before mutation'

CLAUDE_CONFIG_DIR="$TMP_ROOT/profile-link/" "$OMNI" run claude --model sonnet
jq -e --arg root "$TMP_ROOT/profile-link/" '.environment.CLAUDE_CONFIG_DIR == $root' "$OMNI_RESULT" >/dev/null || fail 'Omnigent rewrote an explicit selector'
pass 'Omnigent preserves the exact explicit Claude selector'
if [ "${1:-}" = --claude-accounts ]; then
  exit 0
fi

# Validate data from the service rather than evaluating it as shell syntax.
for invalid in \
  '.server_url="https://external.example"' \
  '.client_environment={}' \
  '.client_environment.PATH="/tmp/override"' \
  '.client_environment.OTEL_BAD="line\nbreak"' \
  '.state_file="relative/serve.json"'; do
  fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
  jq "$invalid" "$OMNI_STATUS" > "$TMP_ROOT/invalid.json"
  mv "$TMP_ROOT/invalid.json" "$OMNI_STATUS"
  if "$OMNI" check codex > "$TMP_ROOT/error" 2>&1; then fail "invalid status accepted: $invalid"; fi
done
pass 'service coordinates and client environment are validated as data'
fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
"$OMNI" run claude --model claude-opus-4-6 --effort high --settings '{"hooks":{}}' 'initial prompt'
jq -e '(.argv | index("--use-native-config")) != null and (.argv | index("{\"hooks\":{}}")) != null and (.argv | index("initial prompt")) != null' "$OMNI_RESULT" >/dev/null || fail 'Claude native config or hooks changed'
"$OMNI" run kiro chat --agent-engine v3 --model claude-opus-4-6 --effort high --trust-all-tools 'initial prompt'
jq -e '(.argv | index("chat")) == null and (.argv | index("--agent-engine")) != null and (.argv | index("v3")) != null and (.argv | index("--trust-all-tools")) != null' "$OMNI_RESULT" >/dev/null || fail 'Kiro wrapper duplicated chat or dropped native flags'
"$OMNI" run agy --prompt-interactive 'initial prompt' --model gemini-2.5-pro --dangerously-skip-permissions
jq -e '(.argv | index("--prompt-interactive")) != null and (.argv | index("gemini-2.5-pro")) < (.argv | index("--"))' "$OMNI_RESULT" >/dev/null || fail 'Antigravity native arguments changed'
rm "$OMNI_RESULT"
"$OMNI" start --dry-run codex > "$TMP_ROOT/preview.json"
[ ! -e "$OMNI_RESULT" ] || fail 'dry run started a session'
jq -e '.harness == "codex" and .server_url == "http://127.0.0.1:6767"' "$TMP_ROOT/preview.json" >/dev/null || fail 'dry run omitted the resolved service'
"$OMNI" start codex
jq -e '.argv[-1] == "--" and .environment.FM_OMNIGENT == "on"' "$OMNI_RESULT" >/dev/null || fail 'primary start did not carry native mode or added an empty argument'
pass 'native wrapper argument contracts and primary start preserve exact boundaries'

for harness in claude codex; do
  for backend in herdr unset empty; do
    backend_env=("FM_BACKEND=$backend")
    expected_backend=$backend
    if [ "$backend" = unset ]; then backend_env=(-u FM_BACKEND); expected_backend=tmux; fi
    if [ "$backend" = empty ]; then backend_env=('FM_BACKEND='); expected_backend=tmux; fi
    env "${backend_env[@]}" FM_HOME="$TMP_ROOT/home" "$OMNI" start "$harness"
    python3 - "$OMNI_RESULT" "$ROOT/bin/fm-backend.sh" "$expected_backend" <<'PY'
from __future__ import annotations

import json
import os
import subprocess
import sys

with open(sys.argv[1], encoding="utf-8") as result:
    native = json.load(result)["environment"]
expected = sys.argv[3]
assert native["FM_BACKEND"] == ("" if expected == "tmux" else expected), native
daemon = {"PATH": os.environ["PATH"], "HOME": os.environ["HOME"],
          "FM_BACKEND": "orca", "TMUX": "/fixture/omnigent-tmux,1,0"}
daemon.update(native)
selected = subprocess.check_output(
    ["bash", "-c", '. "$1"; fm_backend_name', "_", sys.argv[2]],
    env=daemon, text=True).strip()
assert selected == expected, (selected, expected)
PY
  done
done
pass 'primary starts preserve backend overrides and clear stale daemon selection'

# Remote-server mode: a remote second mate's host has no Kit. Its own omnigent
# launches against the parent's server only as the registered host id.
fm_test_omnigent_service "$TMP_ROOT/serve" "$TMP_ROOT/tools"
fm_test_omnigent_remote_upgrade_window
remote_server=https://omnigent.example.ts.net
remote_host=d5f2b09bd5744ef39fe34b4e58a35f5f
remote_config="$TMP_ROOT/serve/config"
mkdir -p "$TMP_ROOT/remote-tools" "$remote_config"
ln -sf "$TMP_ROOT/serve/runtime/bin/omnigent" "$TMP_ROOT/remote-tools/omnigent"
# A controlled PATH keeps any omnigent installed on the test machine out of reach.
remote_base_path="$TMP_ROOT/tools:$(dirname "$(type -P jq)"):$(dirname "$(type -P python3)"):/usr/bin:/bin"
remote_identity() { printf '{"host":{"host_id":"%s","name":"k8"}}\n' "$1" > "$remote_config/config.yaml"; }
remote() {
  env -u FM_OMNIGENT_PREFLIGHT -u FM_OMNIGENT_RECORD_META -u FM_OMNIGENT_RECORD_GEN \
    PATH="$TMP_ROOT/remote-tools:$remote_base_path" OMNIGENT_CONFIG_HOME="$remote_config" \
    FM_OMNIGENT_SERVER="$remote_server" FM_OMNIGENT_HOST="$remote_host" "$@"
}
remote_identity "$remote_host"
: > "$TMP_ROOT/serve/agent-kit.log"
rm -f "$TMP_ROOT/serve/requests.jsonl"
remote "$OMNI" run --dry-run codex > "$TMP_ROOT/preview.json"
jq -e --arg server "$remote_server" --arg host "$remote_host" --arg bin "$(cd "$TMP_ROOT/serve/runtime/bin" && pwd -P)/omnigent" '
  .server_url == $server and .host_id == $host and .state_file == "" and .executable == $bin
' "$TMP_ROOT/preview.json" >/dev/null || fail "remote-server preview did not resolve the parent server and host: $(cat "$TMP_ROOT/preview.json")"
[ ! -s "$TMP_ROOT/serve/agent-kit.log" ] || fail 'remote-server mode consulted a local Kit'
jq -se --arg url "$remote_server/v1/hosts/$remote_host" 'any(.[]; .url == $url)' "$TMP_ROOT/serve/requests.jsonl" >/dev/null \
  || fail 'remote-server mode did not confirm the registered host on the server'
pass 'remote-server mode resolves the parent server and registered host without a local Kit'

reset_title
FM_HOME="$TMP_ROOT/k8-home" fm_test_omnigent_remote_upgrade_window
OMNI_SESSION_HOST=$remote_host remote FM_HOME="$TMP_ROOT/k8-home" FM_TASK_ID=k8-task \
  "$OMNI" run codex 'remote prompt' 2> "$TMP_ROOT/title-error"
wait_title
jq -e '.title == "k8-home · k8-task"' "$TMP_ROOT/serve/title.json" >/dev/null || fail 'remote-server worker title differs'
jq -e --arg server "$remote_server" --arg host "$remote_host" '
  .argv[0] == "codex" and .argv[(.argv | index("--server")) + 1] == $server and
  .environment.FM_OMNIGENT_SERVER == $server and .environment.FM_OMNIGENT_HOST == $host
' "$OMNI_RESULT" >/dev/null || fail 'remote-server launch lost its server or did not pass the binding to its own workers'
jq -se --arg url "$remote_server/v1/sessions/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" 'any(.[]; .method == "PATCH" and .url == $url)' \
  "$TMP_ROOT/serve/requests.jsonl" >/dev/null || fail 'remote-server session was not named through the parent server'
reset_title
OMNI_SESSION_HOST=1504544106274a81b7bd2e2dac00ccdf remote FM_HOME="$TMP_ROOT/k8-home" FM_TASK_ID=k8-task \
  "$OMNI" run codex 'remote prompt' 2> "$TMP_ROOT/title-error"
for _ in $(seq 1 80); do
  if grep -q 'launch identity verification failed' "$TMP_ROOT/title-error"; then break; fi
  sleep 0.1
done
grep -q 'launch identity verification failed' "$TMP_ROOT/title-error" || fail 'session on another host was accepted'
[ ! -f "$TMP_ROOT/serve/title.json" ] || fail 'session on another host was named and recorded'
"$OMNI" run codex 'local prompt'
jq -e '(.environment | has("FM_OMNIGENT_SERVER") or has("FM_OMNIGENT_HOST") | not) and
  (.argv | map(select(startswith("FM_OMNIGENT_SERVER=") or startswith("FM_OMNIGENT_HOST="))) == []) and
  .argv[(.argv | index("--server")) + 1] == "http://127.0.0.1:6767"' "$OMNI_RESULT" >/dev/null \
  || fail 'local launch forwarded a remote binding or lost its Kit server'
pass 'remote-server launches name only a session on the registered host and pass the binding on'

remote_refuses() { # <expected text> <case> <command...>
  local expected=$1 label=$2
  shift 2
  rm -f "$OMNI_RESULT"
  if "$@" > "$TMP_ROOT/out" 2> "$TMP_ROOT/error"; then fail "remote-server $label launched"; fi
  grep -qF -- "$expected" "$TMP_ROOT/error" || fail "remote-server $label refusal was not actionable: $(cat "$TMP_ROOT/error")"
  [ ! -e "$OMNI_RESULT" ] || fail "remote-server $label reached the native wrapper"
}
OMNI_HOST_STATE=missing remote_refuses "Omnigent host $remote_host is not registered on $remote_server" \
  'unregistered host' remote "$OMNI" run codex p
OMNI_HOST_STATE=offline remote_refuses "registered Omnigent host $remote_host is offline on $remote_server" \
  'offline host' remote "$OMNI" run codex p
OMNI_HOST_REPORTED=1504544106274a81b7bd2e2dac00ccdf remote_refuses "cannot confirm registered Omnigent host" \
  'mismatched host record' remote "$OMNI" run codex p
OMNI_HEALTH=down remote_refuses 'server is unreachable' 'unreachable server' remote "$OMNI" run codex p
remote_refuses 'needs both a server and a registered host id' 'partial binding' \
  remote env FM_OMNIGENT_HOST= "$OMNI" run codex p
remote_refuses 'expected an https origin' 'loopback binding' \
  remote env FM_OMNIGENT_SERVER=http://127.0.0.1:6767 "$OMNI" check codex
remote_refuses 'expected an https origin' 'server path' \
  remote env FM_OMNIGENT_SERVER="$remote_server/api" "$OMNI" check codex
remote_refuses 'invalid registered Omnigent host id' 'host name instead of id' \
  remote env FM_OMNIGENT_HOST=david-k8-plus "$OMNI" run codex p
remote_identity 1504544106274a81b7bd2e2dac00ccdf
remote_refuses "this host's Omnigent identity 1504544106274a81b7bd2e2dac00ccdf is not the registered host $remote_host" \
  'other host identity' remote "$OMNI" run codex p
printf '{}\n' > "$remote_config/config.yaml"
remote_refuses 'this host has no Omnigent host identity' 'missing host identity' remote "$OMNI" run codex p
remote_identity "$remote_host"
if ! PATH="$remote_base_path" command -v omnigent >/dev/null 2>&1; then
  remote_refuses 'omnigent is required on this host' 'missing executable' \
    remote env PATH="$remote_base_path" "$OMNI" run codex p
fi
pass 'remote-server launches refuse an unregistered, offline or different host and malformed bindings'

# The spawn check hands the remote-server result to the pane like a Kit result.
handoff_meta="$TMP_ROOT/remote-state/worker.meta"
mkdir -p "${handoff_meta%/*}"
remote_handoff() {
  rm -f "$TMP_ROOT/remote-state/.handoff.json"
  printf 'spawn_gen=s.remote.1\n' > "$handoff_meta"
  remote env FM_OMNIGENT_PREFLIGHT="$TMP_ROOT/remote-state/.handoff.json" FM_OMNIGENT_RECORD_GEN=s.remote.1 \
    "$OMNI" check codex
}
bound_remote() {
  env -u FM_OMNIGENT_SERVER -u FM_OMNIGENT_HOST PATH="$remote_base_path" OMNIGENT_CONFIG_HOME="$remote_config" \
    FM_OMNIGENT_PREFLIGHT="$TMP_ROOT/remote-state/.handoff.json" FM_OMNIGENT_RECORD_GEN=s.remote.1 \
    FM_OMNIGENT_RECORD_META="$handoff_meta" "$OMNI" run --dry-run codex
}
remote_handoff
jq -e --arg host "$remote_host" '.host == $host and .client_environment == {} and .state_file == ""' \
  "$TMP_ROOT/remote-state/.handoff.json" >/dev/null || fail 'remote-server handoff omitted its host or carried a Kit environment'
: > "$TMP_ROOT/serve/runtime/bin/help.log"
bound_remote > "$TMP_ROOT/preview.json" || fail 'pane did not accept the remote-server handoff'
jq -e --arg server "$remote_server" --arg host "$remote_host" '.server_url == $server and .host_id == $host' \
  "$TMP_ROOT/preview.json" >/dev/null || fail 'pane lost the remote-server binding from its handoff'
[ ! -s "$TMP_ROOT/serve/runtime/bin/help.log" ] || fail 'pane repeated the remote-server capability probe'
for invalid in '.server="http://127.0.0.1:6767"' '.host="david-k8-plus"' '.state_file="/tmp/serve.json"' \
  'del(.host)'; do
  remote_handoff
  jq "$invalid" "$TMP_ROOT/remote-state/.handoff.json" > "$TMP_ROOT/changed"
  cat "$TMP_ROOT/changed" > "$TMP_ROOT/remote-state/.handoff.json"
  if bound_remote > "$TMP_ROOT/out" 2> "$TMP_ROOT/error"; then fail "pane accepted a tampered remote-server handoff: $invalid"; fi
  grep -q 'invalid preflight handoff' "$TMP_ROOT/error" || fail "tampered remote-server handoff refusal missing: $invalid"
done
pass 'the pane reuses a verified remote-server handoff and refuses a tampered one'

# binding: the request environment wins; recovery reuses the task record.
binding_record="$TMP_ROOT/remote-state/bound.meta"
printf 'omnigent=on\nomnigent_remote_server=%s\nomnigent_remote_host=%s\n' "$remote_server" "$remote_host" > "$binding_record"
binding() { env -u FM_OMNIGENT_SERVER -u FM_OMNIGENT_HOST "$@"; }
[ "$(binding "$OMNI" binding "$binding_record")" = "$(printf 'server=%s\nhost=%s' "$remote_server" "$remote_host")" ] \
  || fail 'binding did not recover the recorded server and host'
[ -z "$(binding "$OMNI" binding)" ] || fail 'binding invented a server without a request or record'
[ -z "$(binding "$OMNI" binding "$probe_home/newer.meta")" ] || fail 'binding invented a server for a Kit record'
[ "$(binding env FM_OMNIGENT_SERVER=https://other.example.ts.net/ FM_OMNIGENT_HOST=1504544106274a81b7bd2e2dac00ccdf \
  "$OMNI" binding "$binding_record" | head -1)" = server=https://other.example.ts.net ] \
  || fail 'the request binding did not take precedence over the record'
printf 'omnigent=on\nomnigent_remote_server=%s\n' "$remote_server" > "$TMP_ROOT/remote-state/partial.meta"
if binding "$OMNI" binding "$TMP_ROOT/remote-state/partial.meta" > "$TMP_ROOT/out" 2> "$TMP_ROOT/error"; then
  fail 'binding accepted a partial recorded pair'
fi
grep -q 'needs both a server and a registered host id' "$TMP_ROOT/error" || fail 'partial recorded binding refusal was not actionable'
pass 'binding prefers the request, recovers the recorded pair and refuses a partial one'

# An HTTPS session server counts only as the explicitly named parent server.
printf 'omnigent=on\nomnigent_session=%s\nomnigent_server=%s\nomnigent_remote_server=%s\nomnigent_remote_host=%s\n' \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$remote_server" "$remote_server" "$remote_host" > "$TMP_ROOT/remote-state/session.meta"
[ "$("$OMNI" probe "$TMP_ROOT/remote-state/session.meta")" = alive ] || fail 'recorded parent-server session was not probed'
grep -v '^omnigent_remote_' "$TMP_ROOT/remote-state/session.meta" > "$TMP_ROOT/remote-state/unbound.meta"
[ "$("$OMNI" probe "$TMP_ROOT/remote-state/unbound.meta")" = unknown ] \
  || fail 'an HTTPS session server without its parent binding was trusted'
sed "s|^omnigent_remote_server=.*|omnigent_remote_server=https://other.example.ts.net|" \
  "$TMP_ROOT/remote-state/session.meta" > "$TMP_ROOT/remote-state/other.meta"
[ "$("$OMNI" probe "$TMP_ROOT/remote-state/other.meta")" = unknown ] \
  || fail 'an HTTPS session server other than the recorded parent was trusted'
for parent in '' https://other.example.ts.net; do
  if env -u FM_OMNIGENT_HOST FM_OMNIGENT_SERVER="$parent" "$OMNI" _title-session "$remote_server" \
    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa codex title 1 > "$TMP_ROOT/out" 2> "$TMP_ROOT/error"; then
    fail "title accepted an HTTPS server not named as the parent: '$parent'"
  fi
  grep -q 'invalid server' "$TMP_ROOT/error" || fail "title refusal for an unnamed HTTPS server missing: '$parent'"
done
pass 'an HTTPS server is trusted only as the explicitly named parent server'
retirement_checks
stop_proof_checks
never_attempted_checks
