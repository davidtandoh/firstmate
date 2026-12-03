#!/usr/bin/env python3
from __future__ import annotations

"""Bounded HTTP client for Firstmate's direct Omnigent session backend."""
import argparse
import http.client
import json
import math
import os
from pathlib import Path
import re
import sys
import time
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

sys.dont_write_bytecode = True
from fm_record_io import canonical, read_regular

HARNESS = ("claude", "codex")
IO_TIMEOUT = 4
MAX_BODY = 4 * 1024 * 1024
MAX_INPUT = 1024 * 1024
MAX_CONFIG = 256 * 1024
SNAPSHOT_QUERY = "?include_items=false&include_usage=false"
ATOM = re.compile(r"[A-Za-z0-9_-]{1,128}")
ACCOUNT = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
ORIGIN = re.compile(r"https?://(?:[A-Za-z0-9._-]+|\[[0-9A-Fa-f:]+\])(?::[0-9]{1,5})?/*")


class ApiError(ValueError):
    pass


class HttpFailure(ApiError):
    def __init__(self, method, path, code):
        self.code = code
        super().__init__(f"{method} {path}: HTTP {code}")


class DeliveryUnknown(ApiError):
    pass


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *_args, **_kwargs):
        return None


def object_value(value, source):
    if not isinstance(value, dict):
        raise ApiError(f"{source}: expected a JSON object")
    return value


def atom(value, label):
    if not isinstance(value, str) or not ATOM.fullmatch(value):
        raise ApiError(f"invalid {label}")
    return value


def read_text(path, max_bytes=MAX_CONFIG):
    return read_regular(path, max_bytes)[0].decode("utf-8")


def server_url(value):
    if not isinstance(value, str) or not ORIGIN.fullmatch(value):
        raise ApiError("invalid Omnigent server URL")
    try:
        parts = urlsplit(value)
        if (parts.scheme not in ("http", "https") or not parts.hostname
                or parts.username is not None or parts.password is not None
                or parts.path.strip("/") or parts.port == 0):
            raise ValueError
    except ValueError as exc:
        raise ApiError("invalid Omnigent server URL") from exc
    return value.rstrip("/")


class Client:
    def __init__(self, server):
        self.server = server_url(server)
        # Session traffic goes only to the configured server.
        self.opener = build_opener(ProxyHandler({}), NoRedirect())

    def open(self, method, path, body=None, timeout=IO_TIMEOUT, accept="application/json"):
        data = canonical(body).encode() if body is not None else None
        headers = {"Accept": accept}
        if data is not None:
            headers["Content-Type"] = "application/json"
        try:
            return self.opener.open(Request(self.server + path, data=data,
                                            headers=headers, method=method), timeout=timeout)
        except HTTPError as exc:
            exc.close()
            raise HttpFailure(method, path, exc.code) from exc
        except (OSError, http.client.HTTPException) as exc:
            raise ApiError(f"{method} {path}: Omnigent connection failed") from exc

    def request(self, method, path, body=None, timeout=IO_TIMEOUT):
        deadline = time.monotonic() + timeout
        with self.open(method, path, body, timeout) as response:
            data = bytearray()
            while True:
                if time.monotonic() >= deadline:
                    raise ApiError(f"{method} {path}: response timed out")
                chunk = response.read1(min(65536, MAX_BODY + 1 - len(data)))
                if not chunk:
                    break
                data.extend(chunk)
                if len(data) > MAX_BODY:
                    raise ApiError(f"{method} {path}: response exceeds byte limit")
            if not data and response.status == 204:
                return {}
        try:
            return json.loads(data)
        except (ValueError, RecursionError) as exc:
            raise ApiError(f"{method} {path}: invalid JSON response") from exc


def collection(response, *keys):
    if isinstance(response, dict):
        for key in keys:
            if key in response:
                response = response[key]
                break
    if not isinstance(response, list) or any(not isinstance(row, dict) for row in response):
        raise ApiError(f"invalid {keys[0]} list response")
    return response


def discover_host(client, selected):
    hosts = collection(client.request("GET", "/v1/hosts"), "hosts", "data")
    online = [row for row in hosts if row.get("status") == "online" or (
        "status" not in row and row.get("online") is True)]
    if selected is not None:
        atom(selected, "host id")
        candidates = [row for row in online if row.get("host_id", row.get("id")) == selected]
    else:
        local = os.uname().nodename.lower()
        names = {local, local.split(".")[0]}
        candidates = [row for row in online if any(
            isinstance(row.get(key), str) and (
                row[key].lower() in names or row[key].lower().split(".")[0] in names)
            for key in ("hostname", "name"))]
        if not candidates:
            candidates = [row for row in online if row.get("sandbox_provider") is None]
    if len(candidates) != 1:
        raise ApiError("could not select one online Omnigent host; set --host-id or FM_OMNIGENT_HOST")
    return atom(candidates[0].get("host_id", candidates[0].get("id")), "host id")


def discover_agents(client, harnesses):
    response = client.request("GET", "/v1/agents?limit=1000")
    if isinstance(response, dict) and response.get("has_more"):
        raise ApiError("Omnigent agent catalog exceeds discovery limit")
    agents = collection(response, "agents", "data")
    resolved = {}
    for harness in harnesses:
        native = f"{harness}-native"
        matches = [row for row in agents if row.get("builtin") is not False
                   and (row.get("harness") == native or row.get("name") == f"{native}-ui")]
        if len(matches) != 1:
            raise ApiError(f"expected one built-in {native} agent")
        resolved[harness] = atom(matches[0].get("agent_id", matches[0].get("id")), "agent id")
    return resolved


def claude_account(args, state_file):
    if args.account is None and args.claude_config_dir is None:
        return None
    if args.harness != "claude":
        raise ApiError("Claude account options require --harness claude")
    if args.account is not None:
        if not ACCOUNT.fullmatch(args.account):
            raise ApiError("invalid Claude account name")
        return args.account

    requested = Path(args.claude_config_dir).expanduser().resolve()
    config_path = state_file.parent / "omnigent/config/config.yaml"
    # Parse the generated block mapping. Refuse unknown/custom YAML syntax
    # when it cannot prove which provider owns the selected config directory.
    try:
        config = read_text(config_path)
    except FileNotFoundError:
        config = ""
    provider = None
    matched = []
    provider_indent = 0
    in_providers = False
    for line in config.splitlines():
        indent = len(line) - len(line.lstrip(" "))
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if not indent:
            in_providers = stripped == "providers:"
            provider = None
        if not in_providers or not indent:
            continue
        key = re.fullmatch(r"""['"]?claude-([a-z0-9]+(?:-[a-z0-9]+)*)['"]?:\s*(?:#.*)?""", stripped)
        if key:
            provider, provider_indent = key.group(1), indent
        elif provider and indent <= provider_indent:
            provider = None
        elif provider and stripped.startswith("CLAUDE_CONFIG_DIR:"):
            raw = stripped.split(":", 1)[1].strip()
            if raw.startswith('"'):
                value, end = json.JSONDecoder().raw_decode(raw)
                trailing = raw[end:].strip()
                if trailing and not trailing.startswith("#"):
                    raise ApiError("invalid quoted Claude config directory")
            elif raw.startswith("'"):
                match = re.match(r"'((?:[^']|'')*)'(?:\s+#.*)?$", raw)
                if not match:
                    raise ApiError("invalid quoted Claude config directory")
                value = match.group(1).replace("''", "'")
            else:
                value = re.split(r"\s+#", raw, maxsplit=1)[0]
            if value and Path(value).expanduser().resolve() == requested:
                matched.append(provider)
    if len(matched) == 1:
        return matched[0]
    if not matched and requested == (Path.home() / ".claude").resolve():
        return None
    raise ApiError("selected Claude config directory must match exactly one claude-<name> provider")


def session_snapshot(client, path, session, timeout=IO_TIMEOUT):
    try:
        value = object_value(client.request("GET", path + SNAPSHOT_QUERY, timeout=timeout), "session")
    except HttpFailure as exc:
        if exc.code == 404:
            return None
        raise
    if value.get("id", value.get("session_id")) != session:
        raise ApiError("session snapshot identity mismatch")
    return value


def project_state(snapshot):
    status = snapshot.get("status") if snapshot is not None else "not-found"
    ended = snapshot.get("native_terminal_ended_at") if snapshot is not None else None
    state = None
    if status == "not-found" or status == "failed" or ended is not None:
        state = "dead"
    elif status == "running":
        state = "busy"
    elif status == "waiting":
        state = "busy" if snapshot.get("background_agents") else "idle"
    elif status == "idle":
        state = "idle"
    if state is None:
        raise ApiError("unrecognized Omnigent session status")
    snapshot = snapshot or {}
    pending = {key: snapshot.get(key, []) for key in ("pending_elicitations", "pending_inputs")}
    if any(not isinstance(value, list) for value in pending.values()):
        raise ApiError("invalid Omnigent session pending input list")
    return dict(alive=state != "dead", state=state, raw_status=status,
                runner_id=snapshot.get("runner_id"), ended_at=ended, **pending)


def event(client, path, kind, data):
    result = object_value(client.request("POST", path + "/events", {"type": kind, "data": data}), "event")
    if result.get("denied") is True or result.get("accepted") is False:
        raise HttpFailure("POST", path + "/events (denied)", 403)
    if result.get("disconnected") is True:
        raise HttpFailure("POST", path + "/events (disconnected)", 409)
    if not isinstance(result.get("queued"), bool) and result.get("accepted") is not True:
        raise ApiError("event acknowledgement is missing or invalid")
    return result


def require_send_ready(client, path, session, timeout):
    deadline = time.monotonic() + timeout
    while True:
        snapshot = session_snapshot(client, path, session)
        if not project_state(snapshot)["alive"] or snapshot.get("archived") is True:
            raise ApiError("cannot send to an ended or archived Omnigent session")
        if snapshot.get("terminal_pending") is not True and snapshot.get("runner_online") is not False:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ApiError("Omnigent session owner did not become ready for input")
        time.sleep(min(0.2, remaining))


def readable_text(item):
    # Session items include tool payloads and terminal data. Capture the
    # conversation's text parts and skip structured or binary content.
    if item.get("type") not in ("message", "user_message", "assistant_message", "text"):
        return
    body = item.get("data", item)
    if not isinstance(body, dict):
        raise ApiError("invalid conversation item")
    content = body.get("content", body.get("text", []))
    if isinstance(content, str):
        yield content
    elif isinstance(content, list):
        for part in content:
            if isinstance(part, dict) and part.get("type") in ("input_text", "output_text", "text"):
                if isinstance(part.get("text"), str):
                    yield part["text"]


def capture(client, path, session, limit):
    path += "/items"
    query = "?order=desc&limit=100"
    lines = []
    cursors = set()
    # Read latest items first. A tool-heavy turn can occupy a full page
    # without containing any conversation text.
    for _ in range(10):
        try:
            value = client.request("GET", path + query)
        except HttpFailure as exc:
            if exc.code != 404 or cursors:
                raise
            path = f"/v1/conversations/{session}/items"
            value = client.request("GET", path + query)
        # An unpaginated response is in conversation order.
        items = collection(value, "items", "data")
        if isinstance(value, dict) and "has_more" in value:
            items = list(reversed(items))
        page = [line for item in items for content in readable_text(item)
                for line in content.splitlines()]
        lines = page + lines
        if len(lines) >= limit or not isinstance(value, dict) or not value.get("has_more"):
            break
        cursor = atom(value.get("last_id"), "conversation item cursor")
        if cursor in cursors:
            raise ApiError("conversation item cursor did not advance")
        cursors.add(cursor)
        query = f"?order=desc&limit=100&after={cursor}"
    return "".join(line + "\n" for line in lines[-limit:])


def wait_transition(client, path, session, timeout):
    deadline = time.monotonic() + timeout
    state = project_state(session_snapshot(client, path, session))
    if state["raw_status"] == "running" and state["alive"] and timeout > 0:
        # Use one bounded SSE connection as a wake signal. Snapshot reads
        # confirm each wake and handle older servers without the stream.
        try:
            with client.open("GET", path + "/stream", timeout=min(timeout, 1),
                             accept="text/event-stream") as stream:
                if stream.headers.get_content_type() == "text/event-stream":
                    data = b""
                    while time.monotonic() < deadline and len(data) < 65536:
                        chunk = stream.read1(4096)
                        if not chunk:
                            break
                        data += chunk
                        if any(line.startswith(b"data:") for line in data.splitlines()):
                            break
        except (ApiError, OSError, http.client.HTTPException):
            pass
        while state["alive"] and state["raw_status"] == "running":
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            state = project_state(session_snapshot(client, path, session, min(IO_TIMEOUT, remaining)))
            if state["alive"] and state["raw_status"] == "running":
                time.sleep(max(0, min(0.2, deadline - time.monotonic())))
    timed_out = state["alive"] and state["raw_status"] == "running"
    return dict(state, timed_out=timed_out, transitioned=not timed_out)


def stopped(snapshot, acknowledged_runner=None):
    state = project_state(snapshot)
    if not state["alive"]:
        return True
    return bool(acknowledged_runner and state["runner_id"] == acknowledged_runner
                and state["raw_status"] == "idle" and snapshot.get("runner_online") is False
                and snapshot.get("active_response_id") is None)


def confirm_stop(client, path, session, acknowledged_runner):
    deadline = time.monotonic() + 2
    while True:
        snapshot = session_snapshot(client, path, session)
        if stopped(snapshot, acknowledged_runner) or time.monotonic() >= deadline:
            return snapshot
        time.sleep(0.15)


def stop_session(client, path, session, archive):
    snapshot = session_snapshot(client, path, session)
    if snapshot is not None and not stopped(snapshot):
        runner = snapshot.get("runner_id")
        acknowledged = None
        try:
            receipt = event(client, path, "stop_session", {})
            if receipt.get("queued") is False and snapshot.get("runner_online") is True:
                acknowledged = runner
            snapshot = confirm_stop(client, path, session, acknowledged)
        except HttpFailure as exc:
            if exc.code not in (404, 409, 410, 503):
                raise
        except (ApiError, OSError, http.client.HTTPException):
            # The request may have landed. Read back before the owner stop.
            snapshot = session_snapshot(client, path, session)
        if not stopped(snapshot, acknowledged):
            try:
                receipt = object_value(client.request("POST", path + "/stop-owner", {}), "stop-owner")
            except HttpFailure as exc:
                if exc.code != 404:
                    raise
                receipt = {}
            acknowledged = runner if receipt.get("stopped") is True else None
            snapshot = confirm_stop(client, path, session, acknowledged)
        if not stopped(snapshot, acknowledged):
            raise ApiError("Omnigent owner stop could not be confirmed")
    if archive and snapshot is not None and snapshot.get("archived") is not True:
        client.request("PATCH", path, {"archived": True})
        snapshot = session_snapshot(client, path, session)
        if snapshot is not None and snapshot.get("archived") is not True:
            raise ApiError("Omnigent archive could not be confirmed")
    return {"archived": snapshot is not None and snapshot.get("archived") is True,
            "session_id": session, "stopped": True}


def validate_idle_timeout(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        raise ApiError("idle timeout must be a finite non-negative number of seconds")
    return int(value) if float(value).is_integer() else float(value)


def validate_message_text(text, text_file):
    content = text if text is not None else read_text(Path(text_file), MAX_INPUT)
    if not content or "\x00" in content or len(content.encode()) > MAX_INPUT:
        raise ApiError("message must be nonempty UTF-8 text within the byte limit")
    return content


def create_session(client, args, state_file, host, agent):
    workspace = Path(args.workspace).expanduser().resolve()
    if not workspace.is_dir():
        raise ApiError("workspace must be an existing directory")
    labels = {}
    for label in args.label or []:
        key, sep, value = label.partition("=")
        if not sep or not re.fullmatch(r"[A-Za-z0-9_.:-]+", key) or key in labels:
            raise ApiError("labels must be unique key=value pairs")
        labels[key] = value
    idle_timeout = validate_idle_timeout(args.idle_timeout_s) if args.idle_timeout_s is not None else None
    initial_input = None
    if args.initial_input is not None or args.initial_input_file is not None:
        text = validate_message_text(args.initial_input, args.initial_input_file)
        initial_input = {
            "type": "message",
            "data": {"role": "user", "content": [{"type": "input_text", "text": text}]},
        }
    launch = {"agent_id": agent, "host_id": host, "workspace": str(workspace)}
    optional = {"title": args.title, "labels": labels or None, "model_override": args.model,
                "reasoning_effort": args.effort, "account": claude_account(args, state_file),
                "permission_mode": args.permission_mode, "terminal_launch_args": args.launch_arg,
                "idle_timeout_s": idle_timeout, "initial_input": initial_input}
    launch.update((key, value) for key, value in optional.items() if value is not None)
    result = object_value(client.request("POST", "/v1/sessions", launch), "session-create")
    session = atom(result.get("id", result.get("session_id")), "created session id")
    # The session starts on the provider. Verify its binding before the
    # caller can deliver a work brief or assume the selected account is in use.
    required = ("host_id", "workspace", "account") if "account" in launch else ("host_id", "workspace")
    if any(key not in result for key in required):
        result.update(session_snapshot(client, f"/v1/sessions/{session}", session) or {})
    for key in required:
        if result.get(key) != launch[key]:
            raise ApiError(f"created session {session} did not confirm the requested {key}")
    if "agent_id" in result and result["agent_id"] != agent:
        raise ApiError(f"created session {session} reports a different agent_id")
    status = result.get("status")
    if not isinstance(status, str) or not ATOM.fullmatch(status):
        raise ApiError(f"created session {session} has no valid status")
    return dict(session_id=session, server_url=client.server, host_id=host, agent_id=agent, status=status)


def execute(args):
    state_file = Path(args.serve_state).expanduser() if args.serve_state else (
        Path.home() / ".agents/state/observation/serve/serve.json")
    server = args.server if args.server is not None else os.environ.get("FM_OMNIGENT_SERVER")
    if server is None:
        state = object_value(json.loads(read_text(state_file)), "serve state")
        if state.get("state") != "running":
            raise ApiError("Omnigent serve state must be running")
        server = state.get("server_url")
    client = Client(server)
    if args.command in ("status", "session-create"):
        host = args.host_id if args.host_id is not None else os.environ.get("FM_OMNIGENT_HOST")
        if args.command == "status":
            info = object_value(client.request("GET", "/v1/info"), "server info")
            if not info:
                raise ApiError("empty Omnigent server info")
        host = discover_host(client, host)
        agents = discover_agents(client, (args.harness,) if args.harness else HARNESS)
        if args.command == "status":
            status = dict(agents=agents, host_id=host, server_url=client.server, info=info)
            if args.claude_config_dir is not None:
                status["account"] = claude_account(args, state_file)
            return status
        return create_session(client, args, state_file, host, agents[args.harness])

    session = atom(args.session, "session id")
    path = f"/v1/sessions/{session}"
    if args.command == "probe":
        return project_state(session_snapshot(client, path, session))
    if args.command == "wait-transition":
        if not 0 <= args.timeout <= 300:
            raise ApiError("timeout must be between 0 and 300 seconds")
        return wait_transition(client, path, session, args.timeout)
    if args.command == "capture":
        if not 1 <= args.lines <= 10000:
            raise ApiError("lines must be between 1 and 10000")
        return capture(client, path, session, args.lines)
    if args.command == "stop":
        return stop_session(client, path, session, args.archive)
    if args.command == "interrupt":
        return event(client, path, "interrupt", {})
    content = validate_message_text(args.text, args.text_file)
    if not 0 <= args.wait_ready <= 60:
        raise ApiError("readiness timeout must be between 0 and 60 seconds")
    require_send_ready(client, path, session, args.wait_ready)
    try:
        return event(client, path, "message", {
            "role": "user", "content": [{"type": "input_text", "text": content}],
        })
    except HttpFailure as exc:
        if 400 <= exc.code < 500:
            raise
        raise DeliveryUnknown(str(exc)) from exc
    except (ApiError, OSError, http.client.HTTPException) as exc:
        raise DeliveryUnknown(str(exc)) from exc


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    subcommands = parser.add_subparsers(dest="command", required=True)
    for command in ("status", "session-create", "send", "interrupt", "probe",
                    "capture", "wait-transition", "stop"):
        sub = subcommands.add_parser(command, allow_abbrev=False)
        for cli in (parser, sub) if command == "status" else (sub,):
            cli.add_argument("--server", default=argparse.SUPPRESS)
            cli.add_argument("--serve-state", default=argparse.SUPPRESS)
            cli.add_argument("--host-id", default=argparse.SUPPRESS)
        if command in ("status", "session-create"):
            sub.add_argument("--harness", choices=HARNESS, required=command != "status")
        else:
            sub.add_argument("--session", required=True)
        if command == "status":
            sub.add_argument("--claude-config-dir")
            sub.set_defaults(account=None)
        if command == "session-create":
            sub.add_argument("--workspace", required=True)
            sub.add_argument("--title")
            sub.add_argument("--model")
            sub.add_argument("--effort")
            account = sub.add_mutually_exclusive_group()
            account.add_argument("--account")
            account.add_argument("--claude-config-dir")
            sub.add_argument("--permission-mode")
            sub.add_argument("--label", action="append")
            sub.add_argument("--launch-arg", action="append")
            sub.add_argument("--idle-timeout-s", type=float, metavar="SECONDS")
            initial = sub.add_mutually_exclusive_group()
            initial.add_argument("--initial-input")
            initial.add_argument("--initial-input-file")
        if command == "send":
            message = sub.add_mutually_exclusive_group(required=True)
            message.add_argument("--text")
            message.add_argument("--text-file")
            sub.add_argument("--wait-ready", type=float, default=0, metavar="SECONDS")
        if command == "capture":
            sub.add_argument("--lines", type=int, default=40)
        if command == "wait-transition":
            sub.add_argument("--timeout", type=float, required=True)
        if command == "stop":
            sub.add_argument("--archive", action="store_true")
    argv = []
    arguments = iter(sys.argv[1:])
    for argument in arguments:
        if argument == "--launch-arg":
            value = next(arguments, None)
            if value is None:
                parser.error("--launch-arg requires a value")
            argument = f"--launch-arg={value}"
        argv.append(argument)
    return parser.parse_args(argv, namespace=argparse.Namespace(server=None, serve_state=None, host_id=None))


def main():
    try:
        result = execute(parse_args())
        sys.stdout.write(result if isinstance(result, str) else canonical(result))
    except DeliveryUnknown as exc:
        print(f"error: Omnigent message delivery unconfirmed: {exc}", file=sys.stderr)
        return 7
    except (ValueError, OSError, http.client.HTTPException, RecursionError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
