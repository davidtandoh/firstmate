import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

REPORT = Path(sys.argv.pop(1))
DAY = "2026-01-01"
SID = "ab" * 16


class CollectorTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.out = self.root / "output"
        self.db = self.root / "chat.db"
        self.ssh = self.root / "ssh"
        self.ssh.write_text("#!/bin/sh\nprintf 'TOKEN=invisible\n' >&2\nexit 255\n")
        self.ssh.chmod(0o700)
        self.env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}")
        self.secrets = (
            "phrase with spaces", "short-value", "bearer-value", "sk-short", "ghp_short",
            "github_pat_short", "os_v2_short", "AIzaShort", "abcdef0123456789" * 3,
            "YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXo=", "header with space",
        )
        command = (
            "grep '/tmp/build/input[0]' CUSTOM_PASSWORD='phrase with spaces' "
            "OMNIGENT_RELAY_TOKEN=short-value -H 'Authorization: Bearer bearer-value' "
            + " ".join(self.secrets[3:10])
            + ' -H "X-TOKEN: header with space"'
            + " suffix" * 90
        )
        reason = "Cannot establish the target workspace for this operation."
        with sqlite3.connect(self.db) as db:
            db.executescript("""
                CREATE TABLE conversation_items (workspace_id, conversation_id, type, created_at, position, data);
                CREATE TABLE conversations (workspace_id, id, title, agent_id);
                CREATE TABLE omnigent_conversation_metadata (workspace_id, id, sub_agent_name, host_id);
                CREATE TABLE hosts (workspace_id, host_id, name);
                CREATE TABLE agents (workspace_id, id, name);
                INSERT INTO hosts VALUES (1, 3, 'fixture-host');
                INSERT INTO agents VALUES (1, 4, 'claude-native');
            """)
            session = bytes.fromhex(SID)
            db.execute("INSERT INTO conversations VALUES (1, ?, 'Build desk', 4)", (session,))
            db.execute("INSERT INTO omnigent_conversation_metadata VALUES (1, ?, NULL, 3)", (session,))
            rows = [
                (1, 2, -1, 1, {"call_id": "a", "name": "Bash", "arguments": json.dumps({"command": command})}),
                (2, 2, 0, 2, {"call_id": "a", "name": "Wrong", "arguments": {"command": "wrong workspace"}}),
                (1, 3, 0, 3, {"call_id": "a", "output": "PreToolUse:Bash hook error: " + reason}),
                (1, 3, 1, 4, {"call_id": "missing", "output": [{"type": "text", "text": "Blocked by policy"}]}),
                (1, 3, 2, 5, {"call_id": "ordinary", "output": "A manual mentions Blocked by policy only"}),
                (1, 3, 86400, 6, {"call_id": "next", "output": "Blocked by policy"}),
                (1, 2, 0, 7, {"call_id": "a", "name": "Wrong", "arguments": {"command": "later call"}}),
            ]
            db.executemany("INSERT INTO conversation_items VALUES (?, ?, ?, ?, ?, ?)", [
                (ws, session, kind, 1767225600 + offset, pos, json.dumps(data))
                for ws, kind, offset, pos, data in rows
            ])
        server = self.root / "logs/server"
        runner = self.root / "logs/runner"
        server.mkdir(parents=True)
        runner.mkdir()
        (server / "server-20251231-235959-000000.log").write_text(
            f"INFO  12-31 23:59:59.999 routes: policy_eval_verdict: session={SID} phase=tool_call action=deny policy=older reason='Old' tool=Bash\n"
            f"INFO  01-01 00:00:01.000 routes: policy_eval_verdict: session={SID} policy_workspace=None phase=tool_call action=deny policy=protected_scope_guard reason='{reason}' tool=Bash\n"
            f"INFO  01-01 00:00:02.000 routes: policy_eval_verdict: session={SID} phase=tool_call action=ask policy=p reason='secret: value' tool=Bash\n"
            f"INFO  01-01 00:00:03.000 routes: policy_eval_verdict: session={SID} phase=user_prompt_submit action=deny policy=p reason='Not a call' tool=None\n"
        )
        self.runner = runner / f"runner-{SID}-20260101-000000-000000.log"
        self.runner.write_text(
            f"WARNING  01-01 00:00:04.000 bridge: policy_eval_relay_failure: session={SID} hook_event=PreToolUse attempts=4 last_error='ConnectTimeout'; falling back to fail-closed\n"
            f"WARNING  01-01 00:00:05.000 bridge: policy_eval_relay_failure: session={SID} hook_event=PostToolUse attempts=2 last_error='ConnectTimeout'; falling back to fail-closed\n"
            "WARNING  01-01 00:00:06.000 bridge: policy-eval proxy forward failed: ConnectError\n"
        )

    def run_report(self, *args):
        return subprocess.run(
            [sys.executable, REPORT, "--date", DAY, "--data-dir", self.root, "--output-root",
             self.out, "--remote-host", "fixture-k8", *args],
            env=self.env, capture_output=True, text=True,
        )

    def records(self):
        return [json.loads(line) for line in (self.out / f"{DAY}.jsonl").read_text().splitlines()]

    def test_sources_history_join_and_redaction(self):
        before = self.db.read_bytes()
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.db.read_bytes(), before)
        rows = self.records()
        self.assertCountEqual([r["source"] for r in rows], ["server_log", "history", "runner_log"] * 2)
        history = [r for r in rows if r["source"] == "history"]
        self.assertEqual(history[0]["session_id"], SID)
        self.assertEqual((history[0]["session_title"], history[0]["agent"], history[0]["host"]),
                         ("Build desk", "claude-native", "fixture-host"))
        self.assertTrue(history[0]["command"].startswith("grep "))
        self.assertEqual(len(history[0]["command"]), 500)
        self.assertIsNone(history[1]["command"])
        self.assertEqual(sum(r["outcome"] == "prompted" for r in rows), 2)
        written = "".join(p.read_text() for p in self.out.iterdir()) + run.stdout + run.stderr
        for secret in (*self.secrets, "OMNIGENT_RELAY_TOKEN", "invisible"):
            self.assertNotIn(secret, written)

    def test_remote_degradation_summary_and_rerun(self):
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("warning: remote runner logs unavailable", run.stderr)
        summary = (self.out / f"{DAY}.md").read_text()
        for value in ("Total observations** 6", "Build desk", "Top 10 command shapes",
                      "Suggested setup changes", "possible guard false positive", "&lt;path&gt;"):
            self.assertIn(value, summary)
        original = self.records()
        self.assertEqual(self.run_report().returncode, 0)
        self.assertEqual(self.records(), original)
        self.runner.write_text("")
        self.assertEqual(self.run_report().returncode, 0)
        self.assertEqual(len(self.records()), 4)

    def test_remote_proxy_and_half_open_window(self):
        self.ssh.write_text(
            f"#!/bin/sh\nprintf '%s\\000%s\\n' '/remote/runner-{SID}-20260101-000000.log' "
            "'WARNING  01-01 00:00:06.000 bridge: policy-eval proxy forward failed: ConnectError'\n"
        )
        run = self.run_report("--since", DAY + "T00:00:06Z", "--until", DAY + "T00:00:07Z")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertCountEqual([r["host"] for r in self.records()], ["fixture-k8", os.uname().nodename])
        self.assertTrue(all(r["session_id"] == SID for r in self.records()))

    def test_missing_database_does_not_create_it_or_replace_reports(self):
        self.assertEqual(self.run_report().returncode, 0)
        original = self.records()
        self.db.unlink()
        self.assertNotEqual(self.run_report().returncode, 0)
        self.assertFalse(self.db.exists())
        self.assertEqual(self.records(), original)


if __name__ == "__main__":
    unittest.main()
