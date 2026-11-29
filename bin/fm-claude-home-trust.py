from __future__ import annotations

"""Read Claude's home trust record without changing the account store.

Usage: python3 fm-claude-home-trust.py --home PATH --account ordinary|PATH [--json]
Exit 0 means trusted; 1 means untrusted or unknown. Reads at most 16 MiB.
The store may be a vendor-managed symlink; inspect its resolved regular target.
No credential files or credential fields are inspected or emitted.
"""

import argparse
import json
import os
from pathlib import Path
import shlex

from fm_record_io import RecordError, canonical, read_regular


def inspect(home, account):
    if account != 'ordinary' and not Path(account).is_absolute():
        return 'unknown', 'relative account selector cannot be resolved before launch; use an absolute CLAUDE_CONFIG_DIR'
    store = Path(os.environ['HOME']) / '.claude.json' if account == 'ordinary' else Path(account) / '.claude.json'
    try:
        raw, _ = read_regular(store.resolve(strict=True), 16 * 1024 * 1024)
        root = json.loads(raw)
        if not isinstance(root, dict):
            raise ValueError()
        projects = root.get('projects', {})
        if not isinstance(projects, dict):
            raise ValueError()
        entry = projects.get(home, {})
        if not isinstance(entry, dict):
            raise ValueError()
        flag = entry.get('hasTrustDialogAccepted', False)
        if not isinstance(flag, bool):
            raise ValueError()
        return ('trusted', 'home trust recorded') if flag else ('untrusted', "this account hasn't trusted this home yet")
    except FileNotFoundError:
        return 'untrusted', 'trust store is missing'
    except (OSError, RuntimeError, RecordError):
        return 'unknown', 'trust store is unreadable, non-regular, or exceeds 16 MiB'
    except (ValueError, UnicodeError):
        return 'unknown', 'unexpected trust record; expected projects[home].hasTrustDialogAccepted boolean'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--home', required=True)
    parser.add_argument('--account', required=True)
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--raw-command', default='', help='inspect a raw launch\'s leading literal account assignment')
    args = parser.parse_args()
    home = str(Path(args.home).resolve(strict=True))
    if args.raw_command:
        # The raw launcher preserves leading assignments. Parse them as data,
        # never execute or expand a command while inspecting readiness.
        words = shlex.split(args.raw_command)
        assigned = False
        for word in words:
            if '=' not in word:
                break
            key, value = word.split('=', 1)
            if key == 'CLAUDE_CONFIG_DIR':
                if not value or any(char in value for char in '$`~'):
                    parser.error('raw CLAUDE_CONFIG_DIR must be a literal nonempty path for home trust inspection; use a canonical harness launch')
                args.account = value
                assigned = True
        if not assigned and any(word.startswith('CLAUDE_CONFIG_DIR=') for word in words):
            parser.error('raw account selector is not a leading literal assignment; use a canonical harness launch')
    state, reason = inspect(home, args.account)
    # An inherited selector must not silently turn the ordinary command into
    # another account. The command only unsets it; it never selects a directory.
    launch = 'env -u CLAUDE_CONFIG_DIR claude' if args.account == 'ordinary' else 'CLAUDE_CONFIG_DIR={} claude'.format(shlex.quote(args.account))
    command = 'cd {} && {}'.format(shlex.quote(home), launch)
    result = dict(account=args.account, command=command, home=home, reason=reason, state=state)
    if args.json:
        print(canonical(result), end='')
    else:
        action = '' if state == 'trusted' else '; run: {} ; accept the folder trust, then /exit'.format(command)
        print('CLAUDE_HOME_TRUST: {} account={} home={}: {}{}'.format(state, shlex.quote(args.account), shlex.quote(home), reason, action))
    return 0 if state == 'trusted' else 1


if __name__ == '__main__':
    raise SystemExit(main())
