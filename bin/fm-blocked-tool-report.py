#!/usr/bin/env python3
"""Collect blocked tool calls and approval prompts into private JSONL and Markdown reports.

Approval captures use one JSON object per line in *-sse.jsonl or
*-approvals.jsonl. Wrap each full Omnigent session SSE payload as
{"ts": "<ISO 8601>", "conversation_id": "<session id>", "event": {...}}.
Capture the complete payloads from GET /v1/sessions/{session_id}/stream.
Use the owner stream and include events after the report window to resolve
prompts from the window. The server debug SSE sink omits the correlation id
and payload. Its SQLite history and plain logs cannot recover the decisions.
"""

import argparse
import ast
from collections import Counter, defaultdict
from contextlib import closing
from datetime import date, datetime, time, timedelta, timezone
from functools import lru_cache
from itertools import chain
import fcntl
import hashlib
import html
import json
import math
import os
from pathlib import Path
import re
import shlex
import socket
import sqlite3
import stat
import subprocess
import sys
from tempfile import NamedTemporaryFile, TemporaryFile
from threading import Event, Timer
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

UTC = timezone.utc
SOURCES = ("server_log", "history", "runner_log")
LEGACY_COVERAGE = {"server", "history", "local runner", "remote runner"}
EVENT_SOURCE_LABEL = {"history": "history", "server_log": "server", "runner_log": "local runner"}
VERDICT = "policy_eval_verdict:"
RELAY = "policy_eval_relay_failure:"
PROXY = "policy-eval proxy forward failed:"
UNAVAILABLE = "policy evaluation unavailable"
SCOPE = "Cannot establish the target workspace"
MERGE = "Cannot determine merge authority"
CONNECT_TIMEOUT = 10
# Bound an unattended run, including the remote file scan after connecting.
REMOTE_TIMEOUT = 90
REMOTE_FIND_UNSUPPORTED = 86
CODE_ROOT = Path(__file__).resolve().parent.parent
COVERAGE_LEVEL = {"disabled": 0, "unavailable": 0, "partial": 1, "complete": 2}
SESSION = re.compile(r"[a-fA-F0-9]{32}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")
FILE_START = re.compile(r"-(\d{8}-\d{6})(?:-\d+)?\.log$")
LOG_TIME = re.compile(r"^\s*[A-Z]+\s+(\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?:\.\d+)?)\s")
SERVER = re.compile(
    r"session=(\S+)(?: policy_workspace=\S+)? phase=(\S+) action=(deny|ask) "
    r"policy=(\S+) reason=(.*?) tool=(\S+)$"
)
RELAY_FAILURE = re.compile(r"session=(\S+) hook_event=(\S+) attempts=\d+ last_error=(.*?)(?:; falling back.*)?$")
HOOK_ERROR = re.compile(r"^PreToolUse:([^\s]+) hook error:\s*(.*)$", re.DOTALL | re.IGNORECASE)
# Adapted from Omnigent's omnigent/process_logging.py at 1838afa4e1750.
# Drop this port when Firstmate can use the upstream redactor without a runtime
# dependency and that redactor covers shell words and escaped JSON.
REDACTED = "[REDACTED]"
SECRET_NAME = r"[\w.-]*(?:api(?:[_-]|[ \t]+)?key|key|token|secret|passw(?:or)?d|credentials?|_pwd)"
SECRET_ASSIGNMENT = re.compile(
    rf"""(?i)(?<![\w.-])(?:{SECRET_NAME}|cookie)\b(?P<escaped>\\+["']|["'])?[ \t]*(?P<separator>[=:])[ \t]*"""
)
WHITESPACE_SECRET = re.compile(
    r"""(?<![\w.-])(?:(?i:TOKEN)|(?i:[\w.-]*(?:password|passwd|api(?:[_-]|[ \t]+)?key|(?:access|refresh|auth)(?:[_-]|[ \t]+)token|client(?:[_-]|[ \t]+)secret))|[\w.-]+(?:token|secret|credentials?))\b[\"']?[ \t]+"""
    r"""(?!(?i:(?:(?:is|was)[ \t]+(?:missing|invalid|required|expired|not[ \t]+(?:set|found|configured))|has[ \t]+expired|(?:authentication|validation|refresh)[ \t]+failed))\b)"""
    r"""(?=[^\s:=])"""
)

AUTHORIZATION = re.compile(r"""(?i)\bauthorization\b(?:\\*["'])?[ \t]*[:=][ \t]*""")
AUTH_VALUE = re.compile(r"""[A-Za-z][\w.-]*[ \t]+(?=[^\s"'\\,;}\]])""")
SECRET_FLAG = re.compile(
    rf"""(?i)(?<![\w-])(?:--(?!(?:key)(?:[ \t]+[0-9]))(?:{SECRET_NAME}|pass)(?:=|[ \t]+)"""
    r"""|(?:-u(?:=|[ \t]+)?|--user(?:=|[ \t]+))(?!(?:[0-9]+:[0-9]+))(?=[^\s;&|<>]+:))"""
)
AUTH_CREDENTIAL = re.compile(r"""[^\s"'\\]+""")
# Short flags are ambiguous outside the commands that accept credentials.
ARGUMENT = r"""(?:\\.|"(?:\\.|[^"\\\n])*"|'[^'\n]*'|[^ \t\n\\;&|<>()"'])+"""
COMMAND_ARGS = rf"(?:[ \t]+{ARGUMENT})*?"
LOGIN = r"(?:docker|podman|nerdctl|skopeo|crane(?:[ \t]+auth)?|helm(?:[ \t]+registry)?|az|oc)[ \t]+login|sshpass"
PASSWORD_FLAG = re.compile(
    rf"(?i)(?<![\w./-])(?:"
    rf"(?:{LOGIN}){COMMAND_ARGS}[ \t]+-p(?:[ \t]+|=(?=\S)|(?=[^-\s;&|<>()]))"
    rf"|(?:mysql[\w-]*|mariadb[\w-]*|7z[a]?|rar|unrar){COMMAND_ARGS}[ \t]+-p(?!rint|ath|rune|erm|ubout|ass\b)(?:[ \t]+|=(?=\S)|(?=[^-\s;&|<>()]))"
    rf"|-p(?!rint|ath|rune|erm|ubout|ass\b)(?=[^-\s;&|<>()])"
    rf")"
)
COMMAND_SECRET = re.compile(
    rf"(?i)(?<![\w.-])(?:"
    rf"gh[ \t]+secret[ \t]+set{COMMAND_ARGS}[ \t]+(?:--body(?:=|[ \t]+)|-b(?:[ \t]+|=(?=\S)|(?=\S)))"
    rf"|redis-cli{COMMAND_ARGS}[ \t]+-a[ \t]+"
    rf"|openssl{COMMAND_ARGS}[ \t]+(?:-k[ \t]+|-pass(?:in|out)?[ \t]+(?=[\"']?pass:))"
    rf"|htpasswd{COMMAND_ARGS}[ \t]+-(?=[a-z]*b)(?:"
    rf"(?=[a-z]*n)[a-z]+[ \t]+{ARGUMENT}"
    rf"|(?![a-z]*n)[a-z]+[ \t]+{ARGUMENT}[ \t]+{ARGUMENT})[ \t]+"
    rf"|curl{COMMAND_ARGS}[ \t]+(?:-b[ \t]+|--cookie(?:=|[ \t]+))"
    rf"|set-cookie[ \t]*:[ \t]+[\w.-]+="
    rf"|aws[ \t]+configure[ \t]+set[ \t]+(?:[\w.]*\.)?aws_secret_access_key[ \t]+"
    rf"|smbclient{COMMAND_ARGS}[ \t]+-U[ \t]+{ARGUMENT}%"
    rf"|vault[ \t]+login[ \t]+(?=[^-\s;&|<>()]))"
)

QUOTED = {
    quote: re.compile(r"(?:\\[\s\S]|[^" + quote + r"\\])*" + quote) for quote in "\"'"
}
ESCAPED_QUOTE = re.compile(r"""\\+["']""")
SHELL_SUFFIX = re.compile(r"""(?:\\[\s\S]|[^\s"';&|<>()])+""")
SHELL_QUOTE_CONTEXT = re.compile(r"""\\[\s\S]|'[^']*'|"(?:\\[\s\S]|[^"\\])*"|(?P<uncertain>['"#]|<<)""")
PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)")
URL_USERINFO = re.compile(r"(://)[^\s/?#@]+(?=@)")
BARE_SECRET = re.compile(
    r"(?<![\w-])(?:(?i:bearer)[ \t]+[^\s'\";,]+|"
    r"(?:sk-|gh[pousr]_|github_pat_|os_v2_|AIza|glpat-|glptt-|hf_|npm_|xox[baprs]-|dapi(?=[A-Za-z0-9]{10,}))[\w.-]+|"
    r"AKIA[0-9A-Z]{16}\b|eyJ[\w-]{5,}\.[\w-]{5,}\.[\w-]{5,}\b)"
)
LONG_SECRET = re.compile(r"(?i)(?<![\w/+=-])[a-z0-9+=_-]{32,}(?![\w/+=-])")
PATH_SHAPE = re.compile(r"(?:https?://|(?<![\w/])(?:[~.]?/|\.\./)|[\w.-]+/)[^\s'\";|&]+")
ID_SHAPE = re.compile(rf"\b(?:{SESSION.pattern}|\d+)\b")

# The position index bounds the call lookup to the session even if the call
# predates the UTC window. Use the closest preceding call if IDs repeat.
HISTORY = """
SELECT lower(hex(o.conversation_id)), o.workspace_id, o.created_at,
       json_extract(o.data, '$.output'),
       (
           SELECT c.data
           FROM conversation_items c
           WHERE c.workspace_id = o.workspace_id AND c.conversation_id = o.conversation_id
             AND c.type = 2 AND c.position < o.position
             AND json_extract(c.data, '$.call_id') = json_extract(o.data, '$.call_id')
           ORDER BY c.position DESC, c.created_at DESC
           LIMIT 1
       )
FROM conversation_items o
WHERE o.type = 3 AND o.created_at >= ? AND o.created_at < ?
  AND (instr(lower(o.data), 'hook error:') > 0 OR
       instr(lower(o.data), 'blocked by policy') > 0 OR
       instr(lower(o.data), 'policy evaluation unavailable') > 0)
ORDER BY o.created_at, o.workspace_id, o.conversation_id, o.position
"""
METADATA = """
SELECT c.title, coalesce(nullif(m.sub_agent_name, ''), a.name), h.name
FROM conversations c
LEFT JOIN omnigent_conversation_metadata m ON m.workspace_id = c.workspace_id AND m.id = c.id
LEFT JOIN agents a ON a.workspace_id = c.workspace_id AND a.id = c.agent_id
LEFT JOIN hosts h ON h.workspace_id = m.workspace_id AND h.host_id = m.host_id
WHERE c.id = ? AND (? IS NULL OR c.workspace_id = ?)
LIMIT 2
"""


def enclosing_shell_quotes(value):
    spans = []
    for token in SHELL_QUOTE_CONTEXT.finditer(value):
        if token["uncertain"]:
            # Comments, heredocs and unmatched quotes invalidate prefix replay.
            return ()
        if value[token.start()] in QUOTED:
            spans.append((token.start(), token.end() - 1))
    return spans


def shell_word_end(value, start, enclosing_quote=None):
    # A quote at the secret's start always belongs to the local word scan.
    # Otherwise, a known enclosing quote can expand the span across spaces.
    cursor = start
    if enclosing_quote is not None and start < enclosing_quote and value[start] not in QUOTED:
        cursor = enclosing_quote + 1
    suffix_start = cursor
    while cursor < len(value):
        quote = value[cursor]
        if quote in QUOTED:
            end = QUOTED[quote].match(value, cursor + 1)
            cursor = end.end() if end else len(value)
        elif end := SHELL_SUFFIX.match(value, cursor):
            cursor = end.end()
        else:
            break
    if suffix_start != start and cursor == suffix_start:
        # Keep the enclosing quote when there is no attached shell word part.
        return enclosing_quote
    return cursor


def secret_end(value, match, shell, enclosing_quote):
    start = match.end()
    if escaped := ESCAPED_QUOTE.match(value, start):
        # Match the encoded closing quote at the same level of escaping.
        closing = re.search(r"(?<!\\)" + re.escape(escaped[0]), value[escaped.end():])
        return escaped.end() + closing.end() if closing else len(value)
    if match.re is AUTHORIZATION:
        scheme = AUTH_VALUE.match(value, start)
        start = scheme.end() if scheme else start
        quote = value[start:start + 1]
        if quote in QUOTED:
            closing = QUOTED[quote].match(value, start + 1)
            return closing.end() if closing else len(value)
        credential = AUTH_CREDENTIAL.match(value, start)
        return credential.end() if credential else start
    if match.re is SECRET_ASSIGNMENT and match["separator"] == ":" and value[start:start + 1] not in QUOTED:
        # A header can contain spaces. Stop at its enclosing quote or end of line.
        quote = value[match.start() - 1:match.start()]
        if quote in QUOTED and not match["escaped"]:
            closing = QUOTED[quote].match(value, start)
            return closing.end() if closing else len(value)
        newline = value.find("\n", start)
        return newline if newline >= 0 else len(value)
    if match.re is SECRET_ASSIGNMENT and not shell and value[start:start + 1] not in QUOTED:
        newline = value.find("\n", start)
        return newline if newline >= 0 else len(value)
    return shell_word_end(value, start, enclosing_quote)


def redact(value, limit=1000, *, shell=False):
    if not isinstance(value, str):
        return None
    # Leave room for collapsed whitespace while bounding the text scanned.
    budget = 8 * limit
    if len(value) > budget:
        # Drop a partial word so cutting the input cannot mask its secret form.
        while budget > 0 and not (value[budget - 1].isspace() or value[budget].isspace()):
            budget -= 1
        value = value[:budget]
    value = PRIVATE_KEY.sub(REDACTED, value)
    patterns = (AUTHORIZATION, PASSWORD_FLAG, COMMAND_SECRET, SECRET_FLAG, SECRET_ASSIGNMENT, WHITESPACE_SECRET)
    matches = [pattern.search(value) for pattern in patterns]
    quotes = iter(enclosing_shell_quotes(value))
    quote = next(quotes, None)
    result = []
    cursor = 0
    while cursor < len(value):
        match = min((m for m in matches if m), key=lambda m: m.start(), default=None)
        if not match:
            break
        while quote and quote[1] <= match.end():
            quote = next(quotes, None)
        enclosing_quote = quote[1] if quote and quote[0] < match.end() else None
        result.extend((value[cursor:match.end()], REDACTED))
        cursor = secret_end(value, match, shell, enclosing_quote)
        for index, pending in enumerate(matches):
            if pending and pending.start() < cursor:
                matches[index] = patterns[index].search(value, cursor)
    result.append(value[cursor:])
    text = URL_USERINFO.sub(r"\1" + REDACTED, "".join(result))
    text = BARE_SECRET.sub(REDACTED, text)
    text = LONG_SECRET.sub(REDACTED, text)
    text = re.sub(r"(?i)\bOMNIGENT_RELAY_TOKEN\b", REDACTED, text)
    return " ".join(text.split())[:limit] or None

def string_repr(value):
    if value == "None":
        return None
    if value.startswith(("'", '"')):
        try:
            return ast.literal_eval(value)
        except (ValueError, SyntaxError):
            pass
    return value


def decode(value):
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            pass
    return value


def as_dict(value):
    value = decode(value)
    return value if isinstance(value, dict) else {}


def as_utc(timestamp, zone):
    if timestamp.tzinfo is None and zone is not None:
        timestamp = timestamp.replace(tzinfo=zone)
    # A naive value uses the host zone at the event time, including DST.
    return timestamp.astimezone(UTC)


def log_timestamp(line, filename, zone):
    try:
        if re.match(r"^\d{4}-\d{2}-\d{2}[T ]", line):
            value = line.split()[0] if line[10] == "T" else " ".join(line.split()[:2])
            timestamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
            return as_utc(timestamp, zone)
        start = FILE_START.search(filename)[1]
        stamp = LOG_TIME.match(line)[1]
        month_day = start[4:6] + "-" + start[6:8]
        year = int(start[:4]) + (stamp[:5] < month_day)
        return as_utc(datetime.fromisoformat(f"{year}-{stamp}"), zone)
    except (TypeError, ValueError):
        return None


def event(ts, source, sid, policy, reason, tool, outcome, *, host=None, command=None):
    return {
        "ts": ts.isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "host": redact(host),
        "session_id": session_key(sid),
        "session_title": None,
        "agent": None,
        "source": source,
        "guard_or_policy": redact(policy),
        "reason": redact(reason) or "Unspecified",
        "tool": redact(tool) if tool != "None" else None,
        "command": redact(command, 500, shell=True),
        "outcome": outcome,
    }


def log_events(lines, zone, start, end, host, source, label, coverage, warnings):
    unparsed = 0
    for filename, line in lines:
        ts = log_timestamp(line, filename, zone)
        if ts is None:
            unparsed += 1
            continue
        if not start <= ts < end:
            continue
        if source == "server_log":
            match = SERVER.fullmatch(line.partition(VERDICT)[2].strip())
            if not match:
                unparsed += 1
                continue
            sid, phase, action, policy, reason, tool = match.groups()
            if phase == "tool_call":
                yield event(ts, source, sid, policy, string_repr(reason), tool,
                            {"deny": "denied", "ask": "prompted"}[action])
        elif RELAY in line:
            match = RELAY_FAILURE.fullmatch(line.partition(RELAY)[2].strip())
            if not match:
                unparsed += 1
                continue
            sid, hook_event, reason = match.groups()
            if hook_event == "PreToolUse":
                yield event(ts, source, sid, UNAVAILABLE, string_repr(reason), None, "prompted", host=host)
        elif PROXY in line:
            sid = FILE_START.sub("", Path(filename).name).removeprefix("runner-")
            yield event(ts, source, sid, UNAVAILABLE, line.partition(PROXY)[2].strip(),
                        None, "unknown", host=host)
        else:
            unparsed += 1
    if unparsed:
        kind = "server verdict" if label == "server" else f"{label} policy"
        warnings.append(f"{unparsed} {kind} lines unparsed")
        coverage[label] = "partial"


def scan_since(start):
    # Include a day's grace for file rotation and boundary clock differences.
    return int(start.timestamp()) - 86400


def local_lines(directory, prefix, needles, start, label, coverage, files_seen, warnings):
    description = "local server" if prefix == "server" else "local runner"
    try:
        paths = sorted(directory.iterdir())
    except OSError:
        coverage[label] = "unavailable"
        warnings.append(f"{description} logs unavailable")
        return
    coverage[label] = "complete"
    unreadable = 0
    for path in paths:
        if not path.name.startswith(f"{prefix}-") or path.suffix != ".log":
            continue
        try:
            info = path.stat()
            if not stat.S_ISREG(info.st_mode) or info.st_mtime < scan_since(start):
                continue
            files_seen[label] += 1
            with path.open(encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    if any(needle in line for needle in needles):
                        yield path.name, line
        except OSError:
            unreadable += 1
    if unreadable:
        coverage[label] = "partial"
        warnings.append(f"{unreadable} unreadable {description} log files")


def remote_lines(args, start, coverage, files_seen, warnings, *, approval=False):
    label = "remote approval events" if approval else "remote runner"
    directory = args.remote_approval_event_dir if approval else args.remote_runner_dir
    needles = (APPROVAL_REQUEST, APPROVAL_RESOLVED) if approval else (RELAY, PROXY)
    # GNU find reports errors from grep batches. Normalize grep's no-match
    # result so a successful empty scan still records complete coverage.
    grep = shlex.join(["grep", "-HZ", *[part for needle in needles for part in ("-e", needle)], "--"])
    scan = r"""printf '\000file\n%.0s' "$@" || exit; """ + grep + ' "$@" || test "$?" -eq 1'
    cutoff = f"@{scan_since(start)}"
    probe = shlex.join(["find", "/dev/null", "-newermt", cutoff])
    filenames = (["(", "-name", "*-sse.jsonl", "-o", "-name", "*-approvals.jsonl", ")"]
                 if approval else ["-name", "runner-*.log"])
    command = f"{probe} >/dev/null 2>&1 || exit {REMOTE_FIND_UNSUPPORTED}; exec " + shlex.join([
        "find", directory, "-type", "f", *filenames,
        "-newermt", cutoff, "-exec", "sh", "-c", scan, "sh", "{}", "+",
    ])
    options = [
        "-T", "-x", "-a", "-o", "ClearAllForwardings=yes", "-o", "UpdateHostKeys=no",
        "-o", "StrictHostKeyChecking=yes", "-o", f"ConnectTimeout={CONNECT_TIMEOUT}",
        "-o", "BatchMode=yes", "-o", "ForwardAgent=no", "-o", "ControlMaster=no",
        "-o", "ControlPath=none", "-o", "PermitLocalCommand=no",
    ]
    warning = f"{label} logs unavailable or incomplete"
    coverage[label] = "unavailable"
    try:
        with subprocess.Popen(
            ["ssh", *options, "--", args.remote_host, command], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace",
        ) as proc:
            timed_out = Event()

            def terminate():
                if proc.poll() is None:
                    timed_out.set()
                    proc.kill()

            timer = Timer(args.remote_timeout, terminate)
            timer.start()
            try:
                observed = False
                for raw in proc.stdout:
                    if raw == "\0file\n":
                        files_seen[label] += 1
                        observed = True
                        continue
                    filename, separator, line = raw.partition("\0")
                    observed = True
                    yield (filename, line) if separator else ("", "")
                status = proc.wait()
                if timed_out.is_set():
                    warnings.append(f"{label} logs timed out")
                elif status == REMOTE_FIND_UNSUPPORTED:
                    warnings.append(f"remote find does not support -newermt @epoch; {label} scan requires this feature")
                elif status != 0:
                    warnings.append(warning)
                else:
                    coverage[label] = "complete" if not approval or files_seen[label] else "unavailable"
                    return
                if observed:
                    coverage[label] = "partial"
            finally:
                timer.cancel()
                if proc.poll() is None:
                    proc.kill()
    except OSError:
        warnings.append(warning)



def output_text(output):
    output = decode(output)
    if isinstance(output, list):
        for block in output:
            if isinstance(block, dict) and isinstance(block.get("text"), str):
                yield block["text"]
    elif isinstance(output, str):
        yield output


def history_events(db, start, end):
    for sid, workspace, ts, output, call in db.execute(HISTORY, (start.timestamp(), end.timestamp())):
        for message in output_text(output):
            message = message.strip()
            hook = HOOK_ERROR.fullmatch(message)
            if hook:
                tool, reason = hook.groups()
                if reason.lower().startswith("blocked by policy") or reason.startswith((SCOPE, MERGE)):
                    outcome = "denied"
                elif UNAVAILABLE in reason[:200].lower():
                    outcome = "unknown"
                else:
                    continue
            elif message.lower().startswith("blocked by policy"):
                tool, reason, outcome = None, message, "denied"
            elif UNAVAILABLE in message[:200].lower():
                tool, reason, outcome = None, message, "unknown"
            else:
                continue
            decoded = as_dict(call)
            arguments = as_dict(decoded.get("arguments"))
            policy = None
            for prefix, name in ((SCOPE, "protected_scope_guard"), (MERGE, "merge_authority_guard")):
                if reason.startswith(prefix):
                    policy = name
                    break
            if UNAVAILABLE in reason.lower():
                policy = UNAVAILABLE
            yield workspace, event(
                datetime.fromtimestamp(ts, UTC), "history", sid, policy, reason,
                decoded.get("name") or tool, outcome,
                command=arguments.get("command") or arguments.get("cmd"),
            )
            break


def markdown_cell(value):
    cell = html.escape(value).replace("|", "&#124;")
    return re.sub(r"([\\\x60*_[\]~])", r"\\\1", cell)


def table(lines, heading, column, counter, limit=None):
    lines.extend(["", f"## {heading}", "", f"| {column} | Count |", "| --- | ---: |"])
    for value, count in sorted(counter.items(), key=lambda item: (-item[1], item[0]))[:limit]:
        lines.append(f"| {markdown_cell(value)} | {count} |")


def local_observations(args, start, end, coverage, files_seen, warnings):
    server = local_lines(args.server_log_dir, "server", (VERDICT,), start, "server", coverage, files_seen, warnings)
    runner = local_lines(args.runner_log_dir, "runner", (RELAY, PROXY), start, "local runner", coverage, files_seen, warnings)
    yield from log_events(server, args.local_zone, start, end, None, "server_log", "server", coverage, warnings)
    yield from log_events(runner, args.local_zone, start, end, socket.gethostname(),
                          "runner_log", "local runner", coverage, warnings)


APPROVAL_REQUEST = "response.elicitation_request"
APPROVAL_RESOLVED = "response.elicitation_resolved"
CLAUDE_PERMISSION = "claude_native_permission"
# Exact, fixed read-only commands only. Never render a wildcard permission from a shape.
CANDIDATE_COMMANDS = frozenset({
    "pwd", "git status", "git status --short", "git status --porcelain",
    "git branch --show-current", "git rev-parse HEAD", "git rev-parse --show-toplevel",
})
CLAUDE_DECISIONS = {
    ("user_permanent", "accept"): "approved", ("user_temporary", "accept"): "approved",
    ("user_reject", "reject"): "denied", ("user_abort", "reject"): "unknown",
}


def session_key(sid):
    if isinstance(sid, str) and SESSION.fullmatch(sid):
        return sid.replace("-", "").lower()
    return None


def shape_command(redacted):
    return ID_SHAPE.sub("<id>", PATH_SHAPE.sub("<path>", redacted)) if redacted else None


def cwd_class(cwd, workspace, *, local):
    if not isinstance(cwd, str) or not cwd.startswith("/"):
        return "other"
    cwd = Path(os.path.normpath(cwd))
    if any(part == "scratchpad" or part.endswith("-scratchpad") for part in cwd.parts):
        return "scratchpad"
    own = Path(os.path.normpath(workspace)) if isinstance(workspace, str) and workspace.startswith("/") else None
    for directory in (cwd, *cwd.parents):
        if local and (directory / ".git").exists():
            return ("own worktree" if own and own.is_relative_to(directory) and (directory / ".git").is_file()
                    else "other checkout")
    worktree_path = any(part in (".treehouse", ".worktrees", "worktrees") or part.endswith("-wt")
                        for part in cwd.parts)
    if worktree_path and own and cwd.is_relative_to(own):
        return "own worktree"
    if worktree_path:
        return "other checkout"
    return "other"


def approval_record(ts, source, sid, policy, tool, command, outcome, *, host=None):
    row = event(ts, source, sid, policy, None, tool, outcome, host=host, command=command)
    row.pop("reason")
    row["kind"] = "approval_prompt"
    row["command_shape"] = shape_command(row.pop("command"))
    row["candidate_rule"] = f"Bash({command})" if (
        policy == CLAUDE_PERMISSION and tool == "Bash" and isinstance(command, str)
        and command in CANDIDATE_COMMANDS
    ) else None
    return row


def line_timestamp(value):
    try:
        return parse_bound(value) if isinstance(value, str) else None
    except (ValueError, OverflowError):
        return None


def approval_event_lines(directory, start, label, coverage, files_seen, warnings):
    try:
        paths = sorted(directory.iterdir())
    except OSError:
        paths = []
    bad = 0
    for path in paths:
        if not path.name.endswith(("-sse.jsonl", "-approvals.jsonl")):
            continue
        try:
            info = path.stat()
            if not stat.S_ISREG(info.st_mode) or info.st_mtime < scan_since(start):
                continue
            files_seen[label] += 1
            with path.open(encoding="utf-8", errors="replace") as handle:
                yield from handle
        except OSError:
            bad += 1
    if bad:
        coverage[label] = "partial" if files_seen[label] else "unavailable"
        warnings.append(f"{bad} unreadable {label} files")
    elif files_seen[label]:
        coverage[label] = "complete"


def approval_events(lines, start, end, label, coverage, warnings):
    unparsed = 0
    has_full_events = False
    for line in lines:
        if APPROVAL_REQUEST not in line and APPROVAL_RESOLVED not in line:
            continue
        envelope = as_dict(line)
        payload = as_dict(envelope.get("event"))
        params = as_dict(payload.get("params"))
        outer_sid = session_key(envelope.get("conversation_id"))
        ts = line_timestamp(envelope.get("ts"))
        if ts is not None and ts.timestamp() < scan_since(start):
            continue
        kind = payload.get("type")
        if not payload and envelope.get("event") in (APPROVAL_REQUEST, APPROVAL_RESOLVED):
            # The server debug sink intentionally strips ids, details and outcomes.
            if ts is None or ts < end:
                unparsed += 1
            continue
        if kind not in (APPROVAL_REQUEST, APPROVAL_RESOLVED):
            # An unrelated SSE payload may quote an approval event name.
            unparsed += not envelope
            continue
        identifier = payload.get("elicitation_id")
        if not (ts and outer_sid and isinstance(identifier, str) and identifier):
            unparsed += 1
            continue
        if kind == APPROVAL_REQUEST:
            if ts >= end or params.get("target_session_id"):
                continue  # The owner stream is authoritative, including for its verdict.
            if not params:
                unparsed += 1
                continue
        has_full_events = True
        yield (outer_sid, identifier), ts, payload, label
    if unparsed:
        coverage[label] = "partial"
        warnings.append(f"{unparsed} entries in {label} lack usable approval data")
    elif coverage[label] == "complete" and not has_full_events:
        coverage[label] = "partial"
        warnings.append(f"{label} had no verifiable full approval entries")
    elif coverage[label] == "unavailable":
        warnings.append(f"{label} unavailable in retained session captures")


def elicitation_arguments(params):
    preview = params.get("content_preview")
    tool = params.get("tool_name")
    arguments = {}
    if isinstance(preview, str):
        if isinstance(tool, str) and preview.startswith(tool + "(") and preview.endswith(")"):
            arguments = as_dict(preview[len(tool) + 1:-1])
        else:
            call = as_dict(preview)
            tool = tool or call.get("name")
            arguments = as_dict(call.get("arguments"))
    return tool, arguments.get("command") or arguments.get("cmd")


def resolution_outcome(payload):
    action = payload.get("action")
    if action == "accept":
        return "approved"
    if action == "decline":
        return "denied"
    if action == "cancel":
        return "unknown"  # An explicit cancellation can still be timed.
    if not action and payload.get("reason") in ("timeout", "timed_out"):
        return "timed out"
    # An unanswered clear can be a timeout or a severed long poll.
    return None


def elicitation_rows(observations, start, remote_host):
    requests, resolutions = {}, {}
    for key, ts, payload, label in observations:
        if payload["type"] == APPROVAL_REQUEST:
            if key not in requests or ts < requests[key][0]:
                requests[key] = ts, payload["params"], label
        else:
            outcome = resolution_outcome(payload)
            if outcome is None:
                continue  # A stream clear is weaker evidence than a recorded decision.
            outcomes = resolutions.setdefault(key, {})
            if outcome not in outcomes or ts < outcomes[outcome]:
                outcomes[outcome] = ts
    for key, (ts, params, label) in sorted(requests.items(), key=lambda item: item[1][0]):
        if ts < start:
            continue  # Re-attached requests belong to the window of the first publish.
        policy = params.get("policy_name")
        tool, command = elicitation_arguments(params)
        if not policy and not tool:
            continue  # General-purpose form elicitations do not ask permission to act.
        decisions = resolutions.get(key, {})
        known = [(time, outcome) for outcome, time in decisions.items() if time >= ts]
        resolved, outcome = min(known, default=(None, "unknown"))
        row = approval_record(ts, "session_event", key[0], policy, tool, command, outcome)
        row["wait_seconds"] = round((resolved - ts).total_seconds(), 3) if resolved else None
        row["resolved_ts"] = resolved.isoformat(timespec="milliseconds").replace("+00:00", "Z") if resolved else None
        row["permission_mode"] = redact(params.get("permission_mode"))
        row["phase"] = redact(params.get("phase"))
        fallback_host = remote_host if label == "remote approval events" else socket.gethostname()
        yield label, row, params.get("cwd"), None, fallback_host


def claude_transcript_rows(path, start, end):
    calls, titles, workspaces = {}, {}, {}
    reported = set()
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            record = as_dict(line)
            sid = session_key(record.get("sessionId") or path.stem)
            if not sid:
                continue
            cwd = record.get("cwd")
            if isinstance(cwd, str):
                workspaces.setdefault(sid, cwd)
            if record.get("type") == "custom-title":
                titles[sid] = record.get("customTitle")
            ts = line_timestamp(record.get("timestamp"))
            if ts is None or ts < start:
                continue
            message = as_dict(record.get("message"))
            blocks = message.get("content")
            if not isinstance(blocks, list):
                continue
            decision = as_dict(record.get("permissionDecision"))
            outcome = CLAUDE_DECISIONS.get((str(decision.get("source")), str(decision.get("decision"))))
            for block in blocks:
                if not isinstance(block, dict):
                    continue
                if (record.get("type") == "assistant" and block.get("type") == "tool_use" and ts < end
                        and isinstance(block.get("id"), str)):
                    key = sid, block["id"]
                    arguments = as_dict(block.get("input"))
                    # Retain only redacted command fields while waiting for the matching result.
                    command = arguments.get("command") or arguments.get("cmd")
                    row = approval_record(ts, "claude_transcript", sid, CLAUDE_PERMISSION,
                                          block.get("name"), command, "unknown")
                    calls[key] = ts, row, cwd, redact(record.get("permissionMode"))
                if record.get("type") != "user" or block.get("type") != "tool_result":
                    continue
                key = sid, str(block.get("tool_use_id"))
                call = calls.pop(key, None)
                if not outcome or call is None or key in reported:
                    continue
                called, row, call_cwd, mode = call
                if ts < called:
                    continue
                reported.add(key)
                row.update(outcome=outcome, harness="claude", agent="Claude Code",
                           session_title=redact(titles.get(sid)), timestamp_basis="tool_call",
                           wait_seconds=None, resolved_ts=None, permission_mode=mode)
                yield key, row, call_cwd or cwd, workspaces.get(sid)


def claude_rows(args, start, end, coverage, files_seen, warnings):
    label = "Claude transcripts"
    explicit = set(args.claude_config_dir or ())
    if configured := os.environ.get("CLAUDE_CONFIG_DIR"):
        explicit.add(Path(configured))
    roots = explicit if args.claude_config_dir else explicit.union(Path.home().glob(".claude*"))
    errors = files = 0

    def on_error(_error):
        nonlocal errors
        errors += 1

    seen = set()
    for root in sorted(roots):
        projects = root / "projects"
        if not projects.is_dir() and root not in explicit:
            continue
        for directory, _, names in os.walk(projects, onerror=on_error):
            for name in sorted(names):
                if not name.endswith(".jsonl"):
                    continue
                path = Path(directory) / name
                try:
                    info = path.stat()
                    if not stat.S_ISREG(info.st_mode) or info.st_mtime < scan_since(start):
                        continue
                    files += 1
                    for key, row, cwd, workspace in claude_transcript_rows(path, start, end):
                        if key not in seen:
                            seen.add(key)
                            yield label, row, cwd, workspace, socket.gethostname()
                except OSError:
                    on_error(None)
    files_seen[label] = files
    coverage[label] = "partial" if files else "unavailable"
    warnings.append("Claude transcripts record some user decisions but cannot establish full prompt coverage or wait time")
    if errors:
        warnings.append(f"{errors} Claude transcript file or directory read errors")


def approval_metadata(db):
    columns = {row[1] for row in db.execute("PRAGMA table_info(omnigent_conversation_metadata)")}
    workspace = "m.workspace" if "workspace" in columns else "NULL"
    lookup = METADATA.replace("h.name\n", f"h.name, {workspace}\n")
    external = lookup.replace("WHERE c.id = ? AND (? IS NULL OR c.workspace_id = ?)",
                              "WHERE m.external_session_id IN (?, ?)")
    @lru_cache(maxsize=2048)
    def find(sid, source):
        if source == "claude_transcript":
            if "external_session_id" not in columns:
                return (None,) * 4
            matches = db.execute(external, (str(UUID(hex=sid)), sid)).fetchall()
        else:
            matches = db.execute(lookup, (bytes.fromhex(sid), None, None)).fetchall()
        return matches[0] if len(matches) == 1 else (None,) * 4
    return find


def approval_summary(out, approvals):
    by_class = defaultdict(list)
    sessions = Counter()
    for row in approvals:
        by_class[(row["tool"] or "Unknown", row["command_shape"] or "Unknown")].append(row)
        session = " · ".join(filter(None, (row["host"], row["session_title"], row["session_id"])))
        sessions[session or "Unknown"] += 1
    lines = ["", "## Approval prompts by class", "",
             f"**Total prompts** {len(approvals)}",
             "Wait seconds use timed request/decision pairs. Percentiles use nearest rank.",
             "Prompt coverage depends on retained captures. Claude transcript times mark tool calls. A prompt can surface in both sources.", "",
             "| Tool | Command shape | Prompts | Approved | Denied | Timed out | Unknown | Timed | Total (s) | p50 (s) | p90 (s) |",
             "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    candidates = []
    for (tool, shape), rows in sorted(by_class.items(), key=lambda item: (-len(item[1]), item[0])):
        outcomes = Counter(row["outcome"] for row in rows)
        waits = sorted(row["wait_seconds"] for row in rows if row["wait_seconds"] is not None)
        metrics = [f"{sum(waits):.3f}"] + [f"{waits[math.ceil(p * len(waits)) - 1]:.3f}" for p in (.5, .9)] if waits else ["—"] * 3
        fields = [markdown_cell(tool), markdown_cell(shape), len(rows)]
        fields.extend(outcomes[outcome] for outcome in ("approved", "denied", "timed out", "unknown"))
        lines.append("| " + " | ".join(map(str, [*fields, len(waits), *metrics])) + " |")
        rules = {row["candidate_rule"] for row in rows}
        if outcomes["approved"] == len(rows) and len(rules) == 1 and None not in rules:
            candidates.append((rules.pop(), len(rows)))
    table(lines, "Approval prompts by session", "Host · session", sessions)
    lines.extend(["", "## Candidate allowlist rules", "",
                  "Review exact Claude Code rules for always-approved observed classes."])
    lines.extend(f"- `{rule}` ({count} approved)" for rule, count in sorted(candidates))
    if not candidates:
        lines.append("No class qualified.")
    out.write("\n".join(lines) + "\n")


def collect_approvals(args, start, end, coverage, files_seen, warnings):
    local = "local approval events"
    remote = "remote approval events"

    def observations():
        lines = approval_event_lines(args.approval_event_dir, start, local, coverage, files_seen, warnings)
        yield from approval_events(lines, start, end, local, coverage, warnings)
        if args.remote_approval_event_dir:
            lines = (line for _, line in remote_lines(args, start, coverage, files_seen, warnings, approval=True))
            yield from approval_events(lines, start, end, remote, coverage, warnings)
        elif args.remote_host:
            warnings.append("remote approval events unavailable without --remote-approval-event-dir")

    events = list(elicitation_rows(observations(), start, args.remote_host))
    claude = claude_rows(args, start, end, coverage, files_seen, warnings)
    # Take the metadata snapshot after SSH so remote reads never pin the live WAL.
    with open_chat_db(args) as db:
        db.execute("BEGIN")
        metadata = approval_metadata(db)
        for label, row, cwd, transcript_workspace, fallback_host in chain(events, claude):
            title, agent, host, workspace = metadata(row["session_id"], row["source"])
            row["session_title"] = redact(title) or row.get("session_title")
            row["agent"] = redact(agent) or row.get("agent")
            row["host"] = redact(host) or redact(fallback_host)
            if row["guard_or_policy"] == CLAUDE_PERMISSION:
                row["harness"] = "claude"
                row["agent"] = row["agent"] or "Claude Code"
            else:
                row["harness"] = row["agent"]
            is_local = label == "Claude transcripts" or (
                label == local and (not host or host == fallback_host)
            )
            row["cwd_class"] = cwd_class(cwd, workspace or transcript_workspace, local=is_local)
            yield label, row


def report_digest(path):
    digest = hashlib.sha256()
    try:
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(128 * 1024), b""):
                digest.update(chunk)
    except FileNotFoundError:
        return None
    return digest.hexdigest()


def summary_header(path):
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            return handle.read(4096).partition("\n## By source")[0]
    except FileNotFoundError:
        return None


def summary_field(header, label):
    if header and (match := re.search(rf"^{label}: (.+)$", header, re.MULTILINE)):
        return match[1]
    return None


def prior_coverage(header, digest, sources):
    if header is None and digest is None:
        return {}, {}
    if digest is None or summary_field(header, "JSONL SHA-256") != digest:
        raise CoverageError("existing report pair could not be verified; use --force to replace it")
    def fields(*labels):
        values = [summary_field(header, label) for label in labels]
        return dict(field.partition("=")[::2] for value in values if value
                    for field in value.removesuffix(".").split(", "))

    coverage = fields("Source coverage", "Approval source coverage")
    events_seen = fields("Events seen", "Approval events seen")
    if coverage.keys() not in (sources, LEGACY_COVERAGE) or events_seen.keys() != coverage.keys() or any(
        level not in COVERAGE_LEVEL or not re.fullmatch(r"[0-9]{1,18}", events_seen[source])
        for source, level in coverage.items()
    ):
        raise CoverageError("existing report has invalid source coverage; use --force to replace it")
    return coverage, {source: int(count) for source, count in events_seen.items()}


class CoverageError(Exception):
    pass


def publish_reports(args, name, temporary, coverage, files_seen, events_seen):
    jsonl, summary = (args.output_root / f"{name}.{ext}" for ext in ("jsonl", "md"))
    pending = args.output_root / f".{name}.md.pending"
    directory_fd = os.open(args.output_root, os.O_RDONLY)
    try:
        fcntl.flock(directory_fd, fcntl.LOCK_EX)
        digest = report_digest(jsonl)
        staged_header = summary_header(pending)
        if staged_header is not None:
            if digest is not None and summary_field(staged_header, "JSONL SHA-256") == digest:
                pending.replace(summary)
            else:
                pending.unlink()
            os.fsync(directory_fd)

        if not args.force:
            previous, previous_events = prior_coverage(summary_header(summary), digest, coverage.keys())
            if any(
                COVERAGE_LEVEL[coverage[source]] < COVERAGE_LEVEL[level]
                or events_seen[source] < previous_events[source]
                for source, level in previous.items()
            ):
                raise CoverageError("refusing to replace report with less source coverage; use --force to replace it")

        # Keep the staged summary after any failed rename. Its digest tells a
        # later run whether the data rename took effect and it can finish.
        temporary[1].replace(pending)
        os.fsync(directory_fd)
        temporary[0].replace(jsonl)
        os.fsync(directory_fd)
        pending.replace(summary)
        os.fsync(directory_fd)
    finally:
        os.close(directory_fd)


def write_summary(out, day, start, end, counts, reasons, sessions, shapes, scope_pattern,
                  coverage, files_seen, events_seen, digest, warnings):
    def source_fields(values, *, approval=False):
        return ", ".join(f"{source}={value}" for source, value in values.items()
                         if (source not in LEGACY_COVERAGE) == approval) + "."

    lines = [
        f"# Blocked tool-call report for {day} UTC", "",
        f"Window {start.isoformat()} to {end.isoformat()} (exclusive).",
        f"**Total observations** {sum(counts.values())}",
        "One record per source observation. A call can appear in more than one source.",
        "Runner proxy failures are unknown outcomes and can occur in other hook phases.",
        "Source coverage: " + source_fields(coverage),
        "Files seen: " + source_fields(files_seen),
        "Events seen: " + source_fields(events_seen),
        "Approval source coverage: " + source_fields(coverage, approval=True),
        "Approval files seen: " + source_fields(files_seen, approval=True),
        "Approval events seen: " + source_fields(events_seen, approval=True),
        f"JSONL SHA-256: {digest}",
    ]
    lines.extend(f"\n> Warning: {warning}." for warning in warnings)
    table(lines, "By source", "Source", counts)
    table(lines, "By reason", "Reason", reasons)
    table(lines, "By session", "Session", sessions)
    table(lines, "Top 10 command shapes", "Shape", shapes, 10)
    lines.extend(["", "## Suggested setup changes", ""])
    top = sorted(reasons, key=lambda reason: (-reasons[reason], reason))[:10]
    if any(reason.startswith(SCOPE) for reason in top):
        detail = (" A command contained shell pattern characters, a possible guard false positive."
                  if scope_pattern else "")
        lines.append("- Review workspace resolution and pattern or filter arguments." + detail)
    if any(reason.startswith(MERGE) for reason in top):
        lines.append("- Review supported shell syntax and merge-authority configuration.")
    if any(UNAVAILABLE in reason.lower() or reason.startswith(("ConnectTimeout", "ConnectError"))
           for reason in top):
        lines.append("- Check runner-to-server connectivity and policy evaluation timeouts.")
    if not lines[-1].startswith("- "):
        lines.append("No setup change matched the most frequent reasons.")
    out.write("\n".join(lines) + "\n")


def open_chat_db(args):
    return closing(sqlite3.connect(args.chat_db.resolve().as_uri() + "?mode=ro", uri=True))


def write_reports(args, name, start, end):
    warnings = []
    coverage = {"server": "unavailable", "history": "complete", "local runner": "unavailable",
                "remote runner": "disabled", "local approval events": "unavailable",
                "remote approval events": "unavailable" if args.remote_host else "disabled",
                "Claude transcripts": "unavailable"}
    files_seen = dict.fromkeys(coverage, 0)
    events_seen = dict.fromkeys(coverage, 0)
    counts = Counter(dict.fromkeys(SOURCES, 0))
    reasons, sessions, shapes = Counter(), Counter(), Counter()
    scope_pattern = False
    approvals = []
    temporary = []
    args.output_root.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        with NamedTemporaryFile(mode="w", encoding="utf-8", dir=args.output_root, delete=False) as out:
            temporary.append(Path(out.name))

            def write_rows(db, rows, source_label=None):
                nonlocal scope_pattern

                @lru_cache(maxsize=2048)
                def metadata(sid, workspace):
                    if not sid:
                        return None, None, None
                    matches = db.execute(METADATA, (bytes.fromhex(sid), workspace, workspace)).fetchall()
                    return matches[0] if len(matches) == 1 else (None, None, None)

                for workspace, row in rows:
                    sid = row["session_id"]
                    title, agent, host = metadata(sid, workspace)
                    row["session_title"], row["agent"] = redact(title), redact(agent)
                    row["host"] = row["host"] or redact(host)
                    out.write(json.dumps(row, ensure_ascii=True) + "\n")
                    counts[row["source"]] += 1
                    label = source_label or EVENT_SOURCE_LABEL[row["source"]]
                    events_seen[label] += 1
                    reasons[row["reason"]] += 1
                    sessions[" · ".join(filter(None, (row["session_title"], sid))) or "Unknown"] += 1
                    command = row["command"]
                    if command:
                        shapes[shape_command(command)] += 1
                        if row["reason"].startswith(SCOPE) and re.search(r"[*?\[$]", command.replace(REDACTED, "")):
                            scope_pattern = True

            with open_chat_db(args) as db:
                db.execute("BEGIN")
                write_rows(db, history_events(db, start, end))
                files_seen["history"] = 1
                local = local_observations(args, start, end, coverage, files_seen, warnings)
                write_rows(db, ((None, row) for row in local))

            if args.remote_host:
                # Keep the live WAL unpinned during SSH. Spool only redacted
                # events so remote metadata lookup can also run after SSH.
                with TemporaryFile(mode="w+", encoding="utf-8", dir=args.output_root) as spool:
                    remote = remote_lines(args, start, coverage, files_seen, warnings)
                    for row in log_events(remote, args.remote_zone, start, end, args.remote_host,
                                          "runner_log", "remote runner", coverage, warnings):
                        spool.write(json.dumps(row) + "\n")
                    if spool.tell():
                        spool.seek(0)
                        with open_chat_db(args) as db:
                            db.execute("BEGIN")
                            write_rows(db, ((None, json.loads(line)) for line in spool), "remote runner")

            for label, row in collect_approvals(args, start, end, coverage, files_seen, warnings):
                approvals.append(row.copy())
                row.pop("candidate_rule")
                events_seen[label] += 1
                out.write(json.dumps(row, ensure_ascii=True) + "\n")

            out.flush()
            os.fsync(out.fileno())

        digest = report_digest(temporary[0])
        with NamedTemporaryFile(mode="w", encoding="utf-8", dir=args.output_root, delete=False) as out:
            temporary.append(Path(out.name))
            write_summary(out, name, start, end, counts, reasons, sessions, shapes, scope_pattern,
                          coverage, files_seen, events_seen, digest, warnings)
            approval_summary(out, approvals)
            out.flush()
            os.fsync(out.fileno())
        for warning in warnings:
            print(f"warning: {warning}", file=sys.stderr)
        publish_reports(args, name, temporary, coverage, files_seen, events_seen)
    finally:
        for path in temporary:
            path.unlink(missing_ok=True)
    print(f"{name} UTC: " + ", ".join(f"{source}={counts[source]}" for source in SOURCES)
          + f", approval_prompts={len(approvals)}")



def parse_bound(value):
    result = datetime.fromisoformat(value.replace("Z", "+00:00"))
    return result.replace(tzinfo=UTC) if result.tzinfo is None else result.astimezone(UTC)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    parser.add_argument("--date", type=date.fromisoformat, help="UTC report day (default: yesterday)")
    parser.add_argument("--since", help="inclusive ISO 8601 start (naive timestamps are UTC)")
    parser.add_argument("--until", help="exclusive ISO 8601 end (naive timestamps are UTC)")
    parser.epilog = __doc__.split("\n\n", 1)[1]
    parser.add_argument("--home", type=Path, default=os.environ.get("FM_HOME") or CODE_ROOT,
                        help="Firstmate home")
    parser.add_argument("--data-dir", type=Path, default=os.environ.get("OMNIGENT_DATA_DIR") or Path.home() / ".omnigent",
                        help="local Omnigent data directory")
    parser.add_argument("--chat-db", type=Path, help="default: DATA_DIR/chat.db")
    parser.add_argument("--server-log-dir", type=Path, help="default: DATA_DIR/logs/server")
    parser.add_argument("--runner-log-dir", type=Path, help="default: DATA_DIR/logs/runner")
    parser.add_argument("--output-root", type=Path, help="default: FM_HOME/data/blocked-tool-calls")
    parser.add_argument("--remote-host", help="SSH destination, omitted to disable remote collection")
    parser.add_argument("--remote-runner-dir",
                        help="absolute remote runner log path (remote find must support -newermt @epoch)")
    parser.add_argument("--local-log-timezone", help="IANA zone for local logs, defaults to the host time zone")
    parser.add_argument("--remote-log-timezone", help="IANA zone for remote logs, required with --remote-host")
    parser.add_argument("--approval-event-dir", type=Path, help="full session event JSONL directory (see format above)")
    parser.add_argument("--remote-approval-event-dir", help="absolute remote full session event JSONL directory")
    parser.add_argument("--claude-config-dir", action="append", type=Path,
                        help="scan this Claude config root (repeatable, defaults to ~/.claude* roots)")
    parser.add_argument("--remote-timeout", type=float, default=REMOTE_TIMEOUT, help="SSH scan deadline in seconds")
    parser.add_argument("--force", action="store_true",
                        help="allow replacing an unverifiable report or one with greater source coverage")
    args = parser.parse_args()
    if args.remote_host and (
        not args.remote_runner_dir or not args.remote_runner_dir.startswith("/") or not args.remote_log_timezone
    ):
        parser.error("--remote-host requires an absolute --remote-runner-dir and --remote-log-timezone")
    if args.remote_approval_event_dir and (not args.remote_host or not args.remote_approval_event_dir.startswith("/")):
        parser.error("--remote-approval-event-dir requires an absolute path and --remote-host")
    if not math.isfinite(args.remote_timeout) or args.remote_timeout <= 0:
        parser.error("--remote-timeout must be a finite positive number")
    try:
        since = parse_bound(args.since) if args.since else None
        day = args.date or (since.date() if since else datetime.now(UTC).date() - timedelta(days=1))
        start = since or datetime.combine(day, time.min, UTC)
        end = parse_bound(args.until) if args.until else datetime.combine(day + timedelta(days=1), time.min, UTC)
        if start >= end:
            raise ValueError
        args.local_zone = ZoneInfo(args.local_log_timezone) if args.local_log_timezone else None
        args.remote_zone = ZoneInfo(args.remote_log_timezone) if args.remote_log_timezone else None
    except (ValueError, OverflowError, ZoneInfoNotFoundError):
        parser.error("use a valid UTC window with start before end and valid IANA time zones")

    name = day.isoformat()
    if args.since or args.until:
        name = f"{start.isoformat().replace('+00:00', 'Z')}--{end.isoformat().replace('+00:00', 'Z')}"
        name = name.replace(":", "")
    args.chat_db = args.chat_db or args.data_dir / "chat.db"
    args.server_log_dir = args.server_log_dir or args.data_dir / "logs/server"
    args.runner_log_dir = args.runner_log_dir or args.data_dir / "logs/runner"
    args.output_root = args.output_root or args.home / "data/blocked-tool-calls"
    args.approval_event_dir = args.approval_event_dir or args.server_log_dir
    try:
        write_reports(args, name, start, end)
    except CoverageError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    except sqlite3.Error:
        print("error: could not query the read-only chat database", file=sys.stderr)
        return 1
    except OSError:
        print("error: could not write reports", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
