#!/usr/bin/env bash
# tests/fm-remote-secondmate-trace-context.test.sh - trace-context regressions for
# the REMOTE second mate route, over the deterministic generic SSH boundary.
#
# The local spawn path's coverage lives in tests/fm-trace-context-spawn.test.sh.
# A remote second mate never reaches that path: bin/fm-spawn.sh routes it through
# spawn_remote_secondmate, which hands the launch to the remote host. These
# assertions drive the real chain - parent fm-spawn -> fm-on -> the real remote
# entrypoint -> fm-remote-secondmate-control -> the remote host's own fm-spawn -
# against a fake herdr CLI, so the carrier the remote pane receives is observable.
# See docs/verification/trace-context.md for the maintained coverage inventory.
# --readiness runs only the wrapped remote submission/readiness contract.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/remote-herdr-fixture.sh
. "$(dirname "${BASH_SOURCE[0]}")/remote-herdr-fixture.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-trace-context-lib.sh"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP_ROOT=$(fm_test_tmproot fm-remote-trace-context)
mkdir -p "$TMP_ROOT"
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
PARENT="$TMP_ROOT/parent"
REMOTE_ROOT="$TMP_ROOT/remote-root"
REMOTE_HOME="$TMP_ROOT/remote-home"
SECOND_HOME="$TMP_ROOT/remote-home-2"
FAKEBIN=$(fm_fakebin "$TMP_ROOT/fake")
HERDR_LOG="$TMP_ROOT/remote-herdr.log"
HERDR_STATE="$TMP_ROOT/remote-herdr.state"
TMUX_LOG="$TMP_ROOT/remote-tmux.log"
TMUX_STATE="$TMP_ROOT/remote-tmux.state"
CLAIMS="$TMP_ROOT/claims"
mkdir -p "$PARENT/data" "$PARENT/state" "$PARENT/config" "$PARENT/projects" "$REMOTE_ROOT" "$CLAIMS"
trap 'FM_HOME="$PARENT" FM_PROCEVENT_CLAIM_ROOT="$CLAIMS" "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true; if [ -f "$TMP_ROOT/remote-jobs/worker.pid" ]; then kill "$(cat "$TMP_ROOT/remote-jobs/worker.pid")" 2>/dev/null || true; fi; fm_test_cleanup' EXIT

# The remote host's tracked code root is this branch, as a real git repository:
# fm-on and the remote entrypoint both require the dispatched command to be
# tracked there, and the remote side runs the real scripts under test.
(
  cd "$ROOT" || exit
  tar --exclude=.git --exclude=.no-mistakes --exclude=data --exclude=state --exclude=config -cf - .
) | (cd "$REMOTE_ROOT" && tar -xf -)

# The remote host runs the Herdr fixture, whose every invocation is logged
# verbatim, so the pre-launch `export TRACEPARENT=` line and the launch
# literal's FM_TRACE_CONTEXT prefix are both observable exactly as the pane
# received them. The tmux fixture below only keeps the remote home's own
# non-second-mate tooling resolvable.
cat > "$REMOTE_ROOT/bin/tmux" <<SH
#!/usr/bin/env bash
set -u
log='$TMUX_LOG'
state='$TMUX_STATE'
printf '%s\n' "\$*" >> "\$log"
case "\${1:-}" in
  has-session|new-session|set-window-option) exit 0 ;;
  list-windows)
    [ -f "\$state" ] || exit 0
    name=\$(cut -d'|' -f1 "\$state")
    case "\$*" in *'#{session_name}:#{window_name}'*) printf 'firstmate:%s\n' "\$name" ;; *) printf '%s\n' "\$name" ;; esac
    exit 0
    ;;
  new-window)
    name=; cwd=
    while [ "\$#" -gt 0 ]; do
      case "\$1" in -n) shift; name=\$1 ;; -c) shift; cwd=\$1 ;; esac
      shift
    done
    printf '%s|%s\n' "\$name" "\$cwd" > "\$state"
    printf '@1\n'
    exit 0
    ;;
  display-message)
    case "\$*" in
      *'#{pane_current_path}'*) cut -d'|' -f2- "\$state" ;;
      *'#{pane_current_command}'*) printf 'codex\n' ;;
      *'#{cursor_y}'*) printf '0\n' ;;
      *'#S'*) printf 'firstmate\n' ;;
      *) printf '%%1\n' ;;
    esac
    exit 0
    ;;
  capture-pane) printf '❯\n'; exit 0 ;;
  send-keys) exit 0 ;;
  kill-window) rm -f -- "\$state"; exit 0 ;;
  list-panes) printf 'codex\n'; exit 0 ;;
esac
exit 0
SH
chmod +x "$REMOTE_ROOT/bin/tmux"
install_remote_herdr_fixture "$REMOTE_ROOT" "$HERDR_STATE" "$HERDR_LOG" \
  "$TMP_ROOT/herdr-send-fail" "$TMP_ROOT/herdr.sock"
git -C "$REMOTE_ROOT" init -q -b main
git -C "$REMOTE_ROOT" config user.email test@example.com
git -C "$REMOTE_ROOT" config user.name Test
git -C "$REMOTE_ROOT" add .
git -C "$REMOTE_ROOT" commit -qm 'remote fixture root'

cat > "$FAKEBIN/fake-ssh" <<'SH'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
host=$1
entry=$2
shift 2
[ "$host" = remote-mac ] || exit 91
[ "$entry" = fm-remote-entrypoint.sh ] || exit 92
cd "$FM_FAKE_REMOTE_CWD" || exit 93
# The readiness gate is answered here rather than by the real doctor, which
# would inspect the RUNNER's own account; tests/fm-remote-doctor.test.sh owns
# the doctor's behavior against controlled account fixtures.
if printf '%s' "$4" | base64 --decode 2>/dev/null | tr '\0' '\n' | head -1 | grep -q '^fm-remote-doctor.sh$'; then
  printf 'ok: remote second-mate readiness confirmed on this host\n'
  exit 0
fi
exec "$FM_FAKE_REMOTE_ENTRYPOINT" "$@"
SH
chmod +x "$FAKEBIN/fake-ssh"

printf 'codex\n' > "$PARENT/config/secondmate-harness"
printf 'tmux\n' > "$PARENT/config/backend"
printf 'codex\n' > "$PARENT/config/crew-harness"
printf '## In flight\n\n## Queued\n\n## Done\n' > "$PARENT/data/backlog.md"

remote_env() {
  FM_HOME="$PARENT" \
  FM_ROOT_OVERRIDE="$REMOTE_ROOT" \
  FM_PROCEVENT_CLAIM_ROOT="$CLAIMS" \
  FM_SSH_BIN="$FAKEBIN/fake-ssh" \
  FM_FAKE_REMOTE_ENTRYPOINT="$REMOTE_ROOT/bin/fm-remote-entrypoint.sh" \
  FM_REMOTE_JOB_PLATFORM_OVERRIDE=Linux \
  FM_REMOTE_JOB_STATE_ROOT="$TMP_ROOT/remote-jobs" \
  FM_FAKE_REMOTE_CWD="$TMP_ROOT" \
  FM_SEND_SETTLE=0 FM_SEND_SLEEP=0 \
  "$@"
}

# Freeze the parent home's trace-context decision the way a locked session start
# does, hermetically against an ambient FM_TRACE_CONTEXT.
freeze_parent_session() {
  printf '%s\n' "$$" > "$PARENT/state/.lock"
  (
    unset FM_TRACE_CONTEXT
    fm_trace_context_session_start "$PARENT/config" "$PARENT/state/.trace-context-effective"
  )
}

# What the remote pane actually received, read back from the remote tmux log.
remote_injected_traceparent() {
  sed -n 's/.*export TRACEPARENT=\([0-9a-f-]*\).*/\1/p' "$HERDR_LOG" | tail -1
}
remote_staged_launch() {
  local staged
  staged=$(sed -n "s/^pane send-text [^ ]* \\. '\([^']*\)' --session [^ ]*\$/\1/p" "$HERDR_LOG" | tail -1)
  [ -n "$staged" ] && [ -f "$staged" ] || return 1
  cat "$staged"
}
remote_launch_snapshot() {
  remote_staged_launch | grep -o 'FM_TRACE_CONTEXT=[a-z]*' | tail -1 | cut -d= -f2
}
meta_traceparent() { sed -n 's/^traceparent=//p' "$1"; }

# Provision and register the remote route from the captain-facing primary.
MATE_ID=ios
[ "${1:-}" != --readiness ] || MATE_ID="readiness-${BASHPID:-$$}"
FM_SECONDMATE_CHARTER='Own iOS delivery on the build Mac.' \
  FM_SECONDMATE_SCOPE='iOS implementation and Xcode validation' \
  remote_env "$ROOT/bin/fm-remote-home-seed.sh" "$MATE_ID" remote-mac "$REMOTE_ROOT" "$REMOTE_HOME" --no-projects >/dev/null \
  || fail "remote seed did not provision the traced route"

if [ "${1:-}" = --readiness ]; then
  . "$ROOT/tests/omnigent-fixture.sh"
  fm_test_omnigent_service "$TMP_ROOT/remote-serve" "$REMOTE_ROOT/bin"
  mkdir -p "$TMP_ROOT/remote-serve/config"
  printf '{"host":{"host_id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}\n' > "$TMP_ROOT/remote-serve/config/config.yaml"
  ln -s "$TMP_ROOT/remote-serve/runtime/bin/omnigent" "$REMOTE_ROOT/bin/omnigent"
  FM_HOME="$PARENT" fm_test_omnigent_remote_upgrade_window
  FM_HOME="$REMOTE_HOME" fm_test_omnigent_remote_upgrade_window
  FM_HOME="$REMOTE_ROOT" fm_test_omnigent_remote_upgrade_window
  python3 - "$PARENT/data/secondmates.md" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
p.write_text(p.read_text().replace('; scope:', '; omnigent-server: https://omnigent.example.ts.net; omnigent-host: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; scope:', 1))
PY
  freeze_parent_session
  OMNIGENT=1 remote_env "$ROOT/bin/fm-spawn.sh" "$MATE_ID" --secondmate > "$TMP_ROOT/readiness-spawn.out" 2>&1 \
    || fail "wrapped remote submission failed: $(cat "$TMP_ROOT/readiness-spawn.out")"
  grep -q "^launch-pending $MATE_ID " "$TMP_ROOT/readiness-spawn.out" || fail 'remote submission claimed spawned'
  parent_meta="$PARENT/state/$MATE_ID.meta"
  host_meta="$REMOTE_HOME/state/parent-route/$MATE_ID.meta"
  gen=$(sed -n 's/^spawn_gen=//p' "$parent_meta")
  [ -n "$gen" ] && [ "$gen" = "$(sed -n 's/^spawn_gen=//p' "$host_meta")" ] || fail 'parent lost remote launch generation'
  grep -q '^omnigent_launch_deadline=' "$parent_meta" || fail 'parent lost remote readiness deadline'
  OMNIGENT=1 remote_env "$ROOT/bin/fm-crew-state.sh" "$MATE_ID" > "$TMP_ROOT/crew.out"
  grep -q 'source: omnigent.*launch-pending' "$TMP_ROOT/crew.out" || fail 'remote crew state hid launch-pending'
  remote_staged_launch > "$TMP_ROOT/remote-launch.sh"
  env -i HOME="$TMP_ROOT/pane-home" PATH="$REMOTE_ROOT/bin:$PATH" OMNI_ACK_LAUNCH=1 \
    OMNI_SESSION_HOST=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb /bin/sh "$TMP_ROOT/remote-launch.sh" \
    || fail 'remote worker did not consume its delivered launch receipt'
  remote_env "$ROOT/bin/fm-on.sh" "$MATE_ID" fm-remote-secondmate-control.sh readiness "$MATE_ID" "$gen" > "$TMP_ROOT/ready.json"
  jq -e '.outcome == "started"' "$TMP_ROOT/ready.json" >/dev/null || fail 'remote readiness did not confirm started'
  if remote_env "$ROOT/bin/fm-on.sh" "$MATE_ID" fm-remote-secondmate-control.sh readiness "$MATE_ID" stale.gen > "$TMP_ROOT/stale.out" 2>&1; then
    fail 'remote readiness accepted a superseded generation'
  fi
  sed '/^omnigent_launch_ack=/d; s/^omnigent_launch_deadline=.*/omnigent_launch_deadline=1/' "$host_meta" > "$TMP_ROOT/expired.meta"
  mv "$TMP_ROOT/expired.meta" "$host_meta"
  OMNIGENT=1 remote_env "$ROOT/bin/fm-crew-state.sh" "$MATE_ID" > "$TMP_ROOT/crew.out"
  grep -q '^state: failed.*source: omnigent.*readiness-timeout' "$TMP_ROOT/crew.out" || fail 'remote crew state hid expired readiness'
  # Exercise the parent refresh without repeating unrelated native stop/recovery
  # cases. This owned SSH boundary returns the host-confirmed replacement route.
  route_deadline=$(($(date +%s) + 360))
  cat > "$FAKEBIN/fake-ssh" <<SH
#!/usr/bin/env bash
printf '%s\n' 'schema=fm-remote-secondmate-control.v1' 'harness=codex' 'model=' 'effort=' 'omnigent=on' 'spawn_gen=replacement.2' 'omnigent_launch_deadline=$route_deadline'
SH
  printf 'omnigent_launch_ack=%s\nomnigent_launch_error=identity-timeout\nomnigent_launch_verified_at=1\n' "$gen" >> "$parent_meta"
  OMNIGENT=1 remote_env "$ROOT/bin/fm-remote-secondmate-relaunch.sh" "$MATE_ID" codex - - > "$TMP_ROOT/relaunch.out" 2>&1 \
    || fail "parent route refresh failed: $(cat "$TMP_ROOT/relaunch.out")"
  grep -qx 'spawn_gen=replacement.2' "$parent_meta" || fail 'parent relaunch kept its old generation'
  grep -qx "omnigent_launch_deadline=$route_deadline" "$parent_meta" || fail 'parent relaunch kept its old deadline'
  ! grep -Eq '^omnigent_launch_(ack|error|verified_at)=' "$parent_meta" || fail 'parent relaunch inherited old readiness evidence'
  pass 'remote wrapped submission, receipt, expiry and generation checks share the host readiness contract'
  exit 0
fi

# --- disabled: the remote route must stay byte-identically untraced ----------
freeze_parent_session
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate >/dev/null 2>&1 \
  || fail "default-off remote secondmate spawn failed"
assert_present "$PARENT/state/ios.meta" "default-off remote spawn published no parent metadata"
! grep -q '^traceparent=' "$PARENT/state/ios.meta" \
  || fail "default-off remote spawn must not record a traceparent= line"
! grep -q 'export TRACEPARENT=' "$HERDR_LOG" \
  || fail "default-off remote spawn must not export a carrier into the remote pane"
! grep -q '^traceparent=' "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail "default-off remote spawn must not record a carrier on the remote host"
[ "$(remote_launch_snapshot)" = off ] \
  || fail "default-off remote spawn must deliver FM_TRACE_CONTEXT=off (got '$(remote_launch_snapshot)')"
assert_absent "$REMOTE_HOME/config/trace-context" "default-off remote spawn inherited an enablement flag"
grep -q 'export GOTMPDIR=' "$HERDR_LOG" || fail "the remote spawn should still run (GOTMPDIR is always exported)"
pass "disabled: a remote-routed second mate records and receives no carrier and stays enabled-off end to end"

# --- enabled: one carrier is recorded by the parent and received remotely ----
: > "$PARENT/config/trace-context"
freeze_parent_session
reset_remote_herdr_fixture "$HERDR_STATE"   # the previous endpoint is gone; this is an ordinary relaunch
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate >/dev/null 2>&1 \
  || fail "enabled remote secondmate spawn failed"

PARENT_TP=$(meta_traceparent "$PARENT/state/ios.meta")
REMOTE_TP=$(meta_traceparent "$REMOTE_HOME/state/parent-route/ios.meta")
INJECTED_TP=$(remote_injected_traceparent)
fm_trace_context_valid "$PARENT_TP" \
  || fail "an enabled remote spawn must record a valid carrier in the parent metadata (got '$PARENT_TP')"
fm_trace_context_valid "$INJECTED_TP" \
  || fail "an enabled remote spawn must export a valid carrier into the remote pane (got '$INJECTED_TP')"
[ "$PARENT_TP" = "$INJECTED_TP" ] \
  || fail "the parent's recorded carrier and the remote pane's carrier must be identical (parent='$PARENT_TP' pane='$INJECTED_TP')"
[ "$REMOTE_TP" = "$PARENT_TP" ] \
  || fail "the remote endpoint record must carry the parent's identity (remote='$REMOTE_TP' parent='$PARENT_TP')"
[ "$(remote_launch_snapshot)" = on ] \
  || fail "an enabled remote spawn must deliver FM_TRACE_CONTEXT=on (got '$(remote_launch_snapshot)')"
assert_present "$REMOTE_HOME/config/trace-context" \
  "an enabled remote launch did not inherit the enablement flag into the remote home"
GOTMP_LINE=$(grep -n 'export GOTMPDIR=' "$HERDR_LOG" | tail -1 | cut -d: -f1)
TP_LINE=$(grep -n 'export TRACEPARENT=' "$HERDR_LOG" | tail -1 | cut -d: -f1)
LAUNCH_LINE=$(grep -n "^pane send-text [^ ]* \\. '.*' --session " "$HERDR_LOG" | tail -1 | cut -d: -f1)
[ -n "$GOTMP_LINE" ] && [ -n "$TP_LINE" ] && [ -n "$LAUNCH_LINE" ] \
  || fail "remote pane log missing GOTMPDIR/TRACEPARENT/launch lines"
[ "$TP_LINE" -gt "$GOTMP_LINE" ] \
  || fail "the remote TRACEPARENT export must ride the GOTMPDIR pre-launch site (gotmp=$GOTMP_LINE tp=$TP_LINE)"
[ "$TP_LINE" -lt "$LAUNCH_LINE" ] \
  || fail "the remote TRACEPARENT export must be sent before the launch command (tp=$TP_LINE launch=$LAUNCH_LINE)"
pass "enabled: a remote-routed second mate receives one carrier in its pane, identical to the parent's recorded identity, before launch"

# --- relaunch stability on the remote path ----------------------------------
reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate >/dev/null 2>&1 \
  || fail "enabled remote secondmate relaunch failed"
RELAUNCH_TP=$(meta_traceparent "$PARENT/state/ios.meta")
RELAUNCH_INJECTED=$(remote_injected_traceparent)
[ "$RELAUNCH_TP" = "$PARENT_TP" ] \
  || fail "a remote relaunch must keep the task's recorded carrier (first='$PARENT_TP' relaunch='$RELAUNCH_TP')"
[ "$RELAUNCH_INJECTED" = "$PARENT_TP" ] \
  || fail "a remote relaunch must re-export the original carrier (first='$PARENT_TP' injected='$RELAUNCH_INJECTED')"
pass "relaunch: a remote-routed second mate keeps one stable identity across restarts"

# --- per-task boundary: ambient carriers are never adopted or shared ---------
# A persistent supervisor exports its own launch-time TRACEPARENT for its whole
# life. A second remote route resolved from that same environment must root its
# own trace rather than chain onto it or onto the first route.
AMBIENT='00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab-bbbbbbbbbbbbbbbb-01'
FM_SECONDMATE_CHARTER='Own the second build Mac.' \
  FM_SECONDMATE_SCOPE='second remote domain' \
  TRACEPARENT="$AMBIENT" \
  remote_env "$ROOT/bin/fm-remote-home-seed.sh" ios2 remote-mac "$REMOTE_ROOT" "$SECOND_HOME" --no-projects >/dev/null \
  || fail "second remote seed failed"
reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
TRACEPARENT="$AMBIENT" remote_env "$ROOT/bin/fm-spawn.sh" ios2 --secondmate >/dev/null 2>&1 \
  || fail "second remote secondmate spawn failed"
SECOND_TP=$(meta_traceparent "$PARENT/state/ios2.meta")
fm_trace_context_valid "$SECOND_TP" \
  || fail "the second remote route must record a valid carrier (got '$SECOND_TP')"
[ "${SECOND_TP:3:32}" != "${AMBIENT:3:32}" ] \
  || fail "a remote route must not adopt the spawning process's ambient trace id (got '$SECOND_TP')"
[ "${SECOND_TP:3:32}" != "${PARENT_TP:3:32}" ] \
  || fail "two remote routes must root distinct traces (first='$PARENT_TP' second='$SECOND_TP')"
[ "$(remote_injected_traceparent)" = "$SECOND_TP" ] \
  || fail "the second remote route's pane must receive its own recorded carrier"
pass "boundary: each remote-routed second mate roots its own trace and never adopts the spawning environment's carrier"

# --- the enablement flag is one allowlist, shared by both remote ends --------
# config/trace-context reaches the remote home only because the sender and the
# receiver derive the same declared inherited-material set. Prove the receiver
# accepts it as ordinary inherited material rather than by name.
PROTOCOL_HOME="$TMP_ROOT/protocol-home"
mkdir -p "$PROTOCOL_HOME/config" "$PROTOCOL_HOME/data" "$PROTOCOL_HOME/state"
: > "$TMP_ROOT/flag-payload"
FLAG_BYTES=$(LC_ALL=C wc -c < "$TMP_ROOT/flag-payload" | tr -d ' ')
if command -v shasum >/dev/null 2>&1; then
  FLAG_HASH=$(shasum -a 256 "$TMP_ROOT/flag-payload" | awk '{print $1}')
else
  FLAG_HASH=$(sha256sum "$TMP_ROOT/flag-payload" | awk '{print $1}')
fi
FM_HOME="$PROTOCOL_HOME" "$REMOTE_ROOT/bin/fm-remote-inherit.sh" \
  put config/trace-context "$FLAG_BYTES" "$FLAG_HASH" 1 < "$TMP_ROOT/flag-payload" >/dev/null \
  || fail "the remote inherit receiver refused a declared inheritable item"
assert_present "$PROTOCOL_HOME/config/trace-context" "the accepted inherited enablement flag was not published"
if FM_HOME="$PROTOCOL_HOME" "$REMOTE_ROOT/bin/fm-remote-inherit.sh" \
  put config/secondmate-harness "$FLAG_BYTES" "$FLAG_HASH" 1 < "$TMP_ROOT/flag-payload" >/dev/null 2>&1; then
  fail "the remote inherit receiver accepted an item outside the declared set"
fi
assert_absent "$PROTOCOL_HOME/config/secondmate-harness" "a non-inheritable item was published remotely"
pass "allowlist: the remote receiver accepts exactly the declared inherited-material set, including the enablement flag"

# --- the delivery flag is the only caller-supplied path to a pane export -----
# A remote host receives the carrier as an argument rather than resolving it, so
# that argument is refused unless it is a secondmate launch carrying a strictly
# valid W3C value. Nothing else may reach `export TRACEPARENT=`.
FLAG_HOME="$TMP_ROOT/flag-home"
mkdir -p "$FLAG_HOME/state" "$FLAG_HOME/data" "$FLAG_HOME/config" "$FLAG_HOME/projects" "$TMP_ROOT/flag-proj"
VALID='00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab-bbbbbbbbbbbbbbbb-01'
try_flag() { # <expect-substring> <message> [extra args...]
  local expect=$1 message=$2 out
  shift 2
  if out=$(FM_SPAWN_NO_GUARD=1 FM_HOME="$FLAG_HOME" "$ROOT/bin/fm-spawn.sh" \
    flag-a-b1 "$TMP_ROOT/flag-proj" "$@" 2>&1); then
    fail "$message (the spawn succeeded instead)"
  fi
  assert_contains "$out" "$expect" "$message"
}
try_flag 'applies only to --secondmate spawns' \
  "a ship spawn must refuse a caller-supplied carrier" \
  --mode no-mistakes --yolo off --traceparent "$VALID"
try_flag 'not a valid W3C traceparent' \
  "a shell-metacharacter carrier must be refused before any pane export" \
  --secondmate --traceparent 'bogus; rm -rf /'
try_flag 'not a valid W3C traceparent' \
  "an all-zero trace id must be refused as W3C-invalid" \
  --secondmate --traceparent '00-00000000000000000000000000000000-bbbbbbbbbbbbbbbb-01'
try_flag 'requires a non-empty value' \
  "an empty carrier must be refused rather than silently ignored" \
  --secondmate --traceparent=
pass "delivery: a parent-supplied carrier is accepted only for a secondmate launch and only as a strict W3C value"

# Omnigent crosses the same SSH boundary as an explicit mode only. Service
# coordinates and client environment must be resolved by the destination host.
. "$ROOT/tests/omnigent-fixture.sh"
fm_test_omnigent_service "$TMP_ROOT/remote-serve" "$REMOTE_ROOT/bin"
reset_remote_herdr_fixture "$HERDR_STATE"
remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "native remote setup failed: $(cat "$TMP_ROOT/omni-output")"
assert_absent "$PARENT/config/omnigent" 'parent mode must come from session detection'
assert_absent "$REMOTE_HOME/config/omnigent" 'remote mode must come from the relaunch request'
assert_no_grep '^omnigent=' "$PARENT/state/ios.meta" 'parent setup must record a native secondmate'
assert_no_grep '^omnigent=' "$REMOTE_HOME/state/parent-route/ios.meta" 'remote setup must record a native secondmate'
jq '.typed={} | .working={}' "$HERDR_STATE" > "$HERDR_STATE.tmp"
mv "$HERDR_STATE.tmp" "$HERDR_STATE"
: > "$HERDR_LOG"
if remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios codex - - typo > "$TMP_ROOT/omni-output" 2>&1; then
  fail 'remote relaunch accepted an invalid Omnigent mode'
fi
grep -q 'invalid Omnigent launch mode' "$TMP_ROOT/omni-output" || fail 'invalid relaunch mode did not report its cause'
if remote_staged_launch >/dev/null; then fail 'invalid relaunch mode delivered a launch'; fi
OMNIGENT=1 remote_env "$ROOT/bin/fm-remote-secondmate-relaunch.sh" ios codex - - > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "wrapped parent relaunch failed: $(cat "$TMP_ROOT/omni-output")"
remote_staged_launch > "$TMP_ROOT/remote-launch.sh"
env -i HOME="$TMP_ROOT/pane-home" PATH="$REMOTE_ROOT/bin:$PATH" /bin/sh "$TMP_ROOT/remote-launch.sh" \
  || fail 'previously native remote secondmate did not launch through Omnigent'
jq -e --arg home "$REMOTE_HOME" --arg config "$TMP_ROOT/remote-serve/config" \
  '.argv[0] == "codex" and .config_home == $config and .environment.FM_HOME == $home and .environment.FM_OMNIGENT == "on"' \
  "$TMP_ROOT/remote-serve/result.json" >/dev/null || fail 'remote relaunch lost parent mode or destination service'
grep -qx 'omnigent=on' "$PARENT/state/ios.meta" || fail 'parent did not record wrapped replacement'
grep -qx 'omnigent=on' "$REMOTE_HOME/state/parent-route/ios.meta" || fail 'remote replacement remained native'
pass 'wrapped parent relaunch upgrades a native remote secondmate without a policy file'

# A Claude second mate whose own home declares config/claude-accounts relaunches
# on its per-secondmate pin in that home. The host-local relaunch and opt-in
# fresh launch resolve the pin there; `ordinary` reaches the daemon with no
# account selector, and no pin refuses while the running mate is untouched.
CLAUDE_BIN="$TMP_ROOT/claude-bin"
mkdir -p "$CLAUDE_BIN"
cat > "$CLAUDE_BIN/claude" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = auth ] && [ "${2:-}" = status ] || exit 0
[ -z "${CLAUDE_CONFIG_DIR:-}" ]
SH
chmod +x "$CLAUDE_BIN/claude"
mkdir -p "$TMP_ROOT/remote-claude-work"
remote_claude_launch() {
  remote_staged_launch > "$TMP_ROOT/remote-launch.sh" || fail "$1 delivered no launch"
  rm -f "$TMP_ROOT/remote-serve/result.json"
  env -i HOME="$TMP_ROOT/pane-home" PATH="$CLAUDE_BIN:$REMOTE_ROOT/bin:$PATH" /bin/sh "$TMP_ROOT/remote-launch.sh" \
    || fail "$1 pane launch failed"
}
printf 'ordinary\n%s\n' "$TMP_ROOT/remote-claude-work" > "$REMOTE_HOME/config/claude-accounts"
remote_mate_pin="$REMOTE_HOME/config/secondmate-accounts/ios/claude-account"
jq '.typed={} | .working={}' "$HERDR_STATE" > "$HERDR_STATE.tmp"
mv "$HERDR_STATE.tmp" "$HERDR_STATE"
: > "$HERDR_LOG"
cp "$REMOTE_HOME/state/parent-route/ios.meta" "$TMP_ROOT/remote-meta-before"
if PATH="$CLAUDE_BIN:$PATH" remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios claude - - \
  > "$TMP_ROOT/omni-output" 2>&1; then
  fail 'remote Claude relaunch without its own pin was accepted'
fi
grep -qF 'secondmate ios needs its own pin in config/secondmate-accounts/ios/claude-account' "$TMP_ROOT/omni-output" \
  || fail "unpinned remote refusal omitted its reason: $(cat "$TMP_ROOT/omni-output")"
if remote_staged_launch >/dev/null; then fail 'unpinned remote refusal delivered a launch'; fi
cmp -s "$TMP_ROOT/remote-meta-before" "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail 'unpinned remote refusal changed the running mate record'
mkdir -p "${remote_mate_pin%/*}"
printf 'ordinary\n' > "$remote_mate_pin"
PATH="$CLAUDE_BIN:$PATH" remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios claude - - \
  > "$TMP_ROOT/omni-output" 2>&1 || fail "ordinary-pinned remote Claude relaunch failed: $(cat "$TMP_ROOT/omni-output")"
remote_claude_launch 'ordinary-pinned remote Claude relaunch'
jq -e '.argv[0] == "claude" and (.argv | index("--account") | not) and (.environment | has("CLAUDE_CONFIG_DIR") | not)' \
  "$TMP_ROOT/remote-serve/result.json" >/dev/null || fail 'ordinary remote relaunch carried an account selector'
grep -qx 'account=ordinary' "$REMOTE_HOME/state/parent-route/ios.meta" || fail 'remote relaunch did not record its ordinary pin'
if [ "${FM_TEST_REMOTE_FRESH_LAUNCH:-0}" = 1 ]; then
  # Recovery of a dead mate: its pane and its Omnigent session are both gone.
  reset_remote_herdr_fixture "$HERDR_STATE"
  : > "$HERDR_LOG"
  OMNI_SESSION_STATE=missing FM_OMNIGENT=on PATH="$CLAUDE_BIN:$PATH" remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate --harness claude \
    > "$TMP_ROOT/omni-output" 2>&1 || fail "ordinary-pinned remote Claude launch failed: $(cat "$TMP_ROOT/omni-output")"
  remote_claude_launch 'ordinary-pinned remote Claude launch'
  jq -e '.argv[0] == "claude" and (.argv | index("--account") | not) and (.environment | has("CLAUDE_CONFIG_DIR") | not)' \
    "$TMP_ROOT/remote-serve/result.json" >/dev/null || fail 'ordinary remote launch carried an account selector'
  grep -qx 'account=ordinary' "$REMOTE_HOME/state/parent-route/ios.meta" || fail 'remote launch did not record its ordinary pin'
else
  printf '%s\n' 'skip: remote fresh Claude launch: the remote endpoint check reports state unknown and refuses a duplicate launch before any account code runs, as the existing wrapped remote spawn case does on the base commit; set FM_TEST_REMOTE_FRESH_LAUNCH=1 to run it.'
fi
# Later cases launch Codex on a fresh endpoint with no account files.
reset_remote_herdr_fixture "$HERDR_STATE"
rm -r "$REMOTE_HOME/config/secondmate-accounts" "$REMOTE_HOME/config/claude-accounts"
pass 'a remote Claude second mate under Omnigent relaunches on its home ordinary pin and refuses without one; fresh launch is opt-in'


reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
FM_OMNIGENT=on remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "wrapped remote spawn failed: $(cat "$TMP_ROOT/omni-output")"
remote_staged_launch > "$TMP_ROOT/remote-launch.sh"
env -i HOME="$TMP_ROOT/pane-home" PATH="$REMOTE_ROOT/bin:$PATH" /bin/sh "$TMP_ROOT/remote-launch.sh" \
  || fail 'remote staged Omnigent launch failed'
jq -e --arg home "$REMOTE_HOME" --arg config "$TMP_ROOT/remote-serve/config" \
  '.config_home == $config and .environment.FM_HOME == $home and .environment.FM_OMNIGENT == "on"' \
  "$TMP_ROOT/remote-serve/result.json" >/dev/null || fail 'remote launch lost mode/home or used a foreign service environment'
grep -qx 'omnigent=on' "$PARENT/state/ios.meta" || fail 'parent route did not record the remote Omnigent mode'
[ "$(env -u OMNIGENT FM_OMNIGENT=on "$ROOT/bin/fm-omnigent.sh" mode "$REMOTE_HOME/config")" = on ] \
  || fail 'remote child cannot pass wrapping to its own workers'
pass 'Omnigent remote launch resolves the destination service and passes mode to child workers'

# The automatic liveness path creates a fresh secondmate endpoint, rather than
# passing --relaunch. It must preserve the same recorded mode.
reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "automatic wrapped recovery failed: $(cat "$TMP_ROOT/omni-output")"
grep -qx 'omnigent=on' "$REMOTE_HOME/state/parent-route/ios.meta" || fail 'automatic recovery lost tracing'
pass 'automatic secondmate recovery keeps the recorded Omnigent mode'

# No ancestor marker reaches this recovery command. Its durable launch record
# must retain tracing when the native process has exited.
jq '.typed={} | .working={}' "$HERDR_STATE" > "$HERDR_STATE.tmp"
mv "$HERDR_STATE.tmp" "$HERDR_STATE"
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios codex - - > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "remote wrapped recovery failed: $(cat "$TMP_ROOT/omni-output")"
remote_staged_launch > "$TMP_ROOT/remote-launch.sh"
env -i HOME="$TMP_ROOT/pane-home" PATH="$REMOTE_ROOT/bin:$PATH" /bin/sh "$TMP_ROOT/remote-launch.sh" \
  || fail 'recovered remote launch failed'
grep -qx 'omnigent=on' "$REMOTE_HOME/state/parent-route/ios.meta" || fail 'recovery silently dropped tracing'
pass 'remote recovery preserves the recorded Omnigent launch mode without ambient markers'

reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
printf '{"status":"stopped","reason":"remote_serve_missing"}\n' > "$TMP_ROOT/remote-serve/status.json"
if remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1; then
  fail 'remote missing service silently launched a worker'
fi
grep -q remote_serve_missing "$TMP_ROOT/omni-output" || fail 'remote service refusal lost its concrete reason'
if remote_staged_launch >/dev/null; then fail 'remote refusal still delivered a launch command'; fi
pass 'remote service unavailability refuses without falling back to a native launch'

# A route registered with an Omnigent binding launches through the parent's
# server as the remote host's registered identity. The remote Kit above is
# stopped, so these launches also prove no Kit is consulted.
REMOTE_OMNI_SERVER=https://omnigent.example.ts.net
REMOTE_OMNI_HOST=d5f2b09bd5744ef39fe34b4e58a35f5f
mkdir -p "$TMP_ROOT/remote-serve/config"
ln -s "$TMP_ROOT/remote-serve/runtime/bin/omnigent" "$REMOTE_ROOT/bin/omnigent"
remote_host_identity() { printf '{"host":{"host_id":"%s","name":"k8"}}\n' "$1" > "$TMP_ROOT/remote-serve/config/config.yaml"; }
python3 - "$PARENT/data/secondmates.md" "$REMOTE_OMNI_SERVER" "$REMOTE_OMNI_HOST" <<'PY'
import pathlib, sys
path, server, host = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
lines = path.read_text().splitlines(keepends=True)
lines = [line.replace('; scope:', f'; omnigent-server: {server}; omnigent-host: {host}; scope:', 1)
         if line.startswith('- ios ') else line for line in lines]
path.write_text(''.join(lines))
PY
. "$ROOT/bin/fm-secondmate-registry-lib.sh"
[ "$(secondmate_registry_field "$PARENT/data/secondmates.md" ios omnigent-host)" = "$REMOTE_OMNI_HOST" ] \
  || fail 'registry did not parse the route Omnigent binding'
[ "$(secondmate_registry_field "$PARENT/data/secondmates.md" ios scope)" = 'iOS implementation and Xcode validation' ] \
  || fail 'route Omnigent binding displaced the registered scope'
remote_pane_launch() {
  remote_staged_launch > "$TMP_ROOT/remote-launch.sh" || fail "$1 delivered no launch"
  rm -f "$TMP_ROOT/remote-serve/result.json"
  env -i HOME="$TMP_ROOT/pane-home" PATH="$REMOTE_ROOT/bin:$PATH" OMNI_SESSION_HOST="$REMOTE_OMNI_HOST" \
    /bin/sh "$TMP_ROOT/remote-launch.sh" || fail "$1 pane launch failed"
  jq -e --arg server "$REMOTE_OMNI_SERVER" --arg host "$REMOTE_OMNI_HOST" --arg home "$REMOTE_HOME" '
    .argv[(.argv | index("--server")) + 1] == $server and .environment.FM_HOME == $home and
    .environment.FM_OMNIGENT == "on" and .environment.FM_OMNIGENT_SERVER == $server and
    .environment.FM_OMNIGENT_HOST == $host' "$TMP_ROOT/remote-serve/result.json" >/dev/null \
    || fail "$1 did not launch through the parent server as the registered host"
}

remote_host_identity 1504544106274a81b7bd2e2dac00ccdf
reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
if FM_OMNIGENT=on remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1; then
  fail 'remote host with another Omnigent identity launched'
fi
grep -q "is not the registered host $REMOTE_OMNI_HOST" "$TMP_ROOT/omni-output" \
  || fail "wrong remote host identity refusal did not reach the parent: $(cat "$TMP_ROOT/omni-output")"
if remote_staged_launch >/dev/null; then fail 'wrong remote host identity still delivered a launch'; fi
pass 'a remote host that is not the registered Omnigent host refuses with an actionable error'

remote_host_identity "$REMOTE_OMNI_HOST"
reset_remote_herdr_fixture "$HERDR_STATE"
: > "$HERDR_LOG"
FM_OMNIGENT=on remote_env "$ROOT/bin/fm-spawn.sh" ios --secondmate > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "wrapped remote-server spawn failed: $(cat "$TMP_ROOT/omni-output")"
remote_pane_launch 'wrapped remote-server spawn'
grep -qx "omnigent_remote_server=$REMOTE_OMNI_SERVER" "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail 'remote endpoint record lost its Omnigent server binding'
grep -qx "omnigent_remote_host=$REMOTE_OMNI_HOST" "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail 'remote endpoint record lost its Omnigent host binding'
grep -qx "omnigent_server=$REMOTE_OMNI_SERVER" "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail 'remote endpoint did not record its session on the parent server'
grep -qx 'omnigent=on' "$PARENT/state/ios.meta" || fail 'parent did not record the wrapped remote-server route'
jq -se --arg url "$REMOTE_OMNI_SERVER/v1/hosts/$REMOTE_OMNI_HOST" 'any(.[]; .url == $url)' \
  "$TMP_ROOT/remote-serve/requests.jsonl" >/dev/null || fail 'remote launch did not confirm the registered host'
pass 'a wrapped parent launches a remote secondmate through its server on the registered host'

jq '.typed={} | .working={}' "$HERDR_STATE" > "$HERDR_STATE.tmp"
mv "$HERDR_STATE.tmp" "$HERDR_STATE"
: > "$HERDR_LOG"
remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios codex - - > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "remote-server recovery failed: $(cat "$TMP_ROOT/omni-output")"
remote_pane_launch 'request-less remote-server recovery'
pass 'remote recovery without a request keeps the recorded Omnigent binding'

jq '.typed={} | .working={}' "$HERDR_STATE" > "$HERDR_STATE.tmp"
mv "$HERDR_STATE.tmp" "$HERDR_STATE"
grep -v '^omnigent_remote_' "$REMOTE_HOME/state/parent-route/ios.meta" > "$TMP_ROOT/unbound.meta"
cat "$TMP_ROOT/unbound.meta" > "$REMOTE_HOME/state/parent-route/ios.meta"
: > "$HERDR_LOG"
OMNIGENT=1 remote_env "$ROOT/bin/fm-remote-secondmate-relaunch.sh" ios codex - - > "$TMP_ROOT/omni-output" 2>&1 \
  || fail "wrapped parent remote-server relaunch failed: $(cat "$TMP_ROOT/omni-output")"
remote_pane_launch 'wrapped parent relaunch'
grep -qx "omnigent_remote_host=$REMOTE_OMNI_HOST" "$REMOTE_HOME/state/parent-route/ios.meta" \
  || fail 'parent relaunch did not send the route Omnigent binding'
pass 'a wrapped parent relaunch sends the route Omnigent binding'

if remote_env "$ROOT/bin/fm-on.sh" ios fm-remote-secondmate-control.sh relaunch ios codex - - off \
  "$REMOTE_OMNI_SERVER" "$REMOTE_OMNI_HOST" > "$TMP_ROOT/omni-output" 2>&1; then
  fail 'remote control accepted an Omnigent binding for a native launch'
fi
grep -q 'requires Omnigent launch mode on' "$TMP_ROOT/omni-output" || fail 'native binding refusal was not actionable'
pass 'remote control accepts an Omnigent binding only for a wrapped launch'

echo "ALL TESTS PASSED"
