#!/usr/bin/env bash
# Omnigent owns direct worker sessions. Treehouse owns their worktrees.
# Target: <server origin>#<session id>. All operations use the recorded origin,
# even when the operator later changes FM_OMNIGENT_SERVER.

# shellcheck source=bin/fm-composer-lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/../fm-composer-lib.sh"

FM_BACKEND_OMNIGENT_HELPER="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/fm-omnigent-api.py"

fm_backend_omnigent_api() {
  python3 "$FM_BACKEND_OMNIGENT_HELPER" "$@"
}

fm_backend_omnigent_runtime_check() {
  local tool
  for tool in python3 jq treehouse; do
    command -v "$tool" >/dev/null 2>&1 || {
      echo "error: backend=omnigent selected but '$tool' is not installed" >&2
      return 1
    }
  done
}

fm_backend_omnigent_validate_harness() {
  case "$1" in
    claude|codex) ;;
    *) echo "error: backend=omnigent supports only the claude and codex harnesses, not '$1'" >&2; return 1 ;;
  esac
}

fm_backend_omnigent_session_create() {  # helper create options -> bound target
  local out
  out=$(fm_backend_omnigent_api session-create "$@") || return 1
  printf '%s\n' "$out" | jq -er '.server_url + "#" + .session_id'
}

fm_backend_omnigent_session() {  # <command> <target> [options...]
  local command=$1 target=$2
  shift 2
  fm_backend_omnigent_target_valid "$target" || {
    echo "error: invalid direct Omnigent endpoint" >&2
    return 1
  }
  fm_backend_omnigent_api "$command" --server "${target%#*}" --session "${target##*#}" "$@"
}

# Use a private file to preserve multiline briefs and avoid argv size limits.
fm_backend_omnigent_turn_start() (  # <target> <text> [readiness timeout]
  local file
  file=$(mktemp "${TMPDIR:-/tmp}/fm-omnigent-msg.XXXXXX") || return 1
  trap 'rm -f -- "$file"' EXIT
  printf '%s' "$2" > "$file" || return 1
  fm_backend_omnigent_session send "$1" --text-file "$file" --wait-ready "${3:-0}" >/dev/null
)

fm_backend_omnigent_send_text_submit() {
  local rc=0
  fm_backend_omnigent_turn_start "$1" "$2" || rc=$?
  case "$rc" in
    0) printf 'empty' ;;
    7) printf 'unconfirmed' ;;
    *) printf 'send-failed' ;;
  esac
}

fm_backend_omnigent_probe() {
  fm_backend_omnigent_session probe "$1"
}

fm_backend_omnigent_agent_state() {
  local snapshot
  snapshot=$(fm_backend_omnigent_probe "$1" 2>/dev/null) || { printf 'unreadable'; return; }
  printf '%s\n' "$snapshot" | jq -r '
    if .raw_status == "not-found" then "missing"
    elif .alive then "alive"
    else "dead" end'
}

fm_backend_omnigent_busy_state() {
  local snapshot
  snapshot=$(fm_backend_omnigent_probe "$1" 2>/dev/null) || { printf 'unknown'; return; }
  printf '%s\n' "$snapshot" | jq -r '
    if .pending_elicitations | length > 0 then "idle"
    elif .state == "dead" then "unknown"
    else .state end'
}

fm_backend_omnigent_target_exists() {
  case "$(fm_backend_omnigent_agent_state "$1")" in alive|dead) return 0 ;; esac
  return 1
}

fm_backend_omnigent_composer_state() {
  case "$(fm_backend_omnigent_agent_state "$1")" in
    alive) printf 'empty' ;;
    *) printf 'unknown' ;;
  esac
}

fm_backend_omnigent_capture() {
  fm_backend_omnigent_session capture "$1" --lines "${2:-40}"
}

fm_backend_omnigent_native_interrupt() {
  local target=$1 before after status
  before=$(fm_backend_omnigent_probe "$target") || return 1
  status=$(printf '%s\n' "$before" | jq -er 'select(.alive) | .state') || return 1
  if [ "$status" = idle ]; then
    printf 'not-running'
    return 0
  fi
  fm_backend_omnigent_session interrupt "$target" >/dev/null || return 1
  after=$(fm_backend_omnigent_session wait-transition "$target" --timeout "${2:-5}") || return 1
  if printf '%s\n' "$after" | jq -e '.alive and .state == "idle" and .transitioned' >/dev/null; then
    printf 'confirmed'
  else
    printf 'unconfirmed'
  fi
}

fm_backend_omnigent_send_key() {
  case "$2" in
    Escape|escape|Esc|esc|C-c|ctrl+c|Ctrl-c|Ctrl-C)
      fm_backend_omnigent_native_interrupt "$1" >/dev/null ;;
    Enter|enter) return 0 ;;
    *) echo "error: unsupported Omnigent key '$2'" >&2; return 1 ;;
  esac
}

fm_backend_omnigent_stop() {  # <target> [--archive]
  fm_backend_omnigent_session stop "$@" | jq -e '.stopped == true' >/dev/null
}

fm_backend_omnigent_kill() {
  fm_backend_omnigent_stop "$1" --archive
}
