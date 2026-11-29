#!/usr/bin/env bash
# Read-only Claude home-trust readiness. Never writes or repairs a trust store.
# Usage: fm-claude-home-trust.sh [--account ordinary|PATH] [--problems-only]
#        fm-claude-home-trust.sh --account ordinary|PATH --json
# Raw spawn preflight also accepts --raw-command <literal launch command>.
# Default inventory: ordinary, ambient selector, automatic .claude_b, home pin,
# declared list, and each per-secondmate Claude pin, deduplicated by selector.
# FM_HOME selects the home; FM_CONFIG_OVERRIDE selects its configuration.
# --account checks only the selected launch account. Exit 1 for any untrusted,
# unknown, or invalid configuration; 0 only when every checked account trusts
# the physical home. Output is CLAUDE_HOME_TRUST: trusted|untrusted|unknown.
# --problems-only suppresses trusted rows for bootstrap and remote doctor.
# fm-claude-home-trust.py owns the bounded, read-only vendor-record inspection.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
FM_HOME=${FM_HOME:-${FM_ROOT_OVERRIDE:-$SCRIPT_DIR/..}}
CONFIG=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
# shellcheck source=bin/fm-worker-account-lib.sh
. "$SCRIPT_DIR/fm-worker-account-lib.sh"
selected= problems=0 json=0 raw=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --account) [ "$#" -ge 2 ] || exit 2; selected=$2; [ -n "$selected" ] || exit 2; shift ;;
    --problems-only) problems=1 ;;
    --json) json=1 ;;
    --raw-command) [ "$#" -ge 2 ] || exit 2; raw=$2; shift ;;
    --help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "error: unknown home-trust option: $1" >&2; exit 2 ;;
  esac
  shift
done
accounts=()
add_account() {
  local entry=$1 known
  for known in ${accounts[@]+"${accounts[@]}"}; do
    [ "$entry" != "$known" ] || return 0
  done
  accounts+=("$entry")
}
config_unknown() {
  echo 'CLAUDE_HOME_TRUST: unknown account inventory; correct the account configuration reported above' >&2
  exit 1
}
if [ -n "$selected" ]; then
  add_account "$selected"
else
  [ "$json" = 0 ] || { echo 'error: --json requires --account' >&2; exit 2; }
  add_account ordinary
  [ -z "${CLAUDE_CONFIG_DIR:-}" ] || add_account "$CLAUDE_CONFIG_DIR"
  [ ! -d "$HOME/.claude_b" ] || add_account "$HOME/.claude_b"
  listed=$(fm_worker_account_list claude "$CONFIG") || config_unknown
  while IFS= read -r entry; do
    [ -z "$entry" ] || add_account "$entry"
  done <<< "$listed"
  pin=$(fm_worker_account_resolve claude "$CONFIG" config/claude-account) || config_unknown
  [ -z "$pin" ] || add_account "${pin%%$'\t'*}"
  for file in "$CONFIG"/secondmate-accounts/*/claude-account; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    pin=$(fm_worker_account_resolve claude "${file%/*}" "$file") || config_unknown
    [ -z "$pin" ] || add_account "${pin%%$'\t'*}"
  done
fi
rc=0
for account in "${accounts[@]}"; do
  args=(--home "$FM_HOME" --account "$account")
  [ -z "$raw" ] || args+=(--raw-command "$raw")
  [ "$json" = 0 ] || args+=(--json)
  if out=$(python3 -B "$SCRIPT_DIR/fm-claude-home-trust.py" "${args[@]}"); then
    [ "$problems" = 1 ] || printf '%s\n' "$out"
  else
    [ -n "$out" ] || out='CLAUDE_HOME_TRUST: unknown; trust inspection could not run'
    printf '%s\n' "$out"
    rc=1
  fi
done
exit "$rc"
