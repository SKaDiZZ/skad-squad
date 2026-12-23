#!/usr/bin/env bash
# Read-only, offline setup check. Bash 3.2; Python is also needed by the installer.
command -v python3 >/dev/null 2>&1 || { printf '✗ python3 — install Python 3.9+ (INSTALL.md, step 1)\n'; exit 1; }
exec python3 -B - "$0" <<'PY'
import json
import os
import platform
from pathlib import Path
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
    except (OSError, ValueError, subprocess.TimeoutExpired):  # ValueError: undecodable output
        return None

# Roles can also run in herdr-app, through its hc command: with it, Herdr is optional. Another program called hc
# does not count. Only --version: most other hc commands start a stopped core, and this check must change nothing.
result = read_command('hc', '--version')
hc = re.search(r'^hc (\d+)\.(\d+)\.(\d+)', result.stdout if result and result.returncode == 0 else '', re.M)
report(sys.version_info >= (3, 9), 'Python 3.9+', 'See INSTALL.md, step 1')
for tool in ('git', 'claude', 'codex', 'herdr', 'jq'):
    if tool == 'codex':
        report(bool(shutil.which(tool)), tool + ' on PATH', 'Optional: only for Codex dispatch; see INSTALL.md, step 2', optional=True)
    elif tool == 'herdr' and hc:
        report(bool(shutil.which(tool)), tool + ' on PATH', 'Optional: hc (herdr-app) is on PATH; needed only to run roles in Herdr; see INSTALL.md, step 5', optional=True)
    else:
        report(bool(shutil.which(tool)), tool + ' on PATH', 'Install it or fix PATH; see INSTALL.md, step 1')
# Planner and reviewer run Bash in Claude Code's OS sandbox; without it squad refuses to launch them.
result = read_command('uname', '-s')
system = result.stdout.strip() if result and result.returncode == 0 else platform.system()
# WSL reports Linux; its kernel release tells WSL1 ("4.4.0-…-Microsoft") from WSL2 ("…-microsoft-standard-WSL2").
# SKAD_SQUAD_PROC replaces /proc in tests.
proc = Path(os.environ.get('SKAD_SQUAD_PROC') or '/proc')
def read_text(path):
    try:
        return path.read_text()
    except OSError:
        return ''
kernel = (read_text(proc / 'sys/kernel/osrelease') or read_text(proc / 'version')).strip()
wsl = None
if system == 'Linux' and 'microsoft' in kernel.lower():
    wsl = 'WSL1' if re.search(r'-Microsoft\b', kernel) else 'WSL2'
if wsl == 'WSL1':
    report(False, 'WSL1 cannot run the sandbox for planner and reviewer',
           'upgrade the distro to WSL2 (wsl --set-version <distro> 2)')
elif wsl == 'WSL2':
    report(True, 'WSL2 (Claude Code sandboxes it as Linux)', '')
if system == 'Linux' and wsl != 'WSL1':
    report(bool(shutil.which('bwrap') and shutil.which('socat')), 'bubblewrap and socat on PATH (sandbox for planner and reviewer)',
           'Install them with consent (INSTALL.md, step 1); without them squad refuses to launch planner and reviewer')
    if shutil.which('bwrap'):
        result = read_command('bwrap', '--ro-bind', '/', '/', '--unshare-net', 'true')
        report(bool(result) and result.returncode == 0, 'bubblewrap can create a sandbox',
               'It fails, so unprivileged user namespaces look blocked (e.g. Ubuntu AppArmor); '
               'planner and reviewer cannot start until they are allowed; see INSTALL.md, step 1')
elif system == 'Darwin':
    report(bool(shutil.which('sandbox-exec')), 'sandbox-exec on PATH (sandbox for planner and reviewer)',
           'macOS ships /usr/bin/sandbox-exec; fix PATH, otherwise squad refuses to launch planner and reviewer')
else:
    report(False, 'Claude Code sandbox for planner and reviewer on ' + (system or 'this OS'),
           'Claude Code sandboxes only Linux and macOS, so squad refuses to launch planner and reviewer here')
# Planner and reviewer load user settings, whose sandbox lists merge into theirs.
try:
    user_settings = json.loads((home / '.claude/settings.json').read_text())
except (OSError, ValueError):
    user_settings = {}
def setting(path):
    value = user_settings
    for key in path.split('.'):
        value = value.get(key) if isinstance(value, dict) else None
    return value
widening = [key for key in ('sandbox.excludedCommands', 'sandbox.filesystem.allowWrite', 'sandbox.network.allowedDomains',
                            'sandbox.network.allowAllUnixSockets', 'sandbox.network.allowUnixSockets',
                            'sandbox.network.allowLocalBinding', 'sandbox.enableWeakerNestedSandbox',
                            'sandbox.network.httpProxyPort', 'sandbox.network.socksProxyPort',
                            'permissions.additionalDirectories', 'sandbox.allowNestedUserNamespaces',
                            'sandbox.enableWeakerNetworkIsolation', 'sandbox.network.allowMachLookup') if setting(key)]
report(not widening, 'User settings leave the planner and reviewer sandbox closed',
       'Optional: ~/.claude/settings.json sets ' + ', '.join(widening) + ', which also applies to the sandboxed planner '
       'and reviewer (they load user settings); see methodology/skad-squad/skills/skad-squad/references/sandbox.md',
       optional=True)
for runtime in ('claude', 'codex'):
    cache = home / ('.' + runtime) / 'plugins/cache'
    found = any(p.is_file() for p in cache.glob('*/superpowers/*/skills/using-superpowers/SKILL.md'))
    report(found, 'Superpowers files detectable for ' + runtime,
           ('Optional: only for Codex dispatch; ' if runtime == 'codex' else '') + 'Install/enable the plugin; see INSTALL.md, step 2',
           optional=runtime == 'codex')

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
if wsl:
    # Windows drives (/mnt/c, …) are slow from WSL and sit outside the Linux permissions model.
    # $0 names this script only when run from a file; on stdin (curl … | bash) it is just "bash".
    script = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    checkouts = {str(checkout)} | ({str(script.resolve().parent.parent)} if script and script.is_file() else set())
    for path in sorted(p for p in checkouts if re.match(r'/mnt/[A-Za-z]/', p + '/')):
        report(False, 'Checkout ' + path + ' is on a Windows drive',
               'Optional: it is slow from WSL and Windows-side files are outside the Linux permissions model; '
               'keep the clone in the Linux filesystem (e.g. ~/skad-squad) and reinstall from there', optional=True)

templates = home / '.config/skad-squad/templates'
report(all((templates / ('ss-' + r + '.md')).is_file() for r in roles), 'Five ss-* templates readable', 'Run install.sh --only herdr after reviewing its dry-run')
# Earlier recommended lines: Spanish, then English without the role exception.
legacy_lines = ('Para trabajo de desarrollo usa la skill skad-squad; su triaje decide qué skills de Superpowers aplican.',
                'For development work use the skad-squad skill; its triage decides which Superpowers skills apply.')
line = 'For development work use the skad-squad skill, unless the first message assigns a role; its triage decides which Superpowers skills apply.'
for name in ('.claude/CLAUDE.md', '.codex/AGENTS.md'):
    try:
        lines = (home / name).read_text().splitlines()
    except OSError:
        lines = []
    outdated = any(legacy in lines for legacy in legacy_lines)
    action = ('Outdated line: replace it with the current line in INSTALL.md, step 4 (it removes the old one)'
              if outdated else 'Ask permission to add the line in INSTALL.md, step 4')
    optional = name == '.codex/AGENTS.md' and not shutil.which('codex')
    report(line in lines and not outdated, 'Precedence in ~/' + name,
           ('Optional: only for Codex dispatch; ' if optional else '') + action, optional=optional)
result = read_command('herdr', 'status', 'server', '--json')
try:
    server = json.loads(result.stdout) if result and result.returncode == 0 else {}
    server = server.get('server', server)
    ready = server.get('status') == 'running' and server.get('compatible') in (True, 'yes')
except (ValueError, AttributeError):
    ready = False
report(ready, 'Herdr server running and compatible',
       ('Optional: hc (herdr-app) is on PATH; to run roles in Herdr, start it' if hc else 'Start Herdr')
       + ' (run `herdr` in a terminal); see INSTALL.md, step 5', optional=hc)
if shutil.which('herdr'):
    # The dispatch protocol is tested with herdr 0.8.x and 0.9.x; other versions only warn.
    result = read_command('herdr', '--version')
    match = re.search(r'(\d+)\.(\d+)\.(\d+)', result.stdout if result and result.returncode == 0 else '')
    if not match:
        print('⚠ Herdr version unknown — the protocol is tested with 0.8.x and 0.9.x; check `herdr --version`', flush=True)
    elif (int(match[1]), int(match[2])) in ((0, 8), (0, 9)):
        print('✓ Herdr ' + match[0] + ' (protocol tested with 0.8.x and 0.9.x)', flush=True)
    else:
        print('⚠ Herdr ' + match[0] + ' is outside the tested 0.8.x and 0.9.x range — dispatch may behave differently; '
              'see methodology/skad-squad/skills/skad-squad/references/herdr.md', flush=True)
if hc and (int(hc[1]), int(hc[2])) == (0, 1):
    print('✓ ' + hc[0] + ' (herdr-app, preview; protocol tested with 0.1.x)', flush=True)
elif hc:
    print('⚠ ' + hc[0] + ' is outside the tested 0.1.x range — dispatch may behave differently; '
          'see methodology/skad-squad/skills/skad-squad/references/hc.md', flush=True)
elif shutil.which('hc'):
    print('⚠ hc version unknown — not counted as herdr-app: `hc --version` must succeed and print `hc <version>`', flush=True)
print('Detection only: confirm `claude plugin list` and, if you use Codex, `codex plugin list` show Superpowers enabled; no login or agent was started.')
sys.exit(1 if failed else 0)
PY
