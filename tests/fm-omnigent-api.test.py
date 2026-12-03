#!/usr/bin/env python3
from __future__ import annotations

import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest


API = Path(__file__).resolve().parents[1] / "bin/fm-omnigent-api.py"


class MockHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def request(self):
        path = self.path.partition("?")[0]
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        body = json.loads(body) if body else None
        server = self.server
        call = [self.command, path, body]
        server.calls.append(call)
        if server.log:
            with server.log.open("a") as log:
                log.write(json.dumps(call) + "\n")
        if path == "/v1/info":
            return self.reply({"version": "fixture"})
        if path == "/v1/hosts":
            return self.reply({"hosts": server.hosts})
        if path == "/v1/agents":
            return self.reply({"data": server.agents})
        if path == "/v1/sessions" and self.command == "POST":
            server.session = {
                "id": "conv-fixture", "status": "idle", "runner_id": "runner-1",
                "host_id": body["host_id"], "workspace": body["workspace"],
                "archived": False,
            }
            if "account" in body and not server.ignore_account:
                server.session["account"] = body["account"]
            return self.reply(server.session, 201)
        if path == "/v1/conversations/conv-fixture/items":
            return self.reply({"data": [{"type": "message", "content": [
                {"type": "output_text", "text": "first\nsecond"},
                {"type": "image", "text": "ignore"},
            ]}, {"type": "message", "data": {"content": "third"}}]})
        if not server.session or not (path == "/v1/sessions/conv-fixture" or path.startswith("/v1/sessions/conv-fixture/")):
            return self.reply({}, 404)
        action = path.rsplit("/", 1)[-1]
        stall_stop = server.stall_stop or (server.log and server.log.with_name("stall-stop").exists())
        if action == "events":
            event = body["type"]
            if event == "stop_session":
                if server.stop_conflict:
                    return self.reply({}, 409)
                if not stall_stop:
                    server.session.update(native_terminal_ended_at=123, status="idle")
            if event == "message":
                if server.reject_send:
                    return self.reply({"denied": True, "queued": False})
                server.session["status"] = "running"
            if event == "interrupt":
                server.session["status"] = "waiting"
            return self.reply({"queued": event == "message"})
        if action == "stop-owner":
            if not stall_stop:
                server.session.update(native_terminal_ended_at=123, status="idle")
            return self.reply({"stopped": not stall_stop})
        if action == "items":
            return self.reply({}, 404)
        if action == "stream":
            server.session["status"] = "waiting"
            return self.reply(b'event: session.status\ndata: {"status":"waiting"}\n\n',
                              content_type="text/event-stream")
        if self.command == "PATCH":
            server.session.update(body)
        return self.reply(server.session)

    do_GET = do_POST = do_PATCH = request

    def reply(self, data, code=200, content_type="application/json"):
        payload = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        try:
            self.wfile.write(payload)
        except BrokenPipeError:
            pass


def mock_server(log=None):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockHandler)
    server.log = log
    server.calls = []
    server.session = {}
    server.hosts = [{"host_id": "h-1", "status": "online", "name": os.uname().nodename}]
    server.agents = [
        {"id": "ag-claude", "harness": "claude-native", "builtin": True},
        {"id": "ag-codex", "name": "codex-native-ui", "builtin": True},
    ]
    server.stop_conflict = server.stall_stop = server.reject_send = False
    server.ignore_account = False
    return server


def url(server):
    return f"http://127.0.0.1:{server.server_port}"


class ApiTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.server = mock_server()
        worker = threading.Thread(target=self.server.serve_forever, daemon=True)
        worker.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)
        self.serve = self.home / "serve.json"
        self.serve.write_text(json.dumps({"state": "running", "server_url": url(self.server)}))
        self.env = dict(os.environ, HOME=self.tmp.name)
        for key in ("FM_OMNIGENT_SERVER", "FM_OMNIGENT_HOST"):
            self.env.pop(key, None)

    def cli(self, *args, ok=True):
        result = subprocess.run(
            [sys.executable, str(API), "--serve-state", str(self.serve), *args],
            env=self.env, text=True, capture_output=True, timeout=20,
        )
        if ok:
            self.assertEqual(result.returncode, 0, result.stderr)
            if args[0] != "capture":
                data = json.loads(result.stdout)
                self.assertEqual(result.stdout, json.dumps(data, sort_keys=True, separators=(",", ":")) + "\n")
                return data
            return result.stdout
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(result.stdout, "")
        return result.stderr

    def create(self, *args):
        return self.cli("session-create", "--harness", "claude", "--workspace", str(self.home), *args)

    def session(self, command, *args, **kwargs):
        return self.cli(command, "--session", "conv-fixture", *args, **kwargs)

    def test_discovery_and_overrides(self):
        result = self.cli("status")
        self.assertEqual(result["agents"], {"claude": "ag-claude", "codex": "ag-codex"})
        self.server.hosts.append({"host_id": "remote", "status": "online", "name": "remote.example"})
        self.assertEqual(self.cli("status", "--harness", "codex")["host_id"], "h-1")
        self.env.update(FM_OMNIGENT_HOST="remote", FM_OMNIGENT_SERVER="http://127.0.0.1:1")
        self.assertEqual(self.cli("status", "--server", url(self.server))["host_id"], "remote")
        self.assertEqual(self.cli("status", "--server", url(self.server), "--host-id", "h-1")["host_id"], "h-1")
        self.assertIn("online", self.cli("status", "--server", url(self.server), "--host-id", "absent", ok=False))

    def test_create_and_account(self):
        config = self.home / "omnigent/config/config.yaml"
        config.parent.mkdir(parents=True)
        config.write_text('providers:\n  claude-work:\n    env:\n      CLAUDE_CONFIG_DIR: "~/.claude-work"\n')
        output = self.create("--claude-config-dir", str(self.home / ".claude-work"), "--title", "Worker",
                             "--model", "sonnet", "--effort", "high", "--permission-mode", "auto",
                             "--label", "task=one", "--launch-arg", "--debug")
        self.assertEqual(output, {"session_id": "conv-fixture", "server_url": url(self.server),
                                  "host_id": "h-1", "agent_id": "ag-claude", "status": "idle"})
        self.assertEqual(self.server.calls[-1][2], {
            "agent_id": "ag-claude", "host_id": "h-1", "workspace": str(self.home.resolve()),
            "title": "Worker", "model_override": "sonnet", "reasoning_effort": "high",
            "permission_mode": "auto", "labels": {"task": "one"},
            "terminal_launch_args": ["--debug"], "account": "work",
        })
        self.create("--account", "named")
        self.assertEqual(self.server.calls[-1][2]["account"], "named")
        self.server.ignore_account = True
        self.assertIn("did not confirm the requested account", self.cli(
            "session-create", "--harness", "claude", "--workspace", str(self.home),
            "--account", "named", ok=False))
        self.server.ignore_account = False
        self.cli("session-create", "--harness", "codex", "--workspace", str(self.home))
        self.assertEqual(self.server.calls[-1][2], {"agent_id": "ag-codex", "host_id": "h-1",
                                                  "workspace": str(self.home.resolve())})
        for args in [("--claude-config-dir", "/unknown"), ("--label", "bad"),
                     ("--label", "x=1", "--label", "x=2"), ("--account", "../../bad"),
                     ("--idle-timeout-s", "-1"), ("--idle-timeout-s", "nan"),
                     ("--idle-timeout-s", "inf"), ("--initial-input", "")]:
            count = sum(call[0] == "POST" for call in self.server.calls)
            self.assertIn("error:", self.cli(
                "session-create", "--harness", "claude", "--workspace", str(self.home), *args, ok=False))
            self.assertEqual(sum(call[0] == "POST" for call in self.server.calls), count)

    def test_create_idle_timeout_and_initial_input(self):
        self.create("--idle-timeout-s", "1800", "--initial-input", "Start task")
        self.assertEqual(self.server.calls[-1][2], {
            "agent_id": "ag-claude", "host_id": "h-1", "workspace": str(self.home.resolve()),
            "idle_timeout_s": 1800,
            "initial_input": {
                "type": "message",
                "data": {"role": "user", "content": [{"type": "input_text", "text": "Start task"}]},
            },
        })
        brief = self.home / "initial-brief.txt"
        brief.write_text("Line 1\nLine 2\n")
        self.create("--idle-timeout-s", "0", "--initial-input-file", str(brief))
        self.assertEqual(self.server.calls[-1][2]["idle_timeout_s"], 0)
        self.assertEqual(
            self.server.calls[-1][2]["initial_input"]["data"]["content"][0]["text"],
            "Line 1\nLine 2\n",
        )
        self.create("--idle-timeout-s", "12.5")
        self.assertEqual(self.server.calls[-1][2]["idle_timeout_s"], 12.5)

    def test_send_interrupt_probe_and_capture(self):
        self.assertEqual(self.session("probe")["raw_status"], "not-found")
        self.create()
        self.assertEqual(self.session("probe")["state"], "idle")
        message = self.home / "message"
        message.write_text("line one\nline two\n")
        self.session("send", "--text-file", str(message))
        self.assertEqual(self.server.calls[-1][2], {"type": "message", "data": {
            "role": "user", "content": [{"type": "input_text", "text": message.read_text()}]}})
        self.assertEqual(self.session("probe")["state"], "busy")
        self.session("interrupt")
        self.assertEqual(self.server.calls[-1][2], {"type": "interrupt", "data": {}})
        self.assertEqual(self.session("probe")["state"], "idle")
        self.server.session.update(background_agents=[{"id": "child"}], pending_inputs=[{"id": "input"}])
        snapshot = self.session("probe")
        self.assertEqual(snapshot["state"], "busy")
        self.assertEqual(snapshot["pending_inputs"], [{"id": "input"}])
        self.assertEqual(self.session("capture", "--lines", "2"), "second\nthird\n")
        self.server.reject_send = True
        self.assertIn("denied", self.session("send", "--text", "refuse", ok=False))
        self.server.session["status"] = "failed"
        self.assertFalse(self.session("probe")["alive"])

    def test_wait_and_stop(self):
        self.create()
        self.session("send", "--text", "start")
        result = self.session("wait-transition", "--timeout", "2")
        self.assertTrue(result["transitioned"])
        self.assertEqual(result["raw_status"], "waiting")
        self.assertIn(["GET", "/v1/sessions/conv-fixture/stream", None], self.server.calls)
        self.session("send", "--text", "start")
        self.assertTrue(self.session("wait-transition", "--timeout", "0")["timed_out"])
        self.server.stop_conflict = True
        self.session("stop", "--archive")
        self.assertIn(["POST", "/v1/sessions/conv-fixture/stop-owner", {}], self.server.calls)
        self.assertTrue(self.server.session["archived"])
        self.assertFalse(self.session("probe")["alive"])
        self.assertIn("ended or archived", self.session("send", "--text", "late", ok=False))
        self.assertEqual(self.server.calls[-1][0], "GET")
        self.create()
        self.server.stop_conflict = False
        self.session("stop")
        self.assertFalse(self.server.session["archived"])
        self.assertEqual(self.session("probe")["ended_at"], 123)

    def test_fail_closed(self):
        self.serve.write_text('{"state":"stopped"}')
        self.assertIn("running", self.cli("status", ok=False))
        self.env["FM_OMNIGENT_SERVER"] = url(self.server)
        self.assertIn("server URL", self.cli("status", "--server", "file:///tmp/file", ok=False))
        self.assertIn("session id", self.cli("probe", "--session", "../bogus", ok=False))
        self.server.agents = []
        self.assertIn("agent", self.cli("status", ok=False))
        self.server.session = {"id": "conv-fixture", "status": "surprise"}
        self.assertIn("status", self.session("probe", ok=False))
        self.server.session = {"id": "conv-fixture", "status": "idle"}
        self.server.stop_conflict = self.server.stall_stop = True
        self.assertIn("stop", self.session("stop", "--archive", ok=False))
        self.assertFalse(any(method == "PATCH" for method, _, _ in self.server.calls))


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "serve":
        with mock_server(Path(sys.argv[3])) as mock:
            Path(sys.argv[2]).write_text(url(mock))
            mock.serve_forever()
    else:
        unittest.main()
