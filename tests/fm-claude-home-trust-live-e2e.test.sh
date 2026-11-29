#!/usr/bin/env bash
# Token-free real Claude guard for the account-scoped additional-directory
# trust record. Synthetic stores and a private HOME; no real account changes,
# no prompt submission, and no interaction with the trust dialog.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_live_gate default-on FM_CLAUDE_HOME_TRUST_LIVE_E2E claude python3 git
TMP_ROOT=$(fm_test_tmproot fm-claude-home-trust-live)
python3 - "$ROOT" "$TMP_ROOT" <<'PY'
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time

repo, scratch = map(Path, sys.argv[1:])
scratch = scratch.resolve()
version = subprocess.check_output(['claude', '--version'], text=True).strip()
ansi = re.compile(r'\x1b\][^\x07]*(?:\x07)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b[78]')

for selector in ('ordinary', 'directory'):
    for trusted in (False, True):
        case = scratch / '{}-{}'.format(selector, trusted)
        user, launch, home, account = (case / name for name in ('user', 'launch', 'home', 'account'))
        for folder in (user, launch, home, account):
            folder.mkdir(parents=True)
        for folder in (launch, home):
            subprocess.run(['git', 'init', '-q', str(folder)], check=True)
        channel = home / 'state' / 'operational-inbox'
        channel.mkdir(parents=True)
        config = user / '.claude' if selector == 'ordinary' else account
        config.mkdir(exist_ok=True)
        (config / 'settings.json').write_text(json.dumps({'apiKeyHelper': 'echo sk-ant-fm-synthetic'}))
        store = user / '.claude.json' if selector == 'ordinary' else account / '.claude.json'
        store.write_text(json.dumps({'hasCompletedOnboarding': True, 'theme': 'dark', 'projects': {
            str(launch): {'hasTrustDialogAccepted': True}, str(home): {'hasTrustDialogAccepted': trusted}}}))
        env = dict(HOME=str(user), PATH=os.environ['PATH'], TERM='xterm-256color',
                   DISABLE_AUTOUPDATER='1', CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC='1')
        entry = 'ordinary'
        if selector == 'directory':
            env['CLAUDE_CONFIG_DIR'] = str(account)
            entry = str(account)
        check = subprocess.run(['bash', str(repo / 'bin/fm-claude-home-trust.sh'), '--account', entry, '--json'],
                               env=dict(env, FM_HOME=str(home)), capture_output=True, text=True)
        assert (check.returncode == 0) == trusted, '{}: {}'.format(version, check.stdout)
        assert json.loads(check.stdout)['state'] == ('trusted' if trusted else 'untrusted')
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 50, 180, 0, 0))
        worker = subprocess.Popen(['claude', '--add-dir', str(channel)], cwd=str(launch), env=env,
                                  stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
        os.close(slave)
        output = b''
        text = ''
        try:
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                if select.select([master], [], [], .2)[0]:
                    try:
                        output += os.read(master, 65536)
                    except OSError:
                        break
                    text = ' '.join(ansi.sub(' ', output.decode('utf-8', 'replace')).split())
                    ready = 'Claude Code v' in text and '❯' in text and any(hint in text for hint in ('for shortcuts', 'shift+tab to cycle', 'for agents'))
                    if ('Adding a new directory:' in text and 'No, exit' in text) or ready:
                        break
            if trusted:
                assert 'Adding a new directory:' not in text and ready, '{} {}: trusted account did not reach composer: {}'.format(version, selector, text[-2000:])
            else:
                assert 'Adding a new directory:' in text and str(home) in text and 'No, exit' in text, '{} {}: missing account home trust did not produce the expected repository dialog: {}'.format(version, selector, text[-2000:])
            print('ok - {} {} home trust={}: {}'.format(version, selector, str(trusted).lower(), 'composer reached' if trusted else 'additional-directory repository trust prompt'))
        finally:
            os.killpg(worker.pid, signal.SIGTERM)
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(worker.pid, signal.SIGKILL)
                worker.wait()
            os.close(master)
PY
