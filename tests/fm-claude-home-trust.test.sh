#!/usr/bin/env bash
# Read-only home trust: vendor records, account inventory, and diagnostics.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
TMP_ROOT=$(fm_test_tmproot fm-claude-home-trust)
export HOME="$TMP_ROOT/user" FM_HOME="$TMP_ROOT/home"
unset CLAUDE_CONFIG_DIR FM_CONFIG_OVERRIDE FM_ROOT_OVERRIDE
mkdir -p "$HOME" "$FM_HOME/config" "$TMP_ROOT/account with space"
TOOL="$ROOT/bin/fm-claude-home-trust.sh"
account="$TMP_ROOT/account with space"

check_state() {
  local expected=$1 selected=$2 out rc=0
  out=$(bash "$TOOL" --account "$selected" --json) || rc=$?
  [ "$(jq -r .state <<< "$out")" = "$expected" ] || fail "expected $expected: $out"
  if [ "$expected" = trusted ]; then expect_code 0 "$rc" 'trusted account passes'; else expect_code 1 "$rc" 'untrusted or unknown account refuses'; fi
}

check_state untrusted ordinary
assert_absent "$HOME/.claude.json" 'missing store stays missing'
printf '{}\n' > "$HOME/.claude.json"
check_state untrusted ordinary
fm_test_claude_home_trust "$FM_HOME" "$HOME/.claude.json"
cp "$HOME/.claude.json" "$TMP_ROOT/before"
check_state trusted ordinary
out=$(PYTHONPYCACHEPREFIX="$TMP_ROOT/bytecode" bash "$TOOL" --account ordinary)
assert_absent "$TMP_ROOT/bytecode" 'read-only readiness does not create Python bytecode caches'
cmp "$TMP_ROOT/before" "$HOME/.claude.json" || fail 'trusted inspection rewrote the store'
check_state untrusted "$account"
check_state unknown relative-account
out=$(CLAUDE_CONFIG_DIR="$account" bash "$TOOL" --account ordinary)
assert_contains "$out" 'trusted account=ordinary' 'ordinary ignores ambient account selector'

for body in '{' '[]' '{"projects":null}' '{"projects":[]}' '{"projects":{"other":{"hasTrustDialogAccepted":true}}}'; do
  printf '%s\n' "$body" > "$account/.claude.json"
  expected=unknown
  [ "$body" != '{"projects":{"other":{"hasTrustDialogAccepted":true}}}' ] || expected=untrusted
  check_state "$expected" "$account"
done
for value in false true '"true"' 1 null; do
  printf '{"projects":{"%s":{"hasTrustDialogAccepted":%s}}}\n' "$FM_HOME" "$value" > "$account/.claude.json"
  case "$value" in true) expected=trusted ;; false) expected=untrusted ;; *) expected=unknown ;; esac
  check_state "$expected" "$account"
done
cp "$account/.claude.json" "$TMP_ROOT/before"
check_state unknown "$account"
cmp "$TMP_ROOT/before" "$account/.claude.json" || fail 'malformed inspection rewrote the store'
rm "$account/.claude.json"
mkdir "$account/.claude.json"
check_state unknown "$account"
rmdir "$account/.claude.json"
mkfifo "$account/.claude.json"
check_state unknown "$account"
rm "$account/.claude.json"
python3 - "$account/.claude.json" <<'PY'
import sys
with open(sys.argv[1], 'wb') as stream:
    stream.truncate(16 * 1024 * 1024 + 1)
PY
check_state unknown "$account"
rm "$account/.claude.json"
printf '{}\n' > "$account/.claude.json"
chmod 000 "$account/.claude.json"
if [ "$(id -u)" != 0 ]; then check_state unknown "$account"; fi
chmod 600 "$account/.claude.json"
rm "$account/.claude.json"
ln -s "$HOME/.claude.json" "$account/.claude.json"
check_state trusted "$account"
rm "$account/.claude.json"

printf '%s\n' ordinary "$account" > "$FM_HOME/config/claude-accounts"
mkdir -p "$FM_HOME/config/secondmate-accounts/mate" "$TMP_ROOT/mate"
printf '%s\n' "$TMP_ROOT/mate" > "$FM_HOME/config/secondmate-accounts/mate/claude-account"
out=$(bash "$TOOL" --problems-only) && fail 'untrusted inventory passed'
assert_contains "$out" "account='$account'" 'declared directory is checked and shell quoted'
assert_contains "$out" "CLAUDE_CONFIG_DIR='$account' claude" 'declared command selects the exact account'
assert_contains "$out" "account=$TMP_ROOT/mate" 'per-secondmate pin is checked against the parent home'
assert_not_contains "$out" 'account=ordinary' 'trusted ordinary row is suppressed'
fm_test_claude_home_trust "$FM_HOME" "$account/.claude.json"
fm_test_claude_home_trust "$FM_HOME" "$TMP_ROOT/mate/.claude.json"
[ -z "$(bash "$TOOL" --problems-only)" ] || fail 'trusted inventory should be silent'
rm "$FM_HOME/config/claude-accounts"
printf '%s\n' "$account" > "$FM_HOME/config/claude-account"
out=$(bash "$TOOL")
assert_contains "$out" "trusted account='$account'" 'single home pin is included'
rm "$HOME/.claude.json"
out=$(bash "$TOOL" --account ordinary) && fail 'ordinary missing store passed'
assert_contains "$out" 'env -u CLAUDE_CONFIG_DIR claude' 'ordinary remedy clears an inherited selector'

# The production bootstrap detection path is read-only and must surface this
# before a dispatch. Network and mutation paths are disabled in the fixture.
out=$(FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=skip bash "$ROOT/bin/fm-bootstrap.sh")
assert_contains "$out" 'CLAUDE_HOME_TRUST: untrusted account=ordinary' 'bootstrap surfaces missing ordinary home trust'
pass 'home-trust records, inventory, exact commands, read-only behavior, and bootstrap diagnostics'
