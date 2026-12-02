#!/usr/bin/env bash
# Read-only, offline setup check. Bash 3.2; Python is also needed by the installer.
command -v python3 >/dev/null 2>&1 || { printf '✗ python3 — install Python 3.9+ (INSTALL.md, step 1)\n'; exit 1; }
exec python3 -B - <<'PY'
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys

home = Path.home()
failed = False
roles = ('planner', 'implementer-simple', 'implementer', 'implementer-sensitive', 'reviewer')
def report(ready, label, action, optional=False):
    # Optional components print ⚠ when missing and never fail the check.
    global failed
    mark = '✓ ' if ready else ('⚠ ' if optional else '✗ ')
    print(mark + label + ('' if ready else ' — ' + action), flush=True)
    failed = failed or not (ready or optional)

def read_command(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None

report(sys.version_info >= (3, 9), 'Python 3.9+', 'See INSTALL.md, step 1')
for tool in ('git', 'claude', 'codex', 'herdr', 'jq'):
    if tool == 'codex':
        report(bool(shutil.which(tool)), tool + ' on PATH', 'Optional: only for Codex dispatch; see INSTALL.md, step 2', optional=True)
    else:
        report(bool(shutil.which(tool)), tool + ' on PATH', 'Install it or fix PATH; see INSTALL.md, step 1')
for runtime in ('claude', 'codex'):
    cache = home / ('.' + runtime) / 'plugins/cache'
    found = any(p.is_file() for p in cache.glob('*/superpowers/*/skills/using-superpowers/SKILL.md'))
    report(found, 'Superpowers files detectable for ' + runtime,
           ('Optional: only for Codex dispatch; ' if runtime == 'codex' else '') + 'Install/enable the plugin; see INSTALL.md, step 2',
           optional=runtime == 'codex')

if platform.system() == 'Darwin':
    major = platform.mac_ver()[0].split('.')[0]
    report(major.isdigit() and int(major) >= 14, 'macOS 14+', 'Upgrade macOS to use Hook Me Up')
    doctor = home / 'Applications/Hook Me Up.app/Contents/MacOS/hook-me-up-setup'
    result = read_command(str(doctor), 'doctor') if os.access(doctor, os.X_OK) else None
    report(result is not None and result.returncode == 0, 'Hook Me Up doctor', 'Run its doctor directly; see INSTALL.md, step 3')
else:
    print('⚠ Hook Me Up skipped: requires macOS 14+; methodology checks continue')

skill = home / '.codex/skills/skad-squad'
target = skill.resolve()
checkout = target.parents[3] if len(target.parents) > 3 else target
package = checkout / 'methodology/skad-squad'
links = [(home / ('.' + runtime) / 'skills/skad-squad', package / 'skills/skad-squad') for runtime in ('claude', 'codex')]
for destination, source, files in (
    ('.claude/agents', 'agents', [r + '.md' for r in roles]),
    ('.config/skad-squad/.codex/agents', 'codex/agents', [r.replace('-', '_') + '.toml' for r in roles]),
    ('.config/skad-squad/templates', 'herdr/templates', ['ss-' + r + '.md' for r in roles]),
):
    links += [(home / destination / name, package / source / name) for name in files]
temporary = ('/tmp/', '/private/tmp/', '/var/tmp/', '/private/var/tmp/', '/var/folders/', '/private/var/folders/')
stable = (checkout / '.git').is_dir() and not str(checkout).startswith(temporary)
linked = stable and all(link.is_symlink() and source.exists() and link.resolve() == source.resolve() for link, source in links)
report(linked, 'Methodology links (17, same stable checkout)', 'Run the methodology installer from a stable clone, not /tmp or a worktree')

templates = home / '.config/skad-squad/templates'
report(all((templates / ('ss-' + r + '.md')).is_file() for r in roles), 'Five ss-* templates readable', 'Run install.sh --only herdr after reviewing its dry-run')
legacy_line = 'Para trabajo de desarrollo usa la skill skad-squad; su triaje decide qué skills de Superpowers aplican.'
line = 'For development work use the skad-squad skill; its triage decides which Superpowers skills apply.'
for name in ('.claude/CLAUDE.md', '.codex/AGENTS.md'):
    try:
        lines = (home / name).read_text().splitlines()
    except OSError:
        lines = []
    outdated = legacy_line in lines
    action = ('Outdated Spanish line: replace it with the English line in INSTALL.md, step 5'
              if outdated else 'Ask permission to add the line in INSTALL.md, step 5')
    report(line in lines and not outdated, 'Precedence in ~/' + name, action)
result = read_command('herdr', 'status', 'server', '--json')
try:
    server = json.loads(result.stdout) if result and result.returncode == 0 else {}
    server = server.get('server', server)
    ready = server.get('status') == 'running' and server.get('compatible') in (True, 'yes')
except (ValueError, AttributeError):
    ready = False
report(ready, 'Herdr server running and compatible', 'Start Herdr (run `herdr` in a terminal); see INSTALL.md, step 6')
if shutil.which('herdr'):
    # The dispatch protocol is tested with herdr 0.8.x; other versions only warn.
    result = read_command('herdr', '--version')
    match = re.search(r'(\d+)\.(\d+)\.(\d+)', result.stdout if result and result.returncode == 0 else '')
    if not match:
        print('⚠ Herdr version unknown — the protocol is tested with 0.8.x; check `herdr --version`', flush=True)
    elif (int(match[1]), int(match[2])) == (0, 8):
        print('✓ Herdr ' + match[0] + ' (protocol tested with 0.8.x)', flush=True)
    else:
        print('⚠ Herdr ' + match[0] + ' is outside the tested 0.8.x range — dispatch may behave differently; '
              'see methodology/skad-squad/skills/skad-squad/references/herdr.md', flush=True)
print('Detection only: confirm `claude plugin list` and, if you use Codex, `codex plugin list` show Superpowers enabled; no login or agent was started.')
sys.exit(1 if failed else 0)
PY
