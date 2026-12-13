#!/usr/bin/env bash
# fm-kb-candidates.sh - record what happened to each knowledge-base candidate a
# worker's report lists, and verify that every one is accounted for.
#
# .agents/skills/ship-landing/SKILL.md owns the capture and recovery procedure.
# The `## Knowledge-base candidates` section of data/<id>/report.md supplies
# the candidate list. The recorder preserves each outcome, and normal ship and
# scout teardown checks those outcomes before retiring the task. An unresolved
# outcome keeps the task available for recovery.
#
#
# Usage:
#   fm-kb-candidates.sh list <task-id>
#   fm-kb-candidates.sh filed <task-id> <n> <proposal-id-or-file>
#   fm-kb-candidates.sh declined <task-id> <n> <reason>
#   fm-kb-candidates.sh verify <task-id>
#
# Candidates are numbered from 1 in report order. Each top-level list item
# (`-`, `*`, `+`, or `1.`/`1)`) is one candidate; continuation lines and
# nested items belong to that candidate, including when list indentation varies.
# A non-empty section with no such item is one candidate. A section that is
# empty, or whose only non-empty line starts with the word `none`, lists no candidates,
# and a task with no report or no such section has nothing to account for.
#
# `filed` records the proposal id the home's capture flow returned, or the
# local learnings entry a home without that flow routed under AGENTS.md section 6.
# `declined` records a one-line reason, including the destination when the
# candidate was handed to another home.
# A later record for the same candidate replaces the earlier one.
# Each record is written to the task's metadata (state/<id>.meta, the gate's
# source) as kb_candidate_<n>=<sha256> <outcome> <value> [receipt]. The first hash covers
# the full candidate text with its outer list marker removed and whitespace collapsed.
# A changed candidate needs a fresh outcome.
# When this home's backlog transitions apply, each outcome is appended as one
# line to the backlog task note; a manually edited backlog prints that line
# for the operator to add by hand.
#
# Before recording a proposal, run the installed kb-capture/scripts/kb_queue.py
# verify command, which resolves AGENT_KB_PATH and the optional AGENT_KB_EXCHANGE.
# The command must succeed and return a 64-character lowercase hexadecimal
# receipt bound to the proposal and its exchange or local context. Store the
# receipt exactly as returned. See ship-landing for exchange and watcher setup.
# If kb-capture is absent and section 6 routes the candidate to data/learnings.md,
# the path must point directly to a regular file. Add a visible, nonempty
# top-level `-` lesson bullet with `<!-- kb-candidate: <sha256> -->` at the end
# of the lesson line. Use the hash printed on refusal and keep the marker with
# the lesson until cleanup.
#
# Normal teardown calls `verify` without changing the Firstmate filing record.
# Each candidate needs a matching decline or a filing that verifies again.
# A proposal must still resolve and return the stored receipt, if one exists.
# An older ID-only record passes with a successful lookup. A learnings filing
# must still pass the same local check. `verify` exits 1 if any check fails.
# `list` prints each candidate's number, outcome, and first line; changed text
# is labeled `changed (needing a fresh outcome)`, and absent outcomes `unrecorded`.
#
# Exit codes: 0 success; 1 refusal or verification failure; 2 invalid usage.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"

usage() {
  sed -n '12,16p' "$0" | sed 's/^# \{0,1\}//'
}

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

candidates() {
  [ -f "$1" ] || return 0
  awk -v full="${2:-0}" '
    function normalized(text) {
      gsub(/[[:space:]]+/, " ", text)
      sub(/^ /, "", text)
      sub(/ $/, "", text)
      return text
    }
    function flush() {
      if (!in_section) return
      if (count == 0 && first_text != "") {
        probe = tolower(first_text)
        sub(/^[*_`[:space:]]+/, "", probe)
        if (probe ~ /^none([^a-z0-9]|$)/ && lines == 1) return
        print (full ? normalized(section_text) : substr(first_text, 1, 160))
        return
      }
      for (i = 1; i <= count; i++)
        print (full ? normalized(items[i]) : substr(heads[i], 1, 160))
    }
    /^##?[[:space:]]/ {
      if (in_section) { flush(); in_section = 0; done = 1 }
      if (!done && tolower($0) ~ /^##[[:space:]]+knowledge-base candidates[[:space:]]*$/) in_section = 1
      next
    }
    in_section {
      if ($0 ~ /^[[:space:]]*$/) next
      lines++
      if (first_text == "") first_text = $0
      section_text = section_text " " $0
      text = $0
      if (text ~ /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+/) {
        match(text, /^[[:space:]]*/)
        indent = RLENGTH
        if (count == 0 || indent < content_indent) {
          match(text, /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]+/)
          content_indent = RLENGTH
          text = substr(text, content_indent + 1)
          heads[++count] = text
          items[count] = text
          next
        }
      }
      if (count > 0) items[count] = items[count] " " text
    }
    END { flush() }
  ' "$1"
}

require_task() {  # <task-id>
  fm_task_id_path_safe "$1" || { usage >&2; exit 2; }
  META="$STATE/$1.meta"
  REPORT="$DATA/$1/report.md"
  [ -f "$META" ] || fail "task record is absent: $META"
  CANDIDATE_TEXT=$(candidates "$REPORT" 1)
}

meta_value() {  # <key>; the last value recorded in the task metadata
  grep "^$1=" "$META" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

candidate_count() {
  if [ -z "$CANDIDATE_TEXT" ]; then
    printf '0\n'
  else
    printf '%s\n' "$CANDIDATE_TEXT" | awk 'END { print NR }'
  fi
}

outcome_of() {  # <n>
  local stored outcome hash
  stored=$(meta_value "kb_candidate_$1")
  outcome=${stored#* }
  case "$outcome" in
    filed\ ?*|declined\ ?*)
      hash=$(candidate_hash "$1") || return 1
      if [ "${stored%% *}" = "$hash" ]; then
        printf '%s\n' "$outcome"
      else
        printf 'changed (needing a fresh outcome)\n'
      fi
      ;;
    *) printf 'unrecorded\n' ;;
  esac
}

candidate_hash() {
  printf '%s\n' "$CANDIDATE_TEXT" | sed -n "${1}p" | fm_pr_sha256 /dev/stdin
}

verify_filing() {  # <reference> <candidate-sha256>
  local ref=$1 hash=$2 skill receipt
  for skill in "$HOME/.agents/skills/kb-capture" "$HOME/.claude/skills/kb-capture"; do
    if [ -e "$skill" ] || [ -L "$skill" ]; then
      [ -f "$skill/scripts/kb_queue.py" ] || return 1
      receipt=$(python3 -B "$skill/scripts/kb_queue.py" verify "$ref") || return 1
      [[ "$receipt" =~ ^[0-9a-f]{64}$ ]] || return 1
      printf '%s\n' "$receipt"
      return 0
    fi
  done
  if [ "$ref" = data/learnings.md ] && [ -f "$DATA/learnings.md" ] &&
     [ ! -L "$DATA/learnings.md" ] && awk -v marker="<!-- kb-candidate: $hash -->" '
       BEGIN {
         comment = "<!--([^-]|-[^-]|--+[^>-])*--+>"
         fence_run = "(```+|~~~+)"
         list_prefix = "([-*+]|[0-9]+[.)])[[:blank:]]+"
       }
       function advance_indent(prefix, column,    i) {
         if (!index(prefix, "\t")) return column + length(prefix)
         for (i = 1; i <= length(prefix); i++) {
           column += substr(prefix, i, 1) == "\t" ? 4 - column % 4 : 1
         }
         return column
       }
       function mask_code(text,    result, token, end, tail, offset) {
         while (match(text, /\\\\|\\`|<!--|`+/)) {
           result = result substr(text, 1, RSTART - 1)
           token = substr(text, RSTART, RLENGTH)
           text = substr(text, RSTART + RLENGTH)
           if (substr(token, 1, 1) == "\\") {
             result = result token
             continue
           }
           if (token == "<!--") {
             end = index(text, "-->")
             if (!end) return result token text
             result = result token substr(text, 1, end + 2)
             text = substr(text, end + 3)
             continue
           }
           tail = text
           offset = 0
           while (match(tail, /`+/)) {
             offset += RSTART + RLENGTH - 1
             if (RLENGTH == length(token)) break
             tail = substr(tail, RSTART + RLENGTH)
           }
           if (RLENGTH == length(token)) {
             result = result "x"
             text = substr(text, offset + 1)
           } else {
             result = result token
           }
         }
         return result text
       }
       {
         match($0, /^[[:blank:]]*/)
         indent = advance_indent(substr($0, 1, RLENGTH), 0)
         content = substr($0, RLENGTH + 1)
         if (fence_indent && indent < fence_indent && /[^[:space:]]/) {
           fence = ""
           fence_indent = 0
         }
       }
       entry && !in_comment && !fence && ($0 ~ ("^" list_prefix) || /^#+[[:blank:]]/ ||
                                        (blank && /^[^[:space:]]/)) { exit }
       !in_comment && !fence && /[^[:space:]]/ {
         while (depth && indent < list_indents[depth]) {
           delete list_indents[depth]
           depth--
         }
         list_indent = depth ? list_indents[depth] : 0
         # Indented code cannot interrupt a paragraph. Its contents are literal.
         if (indent >= list_indent + 4 && (NR == 1 || blank || (code_indent && indent >= code_indent))) {
           code_indent = list_indent + 4
           blank = 0
           next
         }
         code_indent = 0
         if ((!indent || depth) && indent - list_indent <= 3 &&
             match(content, "^" list_prefix)) {
           indent = advance_indent(substr(content, 1, RLENGTH), indent)
           list_indents[++depth] = indent
           content = substr(content, RLENGTH + 1)
         }
       }
       !in_comment && indent - (fence ? fence_indent : (depth ? list_indents[depth] : 0)) <= 3 &&
         match(content, "^" fence_run) {
         delimiter = substr(content, 1, RLENGTH)
         suffix = substr(content, RLENGTH + 1)
         if (!fence) {
           fence_indent = depth ? list_indents[depth] : 0
           fence = delimiter
         } else if (index(delimiter, fence) == 1 && suffix ~ /^[[:blank:]]*$/) {
           fence = ""
           fence_indent = 0
         }
         next
       }
       fence { next }
       {
         hidden = in_comment
         line = $0
         if (hidden) {
           if (!match(line, /-->/)) next
           line = substr(line, RSTART + RLENGTH)
         }
         line = mask_code(line)
         rest = line
         gsub(comment, "", rest)
         in_comment = index(rest, "<!--")
       }
       index(line, "<!--t:") { entry = 0; next }
       hidden { next }
       /^-[[:blank:]]+/ && line ~ ("[[:blank:]]" marker "([[:blank:]]*" comment ")*[[:blank:]]*$") {
         sub(/^-[[:blank:]]+/, "", rest)
         entry = rest ~ /[^[:space:]]/ && rest !~ ("^[[:blank:]]*" fence_run)
       }
       {
         blank = /^[[:space:]]*$/
       }
       END { exit !entry }
     ' "$DATA/learnings.md"; then
    return 0
  fi
  printf 'If AGENTS.md section 6 routes this candidate to data/learnings.md, add a lesson bullet ending with <!-- kb-candidate: %s --> on the same line\n' "$hash" >&2
  return 1
}

command_list() {
  local id=$1 n=0 text outcome extracted ref
  require_task "$id"
  extracted=$(candidates "$REPORT")
  if [ -z "$extracted" ]; then
    printf 'no knowledge-base candidates listed for %s\n' "$id"
    return 0
  fi
  while IFS= read -r text; do
    n=$((n + 1))
    outcome=$(outcome_of "$n") || fail "could not read outcome for candidate $n"
    case "$outcome" in filed\ *) ref=${outcome#filed }; outcome="filed ${ref%% *}" ;; esac
    printf '%s\t%s\t%s\n' "$n" "$outcome" "$text"
  done <<EOF
$extracted
EOF
}

command_verify() {
  local id=$1 total n outcome missing='' changed='' filed ref receipt hash
  require_task "$id"
  total=$(candidate_count)
  n=1
  while [ "$n" -le "$total" ]; do
    outcome=$(outcome_of "$n") || fail "could not read outcome for candidate $n"
    case "$outcome" in
      filed\ ?*)
        filed=${outcome#filed }
        ref=${filed%% *}
        hash=$(candidate_hash "$n") || fail "could not hash candidate $n"
        if ! receipt=$(verify_filing "$ref" "$hash" 2>/dev/null); then
          if [ "$ref" = data/learnings.md ]; then
            fail "check the local learnings lesson and marker for candidate $n"
          fi
          fail "cannot verify KB filing for candidate $n"
        fi
        # Older records carry only an ID. Resolve them too, without inventing a baseline.
        [ "$filed" = "$ref" ] || [ "$filed" = "$ref${receipt:+ $receipt}" ] ||
          fail "KB proposal for candidate $n changed since filing"
        ;;
      declined\ ?*) ;;
      'changed (needing a fresh outcome)') changed="${changed}${changed:+ }$n" ;;
      *) missing="${missing}${missing:+ }$n" ;;
    esac
    n=$((n + 1))
  done
  if [ -n "$missing$changed" ]; then
    if [ -n "$missing" ]; then
      printf "task %s's report lists knowledge-base candidates with no recorded outcome.\n" "$id" >&2
      printf 'unrecorded knowledge-base candidates for %s: %s of %s\n' "$id" "$missing" "$total" >&2
    fi
    if [ -n "$changed" ]; then
      printf 'changed knowledge-base candidates for %s: %s of %s; record a fresh outcome\n' "$id" "$changed" "$total" >&2
    fi
    printf 'See them with bin/fm-kb-candidates.sh list %s, file each as a proposal and record it with bin/fm-kb-candidates.sh filed %s <n> <proposal-id-or-file>, or record bin/fm-kb-candidates.sh declined %s <n> "<reason>".\n' \
      "$id" "$id" "$id" >&2
    exit 1
  fi
  printf 'verified: %s knowledge-base candidates accounted for (%s)\n' "$id" "$total"
}

command_record() {  # <outcome> <task-id> <n> <value>
  local outcome=$1 id=$2 n=$3 value=$4 total kind line record lock rc hash receipt
  require_task "$id"
  case "$n" in ''|0*|*[!0-9]*) fail "candidate number must be a positive integer: $n" ;; esac
  case "$value" in
    *[[:cntrl:]]*) fail "the $outcome value must be one line without control characters" ;;
  esac
  [ -n "${value//[[:space:]]/}" ] || fail "the $outcome value is empty"
  total=$(candidate_count)
  [ "$n" -le "$total" ] || fail "report for $id lists $total knowledge-base candidate(s); there is no candidate $n"
  case "$outcome" in
    filed)
      case "$value" in *[[:space:]]*) fail "the filed reference must be one word: $value" ;; esac
      line="Knowledge-base candidate $n: filed as $value"
      ;;
    declined)
      line="Knowledge-base candidate $n: declined - $value"
      ;;
  esac
  hash=$(candidate_hash "$n") || fail "could not hash candidate $n"
  record="$hash $outcome $value"

  if [ "$outcome" = filed ]; then
    receipt=$(verify_filing "$value" "$hash") || fail "cannot verify KB filing for candidate $n"
    record="$record${receipt:+ $receipt}"
  fi

  kind=$(meta_value kind)
  [ -n "$kind" ] || kind=ship
  rc=0
  fm_backlog_transition_applies "$CONFIG" "$DATA" "$kind" || rc=$?
  case "$rc" in
    0)
      fm_backlog_append_body_line "$DATA" "$id" "$line" \
        || fail "could not record the outcome on the task note: $FM_BACKLOG_TRANSITION_ERROR"
      ;;
    1) printf 'note: the backlog is not updated automatically here (%s); add this line to the task note: %s\n' \
         "$FM_BACKLOG_TRANSITION_SKIP" "$line" ;;
    *) fail "cannot reach the backlog: $FM_BACKLOG_TRANSITION_ERROR" ;;
  esac

  lock=$(fm_meta_lock_path "$META") || fail "could not resolve the task metadata lock"
  fm_lock_acquire_wait "$lock" || fail "could not lock the task metadata"
  if [ ! -f "$META" ]; then
    fm_lock_release "$lock"
    fail "task record disappeared while recording: $META"
  fi
  printf 'kb_candidate_%s=%s\n' "$n" "$record" >> "$META" || {
    fm_lock_release "$lock"
    fail "could not write the task record: $META"
  }
  fm_lock_release "$lock"
  printf 'recorded: %s\n' "$line"
}

[ "$#" -ge 1 ] || { usage >&2; exit 2; }
case "$1" in
  -h|--help) usage; exit 0 ;;
  list|verify)
    [ "$#" -eq 2 ] || { usage >&2; exit 2; }
    "command_$1" "$2"
    ;;
  filed|declined)
    [ "$#" -eq 4 ] || { usage >&2; exit 2; }
    command_record "$1" "$2" "$3" "$4"
    ;;
  *) usage >&2; exit 2 ;;
esac
