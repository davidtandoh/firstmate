# Keep the synthetic SQLite and SSH fixtures in Python so the shell wrapper only runs the tests.
import hashlib
import json
import os
from pathlib import Path
import runpy
import shlex
import stat
import sqlite3
import subprocess
import sys
import tempfile
from time import perf_counter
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
        self.env.update(TZ="UTC", HOME=str(self.root), FM_HOME=str(self.root), SSH_ARGS=str(self.root / "ssh-args"))
        self.remote = ("--remote-host", "fixture-k8", "--remote-runner-dir", "/remote/space ; ignored",
                       "--remote-log-timezone", "UTC")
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
                (1, 3, 5, 8, {"call_id": "other", "output": "PreToolUse:Bash hook error: formatter crashed"}),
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
             self.out, *args],
            env=self.env, capture_output=True, text=True,
        )

    def records(self, name=DAY):
        return [json.loads(line) for line in (self.out / f"{name}.jsonl").read_text().splitlines()]

    def test_approval_events_pair_across_files_and_keep_denial_counts(self):
        directory = self.root / "logs/server"
        session = SID
        params = {"policy_name": "claude_native_permission", "tool_name": "Bash",
                  "cwd": "/fixture/projects/sample-wt/one/sub", "permission_mode": "default",
                  "content_preview": 'Bash({"command":"git status --short"})'}
        def approval(offset, kind, identifier, **fields):
            return {"ts": f"{DAY}T00:00:{offset:02}Z", "conversation_id": session,
                    "event": {"type": f"response.elicitation_{kind}", "elicitation_id": identifier,
                              **fields}}

        events = [
            approval(1, "request", "elicit_a", params=params),
            approval(2, "request", "elicit_a", params=params),
            approval(4, "request", "elicit_b", params=params),
            approval(8, "request", "elicit_c", params={
                "policy_name": "fixture_ask", "phase": "tool_call",
                "content_preview": json.dumps({"name": "Bash", "arguments":
                                               {"command": "curl --token syntheticApprovalSecret"}}),
                "cwd": "/fixture/scratchpad"}),
        ]
        replies = [
            approval(12, "resolved", "elicit_b", action="accept"),
            approval(6, "resolved", "elicit_a", action="accept"),
            approval(7, "resolved", "elicit_a"),
            approval(9, "resolved", "elicit_c", reason="timeout"),
        ]
        with sqlite3.connect(self.db) as db:
            db.execute("ALTER TABLE omnigent_conversation_metadata ADD COLUMN workspace")
            db.execute("UPDATE omnigent_conversation_metadata SET workspace = '/fixture/projects/sample-wt/one'")
        for name, rows in (("requests-sse.jsonl", events), ("replies-sse.jsonl", replies)):
            (directory / name).write_text("".join(json.dumps(row) + "\n" for row in rows))
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        approvals = sorted((r for r in self.records() if r.get("kind") == "approval_prompt"),
                           key=lambda r: r["ts"])
        self.assertEqual([(r["outcome"], r["wait_seconds"]) for r in approvals],
                         [("approved", 5.0), ("approved", 8.0), ("timed out", 1.0)])
        self.assertEqual((approvals[0]["cwd_class"], approvals[0]["session_title"], approvals[0]["agent"]),
                         ("own worktree", "Build desk", "claude-native"))
        self.assertEqual(approvals[2]["cwd_class"], "scratchpad")
        self.assertEqual(approvals[2]["command_shape"], "curl --token [REDACTED]")
        summary = (self.out / f"{DAY}.md").read_text()
        self.assertIn("Total observations** 6", summary)
        self.assertIn("Bash(git status --short)", summary)
        self.assertIn("| 13.000 | 5.000 | 8.000 |", summary)
        self.assertNotIn("syntheticApprovalSecret", summary + json.dumps(approvals))

    def test_claude_transcripts_require_explicit_user_decisions(self):
        directory = self.root / ".claude-fixture/projects/example/subagents"
        directory.mkdir(parents=True)
        native_sid = "12345678-0000-0000-0000-000000000001"
        cwd = "/fixture/projects/sample-wt/one"
        entries = [{"type": "custom-title", "sessionId": native_sid, "customTitle": "Native desk"}]
        scenarios = [
            ("git rev-parse HEAD", "user_temporary", "accept"),
            ("git rev-parse HEAD", "user_reject", "reject"),
            ("git push origin branch", "user_permanent", "accept"),
            ("rm -rf important", "user_temporary", "accept"),
            ("deploy preview", "user_temporary", "accept"),
            ("aws s3 ls", "user_temporary", "accept"),
            ("cat ~/.aws/credentials", "user_temporary", "accept"),
            ("git status", "config", "accept"),
            ("git status", "hook", "reject"),
            ("git status ; echo API_TOKEN=fixtureTranscriptSecret", "user_abort", "reject"),
        ]
        for idx, (command, source, decision) in enumerate(scenarios):
            call_id = f"toolu_{idx}"
            entries.extend([
                {"type": "assistant", "sessionId": native_sid, "cwd": cwd,
                 "timestamp": f"{DAY}T00:00:01Z",
                 "message": {"content": [{"type": "tool_use", "id": call_id,
                                          "name": "Bash", "input": {"command": command}}]}},
                {"type": "user", "sessionId": native_sid, "cwd": cwd,
                 "timestamp": f"{DAY}T00:00:12Z",
                 "permissionDecision": {"source": source, "decision": decision},
                 "message": {"content": [{"type": "tool_result", "tool_use_id": call_id}]}},
            ])
        for filename in ("agent-fixture.jsonl", "duplicate.jsonl"):
            (directory / filename).write_text("".join(json.dumps(row) + "\n" for row in entries))
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        rows = [r for r in self.records() if r.get("source") == "claude_transcript"]
        self.assertCountEqual([r["outcome"] for r in rows], ["approved"] * 6 + ["denied", "unknown"])
        self.assertTrue(all(r["session_title"] == "Native desk" and r["harness"] == "claude"
                            and r["wait_seconds"] is None and r["timestamp_basis"] == "tool_call" for r in rows))
        summary = (self.out / f"{DAY}.md").read_text()
        self.assertIn("Claude transcripts=partial", summary)
        self.assertIn("No class qualified.", summary)
        self.assertNotIn("fixtureTranscriptSecret", summary + json.dumps(rows))

    def test_partial_debug_capture_and_remote_owner_stream(self):
        debug = self.root / "logs/server/fixture-sse.jsonl"
        debug.write_text(json.dumps({"ts": DAY + "T00:00:03Z", "conversation_id": SID,
                                     "event": "response.elicitation_request", "attrs": {}}) + "\n")
        capture = self.root / "remote.jsonl"
        child = "ef" * 16
        request = {"type": "response.elicitation_request", "elicitation_id": "elicit_remote",
                   "params": {"policy_name": "fixture_ask", "phase": "tool_call",
                              "content_preview": '{"name":"Bash","arguments":{"command":"pwd"}}'}}
        resolved = {"type": "response.elicitation_resolved", "elicitation_id": "elicit_remote",
                    "reason": "unanswered"}
        body = [
            (DAY + "T00:00:01Z", SID,
             {**request, "params": {**request["params"], "target_session_id": child}}),
            (DAY + "T00:00:02Z", child, request),
            ("2026-01-02T00:00:01Z", child, resolved),
        ]
        capture.write_text("".join(json.dumps({"ts": ts, "conversation_id": sid, "event": event}) + "\n"
                                   for ts, sid, event in body))
        self.ssh.write_text(
            "#!/bin/sh\nfor arg do command=$arg; done\n"
            "case \"$command\" in\n"
            "  *approvals.jsonl*) printf '\\000file\\n'; "
            "while IFS= read -r line; do printf 'fixture-approvals.jsonl\\000%s\\n' \"$line\"; done "
            "< \"$HOME/remote.jsonl\";;\n"
            "esac\n"
        )
        run = self.run_report(*self.remote, "--remote-approval-event-dir", "/remote/approvals")
        self.assertEqual(run.returncode, 0, run.stderr)
        summary = (self.out / f"{DAY}.md").read_text()
        self.assertIn("local approval events=partial", summary)
        self.assertIn("remote approval events=complete", summary)
        rows = [r for r in self.records() if r.get("kind") == "approval_prompt"]
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertEqual((row["session_id"], row["host"], row["outcome"], row["wait_seconds"]),
                         (child, "fixture-k8", "unknown", None))
        self.assertIn("1 entries in local approval events lack usable approval data", run.stderr)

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
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("warning: remote runner logs unavailable", run.stderr)
        summary = (self.out / f"{DAY}.md").read_text()
        for value in ("Total observations** 6", "Build desk", "Top 10 command shapes",
                      "Suggested setup changes", "possible guard false positive", "&lt;path&gt;"):
            self.assertIn(value, summary)
        original = self.records()
        self.assertEqual(self.run_report(*self.remote).returncode, 0)
        self.assertEqual(self.records(), original)
        self.runner.write_text("")
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 1)
        self.assertIn("less source coverage", run.stderr)
        self.assertEqual(len(self.records()), 6)


    def test_review_secret_shapes_and_mode(self):
        samples = (
            ("gh auth login --token fakeLogin", "fakeLogin"),
            ("mysql --password fakePass -h db", "fakePass"),
            ("gh secret set API_TOKEN --body fakeBody", "fakeBody"),
            ("gh secret set API_TOKEN -b fakeShortBody", "fakeShortBody"),
            ("gh secret set API_TOKEN -b'fakeAttachedBody'", "fakeAttachedBody"),
            ("docker login -u user -p 'fake Docker Pass' registry", "fake Docker Pass"),
            ("(docker login -p fakeParenLogin r)", "fakeParenLogin"),
            ("DOCKER_CONFIG=d docker login -p fakeDockerConfig r", "fakeDockerConfig"),
            ("podman login -p fakePodman registry", "fakePodman"),
            ("helm registry login -p fakeHelm registry", "fakeHelm"),
            ("az login -u principal -p fakeAzure", "fakeAzure"),
            ("sshpass -p fakeSsh ssh host", "fakeSsh"),
            ("redis-cli -a fakeRedis ping", "fakeRedis"),
            ("openssl enc -k fakeOpenSSL", "fakeOpenSSL"),
            ("openssl enc -pass pass:fakeOpenSSLSource", "fakeOpenSSLSource"),
            ("openssl enc -passin pass:fakePassIn", "fakePassIn"),
            ("openssl enc -passout pass:fakePassOut", "fakePassOut"),
            ("htpasswd -b file user fakeHtpasswd", "fakeHtpasswd"),
            ("htpasswd -bc file user fakeHtpasswdBc", "fakeHtpasswdBc"),
            ("htpasswd -cb file user fakeHtpasswdCb", "fakeHtpasswdCb"),
            ("htpasswd -nb user fakeHtpasswdNb", "fakeHtpasswdNb"),
            ("htpasswd -Bbn user fakeHtpasswdBbn", "fakeHtpasswdBbn"),
            ("client --pass fakeLongFlag", "fakeLongFlag"),
            ("MYSQL_PWD=fakePwd mysql", "fakePwd"),
            ("TOKEN fakeBareToken", "fakeBareToken"),
            ("token fakeLowerToken", "fakeLowerToken"),
            ("ToKeN fakeMixedToken", "fakeMixedToken"),
            ('curl -H "Cookie: session=fakeCookie; other=fakeCookie2" host', "fakeCookie"),
            ("curl -b 'session=fakeCookieShort' host", "fakeCookieShort"),
            ("curl --cookie 'sid=fakeCookieLong' host", "fakeCookieLong"),
            ("Set-Cookie: sid=fakeSetCookie", "fakeSetCookie"),
            ("aws configure set aws_secret_access_key fakeAws", "fakeAws"),
            ("aws configure set default.aws_secret_access_key fakeDefaultAws", "fakeDefaultAws"),
            ("nerdctl login -p fakeNerdctl registry", "fakeNerdctl"),
            ("skopeo login -p fakeSkopeo registry", "fakeSkopeo"),
            ("crane auth login -p fakeCrane registry", "fakeCrane"),
            ("smbclient -U user%fakeSmb //host/share", "fakeSmb"),
            ("vault login fakeVault", "fakeVault"),
            ("curl -uuser:fakeAttachedUser host", "fakeAttachedUser"),
            ("hf_fakebytes", "hf_fakebytes"),
            ("npm_fakebytes", "npm_fakebytes"),
            ("glptt-fakebytes", "glptt-fakebytes"),
            ("git clone https://fakeUser:fakeUrlPass@example.test/x", "fakeUser:fakeUrlPass"),
            ("curl -u fakeAdmin:fakeCurl https://example.test", "fakeAdmin:fakeCurl"),
            ("curl -H 'Authorization: Basic dXNlcjpwYXNz'", "dXNlcjpwYXNz"),
            ("Authorization: token fakeAuth", "fakeAuth"),
            ("Authorization: Custom fakeCustom", "fakeCustom"),
            (r'curl -d "{\"api_key\":\"fakeJson\"}"', "fakeJson"),
            (r'curl -d "{\"api_key\":\"prefix\\\"fakeEscapedTail\"}"', "fakeEscapedTail"),
            ("mysql -pfakeMysql", "fakeMysql"),
            ("docker exec c mysql -pFakeDockerExec", "FakeDockerExec"),
            ("kubectl exec pod -- mysql -uroot -pFakeKubectl", "FakeKubectl"),
            ("ssh db 'mysql -pFakeSshMysql'", "FakeSshMysql"),
            ("bash -c 'mysql -pFakeBashMysql'", "FakeBashMysql"),
            ("VAR=x mysql -pFakeEnvMysql", "FakeEnvMysql"),
            ("(mysql -pFakeParenMysql)", "FakeParenMysql"),
            ("mysqladmin -pFakeMysqladmin status", "FakeMysqladmin"),
            ("7z x -pFake7z archive.7z", "Fake7z"),
            ("mysql -h db -pFakeShape", "FakeShape"),
            ("PASSWD=fakeEnv", "fakeEnv"),
            ("DB_CREDENTIALS=fakeCreds", "fakeCreds"),
            ("glpat-AbCdEfGhIjKlMnOpQrSt", "glpat-AbCdEfGhIjKlMnOpQrSt"),
            ("xoxb-ExampleFake123", "xoxb-ExampleFake123"),
            ("AKIAIOSFODNN7EXAMPLE", "AKIAIOSFODNN7EXAMPLE"),
            ("password fakePlain", "fakePlain"),
            ("--password='fakeConcat'fakeSuffix", "fakeSuffix"),
        )
        public = ("find . -print -path ./x -prune -perm 600", "openssl pkey -pubout",
                  "ssh -p 22 host", "mkdir -p dir", "mysql db ; find . -print",
                  "find . -name mysql -print", "sort --key 2 f", "docker run -u 1000:1000 img",
                  "export PWD=/tmp", "TOKEN IS MISSING")
        path = "/Users/example/workspace/firstmate/data/blocked"
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE conversations SET title = 'password fakeTitle'")
            sid = bytes.fromhex(SID)
            for idx, command in enumerate([command for command, _ in samples] + list(public), 20):
                prefix = "" if command.startswith(("docker exec", "kubectl exec", "ssh db", "bash -c", "VAR=x", "(mysql")) else "bin/fm-task-inbox.sh ; "
                arguments = {"command": f"{prefix}{command} ; ls {path}"}
                db.executemany("INSERT INTO conversation_items VALUES (1, ?, ?, 1767225620, ?, ?)", [
                    (sid, 2, idx * 2, json.dumps({"call_id": str(idx), "name": "Bash", "arguments": arguments})),
                    (sid, 3, idx * 2 + 1, json.dumps({"call_id": str(idx), "output": f"Blocked by policy: {command}"})),
                ])
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        written = "".join(p.read_text() for p in self.out.iterdir()) + run.stdout + run.stderr
        for secret in (*[secret for _, secret in samples], "fakeTitle"):
            with self.subTest(secret=secret):
                self.assertTrue(secret not in written, "synthetic credential leaked")
        self.assertTrue(any(r["command"].startswith("bin/fm-task-inbox.sh ") and path in r["command"]
                            for r in self.records() if r["command"]))
        commands = {r["command"] for r in self.records()}
        self.assertIn("bin/fm-task-inbox.sh ; export PWD=/tmp ; ls " + path, commands)
        for command in public:
            self.assertIn(f"bin/fm-task-inbox.sh ; {command} ; ls {path}", commands)
        self.assertIn("bin/fm-task-inbox.sh ; mysql -h db -p[REDACTED] ; ls " + path, commands)
        self.assertIn("ssh db 'mysql -p[REDACTED]' ; ls " + path, commands)
        self.assertIn("bash -c 'mysql -p[REDACTED]' ; ls " + path, commands)
        self.assertIn("bin/fm-task-inbox.sh ; Set-Cookie: sid=[REDACTED] ; ls " + path, commands)
        self.assertIn("Blocked by policy: TOKEN IS MISSING", {r["reason"] for r in self.records()})
        for suffix in ("jsonl", "md"):
            self.assertEqual(stat.S_IMODE((self.out / f"{DAY}.{suffix}").stat().st_mode), 0o600)

    def fake_remote_record(self, day, timestamp):
        self.ssh.write_text(
            "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$SSH_ARGS\"\n"
            f"printf '%s\\000%s\\n' '/remote/runner-{SID}-{day}-000000.log' "
            f"'WARNING  {timestamp} bridge: policy-eval proxy forward failed: ConnectError'\n"
        )

    def test_remote_proxy_and_half_open_window(self):
        self.assertEqual(self.run_report().returncode, 0)
        original = self.records()
        self.fake_remote_record("20260101", "01-01 00:00:06.000")
        run = self.run_report(*self.remote, "--since", DAY + "T00:00:06Z", "--until", DAY + "T00:00:07Z")
        self.assertEqual(run.returncode, 0, run.stderr)
        custom = next(p.stem for p in self.out.glob("*.jsonl") if p.stem != DAY)
        self.assertCountEqual([r["host"] for r in self.records(custom)], ["fixture-k8", os.uname().nodename])
        self.assertTrue(all(r["session_id"] == SID for r in self.records(custom)))
        self.assertEqual(self.records(), original)
        argv = (self.root / "ssh-args").read_text().splitlines()
        for option in ("-a", "ForwardAgent=no", "ControlMaster=no", "ControlPath=none", "PermitLocalCommand=no",
                       "StrictHostKeyChecking=yes", "BatchMode=yes", "UpdateHostKeys=no", "ClearAllForwardings=yes",
                       "-x", "-T"):
            self.assertIn(option, argv)
        self.assertEqual(argv[-3:-1], ["--", "fixture-k8"])
        probe, scan = argv[-1].split("; exec ", 1)
        self.assertIn("find /dev/null -newermt @1767139206", probe)
        command = shlex.split(scan)
        self.assertEqual(command[:9], ["find", self.remote[3], "-type", "f", "-name", "runner-*.log",
                                       "-newermt", "@1767139206", "-exec"])
        self.assertEqual(command[9:11], ["sh", "-c"])
        self.assertEqual(shlex.split(command[11].split("; ", 1)[1])[:8], ["grep", "-HZ", "-e", "policy_eval_relay_failure:",
                                                        "-e", "policy-eval proxy forward failed:", "--", "$@"])
        self.assertEqual(command[-3:], ["sh", "{}", "+"])

    def test_summer_local_and_explicit_remote_zone(self):
        self.env["TZ"] = "Europe/London"
        self.runner.with_name(f"runner-{SID}-20260702-000000.log").write_text(
            "WARNING  07-02 00:30:00.000 bridge: policy-eval proxy forward failed: ConnectError\n"
            "WARNING  07-02 01:30:00.000 bridge: policy-eval proxy forward failed: ConnectError\n"
        )
        self.fake_remote_record("20260701", "07-01 23:30:00.000")
        run = self.run_report("--date", "2026-07-01", *self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual([r["ts"] for r in self.records("2026-07-01")], ["2026-07-01T23:30:00.000Z"] * 2)

    def test_coverage_refuses_degraded_replace_and_force_allows_it(self):
        self.ssh.write_text("#!/bin/sh\nexit 0\n")
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        before = {p.name: p.read_bytes() for p in self.out.iterdir()}
        self.ssh.write_text("#!/bin/sh\nexit 255\n")
        run = self.run_report(*self.remote)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("less source coverage", run.stderr)
        self.assertEqual({p.name: p.read_bytes() for p in self.out.iterdir()}, before)
        self.assertEqual(self.run_report(*self.remote, "--force").returncode, 0)
        self.assertIn("remote runner logs unavailable", (self.out / f"{DAY}.md").read_text())

    def test_timeout_missing_logs_and_unparsed_lines(self):
        self.ssh.write_text("#!/bin/sh\nexec sleep 30\n")
        self.runner.parent.rename(self.root / "runner-removed")
        server = self.root / "logs/server"
        (server / "server-unrecognized.log").write_text("INFO  01-01 00:00:01 routes: policy_eval_verdict:\n")
        (server / "server-20260101-000000.log").write_text(
            f"INFO  01-01 00:00:01 routes: policy_eval_verdict: session={SID} phase=tool_call "
            "action=deny policy=p reason='reason' tool=Bash command='new field'\n"
        )
        run = self.run_report(*self.remote, "--remote-timeout", "0.2")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("remote runner logs timed out", run.stderr)
        self.assertIn("local runner logs unavailable", run.stderr)
        self.assertIn("2 server verdict lines unparsed", run.stderr)

    def test_file_coverage_counts_even_without_policy_events(self):
        server = self.root / "logs/server/server-empty.log"
        runner = self.runner.parent / "runner-empty.log"
        server.touch()
        runner.touch()
        self.ssh.write_text("#!/bin/sh\nprintf '\\000file\\n\\000file\\n'\n")
        self.assertEqual(self.run_report(*self.remote).returncode, 0)
        summary = self.out / f"{DAY}.md"
        self.assertIn("Events seen: server=2, history=2, local runner=2, remote runner=0.", summary.read_text())
        server.unlink()
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("Files seen: server=1, history=1, local runner=2, remote runner=2.", summary.read_text())
        runner.unlink()
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.ssh.write_text("#!/bin/sh\nprintf '\\000file\\n'\n")
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("remote runner=1.", summary.read_text())

    def test_old_date_coverage_uses_in_window_event_counts(self):
        self.assertEqual(self.run_report().returncode, 0)
        summary = self.out / f"{DAY}.md"
        initial = summary.read_text()
        self.assertIn("Events seen: server=2, history=2, local runner=2, remote runner=0.", initial)
        server_dir = self.root / "logs/server"
        retained = server_dir / "server-20251231-235959-000000.log"
        retained.unlink()
        for index in range(3):
            later = server_dir / f"server-2026010{index + 2}-000000-000000.log"
            later.write_text(
                f"INFO  01-02 00:00:01.000 routes: policy_eval_verdict: session={SID} "
                "phase=tool_call action=deny policy=p reason='Outside window' tool=Bash\n"
            )
        run = self.run_report()
        self.assertEqual(run.returncode, 1)
        self.assertIn("less source coverage", run.stderr)
        self.assertEqual(summary.read_text(), initial)

    def test_legacy_report_requires_force(self):
        self.assertEqual(self.run_report().returncode, 0)
        summary = self.out / f"{DAY}.md"
        legacy = "# Blocked tool-call report for 2026-01-01 UTC\n\n**Total observations** 6\n"
        summary.write_text(legacy)
        run = self.run_report()
        self.assertEqual(run.returncode, 1)
        self.assertIn("--force", run.stderr)
        self.assertEqual(summary.read_text(), legacy)
        self.assertEqual(self.run_report("--force").returncode, 0)

    def test_recovers_summary_after_final_rename_fails(self):
        self.assertEqual(self.run_report().returncode, 0)
        summary = self.out / f"{DAY}.md"
        jsonl = self.out / f"{DAY}.jsonl"
        initial = summary.read_bytes(), jsonl.read_bytes()
        extra = self.runner.parent / f"runner-{SID}-20260101-000001.log"
        extra.write_text(self.runner.read_text())
        fail_summary_rename = """
import os, runpy, sys
replace = os.replace
def fail_summary(source, destination):
    if str(destination).endswith('.md'):
        raise OSError('injected rename failure')
    replace(source, destination)
os.replace = fail_summary
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name='__main__')
"""
        run = subprocess.run(
            [sys.executable, "-c", fail_summary_rename, REPORT, "--date", DAY,
             "--data-dir", self.root, "--output-root", self.out],
            env=self.env, capture_output=True, text=True,
        )
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertEqual(summary.read_bytes(), initial[0])
        committed_rows = jsonl.read_bytes()
        self.assertNotEqual(committed_rows, initial[1])
        extra.unlink()
        run = self.run_report()
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("less source coverage", run.stderr)
        self.assertEqual(jsonl.read_bytes(), committed_rows)
        self.assertIn(hashlib.sha256(committed_rows).hexdigest(), summary.read_text())
        self.assertIn("local runner=2", summary.read_text())
        self.assertCountEqual(self.out.iterdir(), [jsonl, summary])

    def test_remote_find_without_newermt_warns(self):
        find = self.root / "find"
        find.write_text("#!/bin/sh\nexit 1\n")
        find.chmod(0o700)
        self.ssh.write_text('#!/bin/sh\nfor arg do command=$arg; done\nexec sh -c "$command"\n')
        run = self.run_report(*self.remote)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("remote find does not support -newermt", run.stderr)
        self.assertIn("remote runner=unavailable", (self.out / f"{DAY}.md").read_text())

    def test_unreadable_file_preserves_other_local_events(self):
        broken = self.runner.parent / "runner-20260101-000010.log"
        broken.symlink_to("missing-target")
        run = self.run_report()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("1 unreadable local runner log files", run.stderr)
        self.assertIn("local runner=partial", (self.out / f"{DAY}.md").read_text())
        self.assertEqual(sum(r["source"] == "runner_log" for r in self.records()), 2)

    def test_default_output_uses_firstmate_home_and_skips_ssh(self):
        self.fake_remote_record("20260101", "01-01 00:00:06.000")
        run = subprocess.run([sys.executable, REPORT, "--date", DAY, "--data-dir", self.root],
                             env=self.env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertTrue((self.root / "data/blocked-tool-calls" / f"{DAY}.jsonl").is_file())
        self.assertFalse((self.root / "ssh-args").exists())

    def test_remote_requires_explicit_absolute_path_and_zone(self):
        self.fake_remote_record("20260101", "01-01 00:00:06.000")
        for args in (self.remote[:4], ("--remote-host", "fixture-k8", "--remote-runner-dir",
                                        "-invalid", "--remote-log-timezone", "UTC")):
            with self.subTest(args=args):
                run = self.run_report(*args)
                self.assertEqual(run.returncode, 2, run.stderr)
        self.assertFalse((self.root / "ssh-args").exists())
        self.assertFalse(self.out.exists())

    def test_missing_database_does_not_create_it_or_replace_reports(self):
        self.assertEqual(self.run_report().returncode, 0)
        original = self.records()
        self.db.unlink()
        self.assertNotEqual(self.run_report().returncode, 0)
        self.assertFalse(self.db.exists())
        self.assertEqual(self.records(), original)


class RedactionTest(unittest.TestCase):
    def test_quoted_secrets_after_unreliable_shell_syntax(self):
        redact = runpy.run_path(str(REPORT))["redact"]
        samples = (
            "# don't leak\nexport TOKEN='a b'",
            "# don't leak\nmysql -p'a b'",
            "# don't leak\ndocker login -p 'a b' registry",
            "# don't leak\ncurl -u 'user:a b' host",
            "# don't leak\ngh secret set X --body 'a b'",
            "cat <<EOF\nit's\nEOF\nmysql -p'a b'",
            "echo stray' ; export TOKEN='a b'",
            'echo "unterminated ; export API_KEY="a b"',
        )
        for sample in samples:
            for shell in (True, False):
                with self.subTest(sample=sample, shell=shell):
                    result = redact(sample, shell=shell)
                    self.assertIn("[REDACTED]", result)
                    self.assertNotIn("a b", result)

    def test_large_inputs_redact_within_two_seconds(self):
        redact = runpy.run_path(str(REPORT))["redact"]
        samples = (
            ("attached password flags", " ".join(f"-p{i}x" for i in range(12600)), "-p[REDACTED]"),
            ("JSON heredoc", "cat <<EOF\n{\n" + "".join(f'  "key": "value{i}",\n' for i in range(1450))
             + "}\nEOF", '"key": [REDACTED]'),
        )
        for name, sample, redacted in samples:
            with self.subTest(name=name):
                start = perf_counter()
                result = redact(sample, 500, shell=True)
                elapsed = perf_counter() - start
                print(f"{name} ({len(sample):,} bytes): {elapsed:.6f} s", flush=True)
                self.assertLess(elapsed, 2)
                self.assertEqual(len(result), 500)
                self.assertIn(redacted, result)

    def test_enclosing_quotes_keep_only_unattached_suffixes(self):
        redact = runpy.run_path(str(REPORT))["redact"]
        self.assertEqual(redact("bash -c 'mysql -psecret with spaces' ; ls", shell=True),
                         "bash -c 'mysql -p[REDACTED]' ; ls")
        self.assertEqual(redact("bash -c 'mysql -psecret'joined ; ls", shell=True),
                         "bash -c 'mysql -p[REDACTED] ; ls")

    def test_redaction_budget_discards_unscanned_text(self):
        redact = runpy.run_path(str(REPORT))["redact"]
        self.assertEqual(redact("echo" + " " * 4000 + "omitted", 500, shell=True), "echo")


if __name__ == "__main__":
    unittest.main()
