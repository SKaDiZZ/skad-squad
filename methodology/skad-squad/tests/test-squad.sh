#!/usr/bin/env bash
# The squad helper against a fake herdr and a fake hc that record every call; never talks to a real one.
# The checks are split into parts that do not depend on each other. Without arguments every part runs, at the
# same time; `test-squad.sh verify races` runs only those. PARTS below has the names.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$root" "$0" "$@" <<'PY'
import atexit
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import resource
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

root = Path(sys.argv[1])
script = root / "skills/skad-squad/scripts/squad"
templates_dir = root / "herdr/templates"
template_prefix = "ss-"
roles = ("planner", "implementer-simple", "implementer", "implementer-sensitive", "reviewer")
PARTS = ("launch", "sandbox", "turns", "commands", "verify", "races", "hc-launch", "hc-turns")
itself, names = sys.argv[2], sys.argv[3:]
if set(names) - set(PARTS):
    sys.exit(f"usage: test-squad.sh [part...]; the parts are: {' '.join(PARTS)}")

if len(names) != 1:
    # One process per part, no more at a time than processors; results in the order of PARTS.
    def run_part(name):
        return subprocess.run(["bash", itself, name], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    failed = []
    with ThreadPoolExecutor(max_workers=max(2, os.cpu_count() or 2)) as workers:
        for name, part in [(name, workers.submit(run_part, name)) for name in PARTS if name in (names or PARTS)]:
            result = part.result()
            *lines, last = result.stdout.splitlines() or [""]
            complete = result.returncode == 0 and last == f"test-squad {name}: all checks pass"
            print("\n".join(lines if complete else [*lines, last]), flush=True)
            if not complete:
                failed.append(name)
                print(f"FAIL part {name}: failed, crashed or ran no checks (exit {result.returncode})", flush=True)
    if failed:
        sys.exit(1)
    print("test-squad: all checks pass")
    sys.exit()

checks, failures = [], []

def check(ok, message):
    print(("PASS " if ok else "FAIL ") + message)
    checks.append(message)
    if not ok:
        failures.append(message)
    return ok

# "meanwhile" in a scenario: on the first call of that kind, do something before answering, so a race has a
# fixed order without sleeps: run another whole squad command, or send a signal to this one.
MEANWHILE = r'''
import json, os, subprocess
def meanwhile(scenario, kind, first):
    event = scenario.get("meanwhile")
    if not event or event["on"] != kind or not first:
        return
    if "signal" in event:
        with open(event["pid_file"]) as handle:
            os.kill(int(handle.read()), event["signal"])
        return
    result = subprocess.run(event["argv"], env=event["env"], text=True, capture_output=True, timeout=60)
    with open(event["result"], "w") as handle:
        json.dump([result.returncode, result.stdout, result.stderr], handle)
'''

FAKE_HERDR = MEANWHILE + r'''
import json, os, sys
argv = sys.argv[1:]
log = os.environ["FAKE_HERDR_LOG"]
with open(log, "a") as handle:
    handle.write(json.dumps(argv) + "\n")
key = "--version" if argv[:1] == ["--version"] else " ".join(argv[:2])
with open(log) as handle:
    seen = sum(1 for line in handle if (lambda a: ("--version" if a[:1] == ["--version"] else " ".join(a[:2])))(json.loads(line)) == key)
scenario = {}
path = os.environ.get("FAKE_HERDR_SCENARIO")
if path and os.path.exists(path):
    with open(path) as handle:
        scenario = json.load(handle)
meanwhile(scenario, key, seen == 1)
def ok(result):
    return {"stdout": json.dumps({"id": "cli:1", "result": result}), "stderr": "", "code": 0}
def agent(name, status="idle", workspace="w1", tab="w1:t9", pane="w1:p9"):
    return {"name": name, "agent_status": status, "workspace_id": workspace, "tab_id": tab, "pane_id": pane}
target = argv[2] if len(argv) > 2 else ""
defaults = {
    "--version": {"stdout": "herdr 0.8.2", "stderr": "", "code": 0},
    "status server": {"stdout": json.dumps({"status": "running", "compatible": True, "version": "0.8.2"}), "stderr": "", "code": 0},
    "agent list": ok({"type": "agent_list", "agents": []}),
    "tab create": ok({"type": "tab_created", "tab": {"tab_id": "w1:t9", "label": "x"}, "root_pane": {"pane_id": "w1:p9"}}),
    "agent start": ok({"type": "agent_started", "agent": agent(target), "argv": []}),
    "agent prompt": ok({"type": "agent_prompted", "agent": agent(target, "working")}),
    "agent wait": ok({"type": "agent_info", "agent": agent(target, "idle")}),
    "agent read": ok({"type": "pane_read", "read": {"text": "role output line\nsecond line"}}),
    "agent get": ok({"type": "agent_info", "agent": agent(target)}),
    "tab get": ok({"type": "tab_info", "tab": {"tab_id": target, "label": "task-planner"}}),
    "tab list": ok({"type": "tab_list", "tabs": []}),
    "tab close": ok({"type": "ok"}),
}
response = scenario.get(key, defaults.get(key, {"stdout": "", "stderr": json.dumps({"id": "cli:1", "error": {"code": "unexpected", "message": "no fake for " + key}}), "code": 1}))
if isinstance(response, list):
    response = response[min(seen, len(response)) - 1]
# "prompt states": the statuses herdr observes from submission on, modelling agent prompt:
# without --wait it returns at once; with --wait it first needs a change from a non-working
# state (else agent_prompt_stalled), then returns the first --until state (else timeout).
states = scenario.get("prompt states")
if key == "agent prompt" and states:
    def error(code):
        return {"stdout": "", "stderr": json.dumps({"id": "cli:1", "error": {"code": code, "message": "simulated"}}), "code": 1}
    if "--wait" not in argv:
        response = ok({"type": "agent_prompted", "agent": agent(target, states[0])})
    else:
        until = [argv[i + 1] for i, a in enumerate(argv) if a == "--until"] or ["idle", "done", "blocked"]
        start = 0 if states[0] == "working" else next((i for i, s in enumerate(states) if s != states[0]), None)
        if start is None:
            response = error("agent_prompt_stalled")
        else:
            match = next((s for s in states[start:] if s in until), None)
            response = ok({"type": "agent_prompted", "agent": agent(target, match)}) if match else error("timeout")
if response.get("stdout"):
    sys.stdout.write(response["stdout"] + "\n")
if response.get("stderr"):
    sys.stderr.write(response["stderr"] + "\n")
sys.exit(response.get("code", 0))
'''

# hc 0.1.23. The records have the fields of real `hc get` and `hc ls` output: get gives the status as an
# object, ls as a string or not at all. FAKE_HC is a folder: scenario.json in, calls.jsonl out.
FAKE_HC = MEANWHILE + r'''
import json, os, sys, time
argv = sys.argv[1:]
folder = os.environ["FAKE_HC"]
log = os.path.join(folder, "calls.jsonl")
calls = []
if os.path.exists(log):
    with open(log) as handle:
        calls = [json.loads(line) for line in handle]
with open(log, "a") as handle:
    handle.write(json.dumps(argv) + "\n")
scenario = {}
if os.path.exists(os.path.join(folder, "scenario.json")):
    with open(os.path.join(folder, "scenario.json")) as handle:
        scenario = json.load(handle)
command = argv[0] if argv else ""
def answer(stdout="", stderr="", code=0):
    sys.stdout.write(stdout + "\n" if stdout else "")
    sys.stderr.write(stderr + "\n" if stderr else "")
    sys.exit(code)
def error(kind, code):
    answer("", json.dumps({"error": {"kind": kind, "message": "simulated " + kind, "hint": "none"}}), code)
def value(flag, arguments):
    return arguments[arguments.index(flag) + 1] if flag in arguments else None
def earlier(*prefix):
    return [call for call in calls if call[:len(prefix)] == list(prefix)]
meanwhile(scenario, command, not earlier(command))
launched = earlier("run")
run = launched[-1] if launched else None
name = value("--name", run) if run else scenario.get("name", "task-role")
label = value("--label", run) if run else "squad-coordinator=" + scenario.get("label", "t1")
program = run[run.index("--") + 1:] if run and "--" in run else ["/fake/claude"]
def terminal(address, name, state, labels, program):
    # state: a status word, "starting" (nothing reported yet), "cleared" or "finished"; "done:2" is turn 2.
    word, _, turn = state.partition(":")
    live = word != "finished"
    status = None if word in ("starting", "cleared", "finished") else {"app": "claude-code", "state": word}
    return {"address": address, "argv": program, "cols": 200, "created_ms": 1798013255862, "cwd": "/work", "die_with_parent": False,
            "exit_code": None if live else 1, "finished_ms": None if live else 1798013262257, "identity": "ghostty 1.3.2-dev",
            "keep": False, "labels": labels, "name": name, "notify": False, "parent": "t1", "pid": 98003,
            "reason": None if live else "exited", "reported": word != "starting", "rm": False, "rows": 120, "screen": "exact",
            "signal": None, "state": "live" if live else "finished", "status": status, "status_ms": 1798013256094,
            "template": None, "title": "Claude Code", "turn": int(turn or 0)}
custom = scenario.get(command)
if isinstance(custom, list):
    custom = custom[min(len(earlier(command)), len(custom) - 1)]
if custom is not None:
    if "sleep" in custom:
        time.sleep(float(value("--timeout", argv)) if custom["sleep"] == "timeout" else custom["sleep"])
    answer(custom.get("stdout", ""), custom.get("stderr", ""), custom.get("code", 0))
if command == "--version":
    answer("hc 0.1.23")
if command == "get" and argv[1] == "t1":
    own = scenario.get("own", "working")
    error("not_found", 3) if own == "missing" else answer(json.dumps(terminal("t1", "lead", own, {}, ["/fake/claude"])))
if command == "get":
    # "states": what each successive get of the role's terminal shows; the last one stays.
    states = scenario.get("states", ["idle"])
    state = states[min(len([call for call in earlier("get") if call[1] != "t1"]), len(states) - 1)]
    if state == "missing" or (earlier("rm") and not scenario.get("undead")):
        error("not_found", 3)
    record = terminal(scenario.get("address", "t9"), name, "finished" if earlier("kill") else state,
                      dict([label.split("=", 1)]), program)
    answer(json.dumps(dict(record, **scenario.get("fields", {}))))
if command == "ls":
    answer(json.dumps({"hidden_finished": 0, "terminals": []}))
if command == "run":
    answer(json.dumps({"address": "t9", "agent": "claude", "cwd": "/work", "name": name, "state": "live", "turn": 0}))
if command == "send":
    answer(json.dumps({"started": True, "status": "idle", "turn": 0}))
if command == "wait":
    answer(json.dumps({"children": [], "ended": True, "exit_code": None, "reason": "status", "signal": None,
                       "status": "done", "terminal": "t9", "turn": 1}))
if command == "read":
    answer("role output line\nsecond line\n   \n\n")
if command == "kill":
    answer(json.dumps(terminal("t9", name, "finished", {}, program)))
if command == "rm":
    answer(json.dumps({"removed": "t9"}))
error("no_fake_for_" + command, 1)
'''

def hc_error(kind, code):
    return {"stderr": json.dumps({"error": {"kind": kind, "message": f"simulated {kind}", "hint": "none"}}), "code": code}

def herdr_error(code, message="simulated"):
    return {"stdout": "", "stderr": json.dumps({"id": "cli:1", "error": {"code": code, "message": message}}), "code": 1}

def ok(result):
    return {"stdout": json.dumps({"id": "cli:1", "result": result}), "stderr": "", "code": 0}

def assignment(body, role, brief, report, coordinator=True):
    # Sandboxed roles cannot reach Herdr's socket, so they get no Coordinator ID line.
    return (f"{body}\n\nRole assignment: {role}. Read your full assignment in the brief file "
            f"{os.path.realpath(brief)} before anything else.\nWorktree: {worktree_real}\n"
            f"Report path: {os.path.realpath(report)}" + ("\nCoordinator ID: w1:p1" if coordinator else ""))

def template_parts(role):
    text = (templates_dir / f"{template_prefix}{role}.md").read_text()
    command = text.split("command: ", 1)[1].splitlines()[0]
    kind, *args = command.split(" ")
    if args and args[-1] == "--":
        args = args[:-1]
    body = text.split("---", 2)[2].strip()
    return kind, args, body

def settings_split(argv):
    # The argv without its `--settings VALUE` pairs (or `--settings=VALUE`), and those values.
    rest, values, index = [], [], 0
    while index < len(argv):
        if argv[index] == "--settings":
            values.append(argv[index + 1] if index + 1 < len(argv) else None)
            index += 2
            continue
        if argv[index].startswith("--settings="):
            values.append(argv[index].split("=", 1)[1])
        else:
            rest.append(argv[index])
        index += 1
    return rest, values

def stub(path, body="exit 0"):
    path.write_text("#!/bin/sh\n" + body + "\n")
    path.chmod(0o755)

# Everything below lives in two temporary folders; each part runs in a process of its own, with its own pair.
temporary = tempfile.TemporaryDirectory(prefix="squad-test-")
home_directory = tempfile.TemporaryDirectory(prefix="squad-home-")
atexit.register(temporary.cleanup)
atexit.register(home_directory.cleanup)
base = Path(temporary.name) / "spaces in path"
fake_bin = base / "fake bin"
fake_bin.mkdir(parents=True)
herdr = fake_bin / "herdr"
herdr.write_text(f"#!{sys.executable}\n" + FAKE_HERDR)
herdr.chmod(0o755)
(fake_bin / "hc").write_text(f"#!{sys.executable} -SE\n" + FAKE_HC)
(fake_bin / "hc").chmod(0o755)
stub(fake_bin / "claude", 'echo "the suite must never start claude" >&2; exit 99')
# Read-only roles need the OS sandbox: stub Linux with bubblewrap and socat, so the
# result does not depend on the machine; refusal cases below use other PATHs.
stub(fake_bin / "uname", 'printf "%s\\n" "${FAKE_UNAME:-Linux}"')
stub(fake_bin / "bwrap")
stub(fake_bin / "socat")
# Herdr types the role's argv into a shell, so the generated settings path must be plain:
# HOME (and the private state below it) has no spaces, unlike the repo and worktree.
home = Path(home_directory.name)
state_root = home / ".local/share/skad-squad"
# Keep only PATH entries without a real herdr or hc, so the fakes are the only ones reachable.
clean_path = [entry for entry in os.environ.get("PATH", os.defpath).split(os.pathsep)
              if entry and not any(os.access(os.path.join(entry, app), os.X_OK) for app in ("herdr", "hc"))]
# PATHs without the real bwrap, socat or sandbox-exec: the fake herdr, chosen stubs and
# links to the tools squad needs.
tools = base / "tools"
tools.mkdir()
for tool in ("bash", "zsh", "git", "jq", "awk", "mktemp", "cat", "rm", "dirname", "basename", "sleep", "mkdir", "mv", "chmod", "find", "grep", "head"):
    found = shutil.which(tool, path=os.pathsep.join(clean_path))
    if found:
        (tools / tool).symlink_to(found)
herdr_only = base / "herdr only"
herdr_only.mkdir()
(herdr_only / "herdr").symlink_to(herdr)
def sandbox_path(system, *present):
    directory = Path(tempfile.mkdtemp(prefix="stubs-", dir=base))
    stub(directory / "uname", f'printf "%s\\n" "{system}"')
    for tool in present:
        stub(directory / tool)
    return os.pathsep.join([str(herdr_only), str(directory), str(tools)])
log = base / "herdr-calls.jsonl"
scenario_path = base / "scenario.json"
env = {key: value for key, value in os.environ.items() if not key.startswith(("HERDR_", "HC_", "SQUAD_", "GIT_"))}
# The Herdr cases share this folder; squad must never call hc in them.
herdr_side = base / "hc under herdr"
herdr_side.mkdir()
env.update(HOME=str(home), FAKE_HC=str(herdr_side), PATH=os.pathsep.join([str(fake_bin)] + clean_path),
           FAKE_HERDR_LOG=str(log), FAKE_HERDR_SCENARIO=str(scenario_path),
           SQUAD_TEMPLATES_DIR=str(templates_dir), GIT_CONFIG_NOSYSTEM="1",
           HERDR_ENV="1", HERDR_WORKSPACE_ID="w1", HERDR_TAB_ID="w1:t1", HERDR_PANE_ID="w1:p1")
git = ["git", "-c", "user.name=t", "-c", "user.email=t", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"]
repo = base / "repo with spaces"
subprocess.run(git + ["init", "-q", str(repo)], env=env, check=True)
subprocess.run(git + ["-C", str(repo), "commit", "-q", "--allow-empty", "-m", "init"], env=env, check=True)
worktree = base / "repo-wt" / "task one"
subprocess.run(git + ["-C", str(repo), "worktree", "add", "-q", "-b", "feat/task", str(worktree)], env=env, check=True)
worktree_real = os.path.realpath(worktree)
# Other work trees of the same repository: a sibling, and one whose folder is gone (prunable).
sibling = base / "repo-wt" / "sibling"
subprocess.run(git + ["-C", str(repo), "worktree", "add", "-q", "-b", "feat/sibling", str(sibling)], env=env, check=True)
gone = base / "repo-wt" / "gone"
subprocess.run(git + ["-C", str(repo), "worktree", "add", "-q", "-b", "feat/gone", str(gone)], env=env, check=True)
shutil.rmtree(gone)
work_trees = (os.path.realpath(repo), worktree_real, os.path.realpath(sibling))
relative = base / "repo-wt" / "relative"
if subprocess.run(git + ["-C", str(repo), "worktree", "add", "-q", "--relative-paths", "-b", "feat/relative",
                         str(relative)], env=env, capture_output=True).returncode == 0:
    work_trees += (os.path.realpath(relative),)
else:
    print("NOTE this git cannot record a worktree with a relative path (needs 2.48); that case is not covered")
# Sandboxed roles may write only below interactive/, never install state such as the manifest.
interactive_root = state_root / "interactive"
state = interactive_root / "repo" / "task"
state.mkdir(parents=True)
interactive_real = os.path.realpath(interactive_root)
# Settings files live outside every folder a sandboxed role can write.
sandbox_dir = home / ".config/skad-squad/sandbox"
sandbox_real = os.path.join(os.path.realpath(home), ".config/skad-squad/sandbox")
def clear_sandbox_dir():
    for leftover in sandbox_dir.glob("*") if sandbox_dir.is_dir() else ():
        if leftover.is_dir() and not leftover.is_symlink():
            shutil.rmtree(leftover)
        else:
            leftover.unlink()

def unique_settings(path, name, end="json", folder=None):
    # A settings file of its own for each launch, directly in the settings folder.
    return re.fullmatch(re.escape(f"{folder or sandbox_real}/{name}.") + "[A-Za-z0-9]{6}" + re.escape(f".{end}"), path or "") is not None

def git_dirs(path):
    # The physical git dir and common dir of a work tree, as git reports them.
    output = subprocess.run(git + ["-C", str(path), "rev-parse", "--git-dir", "--git-common-dir"],
                            env=env, check=True, text=True, capture_output=True).stdout.splitlines()
    return [os.path.realpath(os.path.join(path, line)) for line in output]

def expected_settings(report, *denied):
    return {"sandbox": {"enabled": True, "failIfUnavailable": True, "allowUnsandboxedCommands": False,
                        "autoAllowBashIfSandboxed": True,
                        "filesystem": {"allowWrite": [os.path.realpath(report)], "denyWrite": sorted(set(denied))},
                        "network": {"allowedDomains": []}}}

def load_settings(path):
    # The generated settings with denyWrite sorted; None if missing, unreadable or with duplicates.
    try:
        settings = json.loads(Path(path).read_text())
        denied = settings["sandbox"]["filesystem"]["denyWrite"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if len(denied) != len(set(denied)):
        return None
    settings["sandbox"]["filesystem"]["denyWrite"] = sorted(denied)
    return settings

def run(*args, scenario=None, extra_env=None, drop_env=(), shell=None):
    log.write_text("")
    scenario_path.write_text(json.dumps(scenario or {}))
    run_env = dict(env, **(extra_env or {}))
    for key in drop_env:
        run_env.pop(key, None)
    command = [str(script), *args] if shell is None else [shell, "-c", '"$0" "$@"', str(script), *args]
    result = subprocess.run(command, env=run_env, text=True, capture_output=True, timeout=60)
    calls = [json.loads(line) for line in log.read_text().splitlines()]
    return result, calls

def called(calls, *prefix):
    return [call for call in calls if call[:len(prefix)] == list(prefix)]

# What several parts use.
brief = state / "planner-brief.md"
brief.write_text("Assignment: synthetic brief with spaces.\nCriteria: none.\n")
worktree_git_dir, common_dir = git_dirs(worktree)
def agent_args(start, name, kind):
    head = ["agent", "start", name, "--kind", kind, "--pane", "w1:p9", "--timeout", "60000", "--"]
    if len(start) != 1 or start[0][:len(head)] != head:
        return None
    return start[0][len(head):]
# launch and prompt without --wait return only once herdr observed the turn start.
started = ["--wait", "--until", "working", "--until", "blocked", "--until", "done", "--timeout", "30000"]
codex_templates = base / "codex templates"
codex_templates.mkdir()
(codex_templates / f"{template_prefix}reviewer.md").write_text(
    "---\nname: ss-reviewer\ncommand: codex --sandbox read-only --\n---\n\nReview.\n")
codex_level_templates = base / "codex level templates"
codex_level_templates.mkdir()
(codex_level_templates / f"{template_prefix}implementer.md").write_text("---\nname: x\ncommand: codex --\n---\n\nBody.\n")
unsafe_templates = base / "unsafe templates"
unsafe_templates.mkdir()
def write_unsafe(flags):
    # Planner and reviewer templates with these flags added, or instead of --setting-sources user after REPLACE.
    for role in ("planner", "reviewer"):
        text = (templates_dir / f"{template_prefix}{role}.md").read_text()
        if flags.startswith("REPLACE"):
            text = text.replace(" --setting-sources user", flags[len("REPLACE"):], 1)
        else:
            text = text.replace(" --strict-mcp-config", f" {flags} --strict-mcp-config", 1)
        (unsafe_templates / f"{template_prefix}{role}.md").write_text(text)
fixed_name = base / "fixed name"
fixed_name.mkdir()
stub(fixed_name / "mktemp", f'''case $1 in
*/.sandbox.*) set -- "${{1%.*}}.${{FAKE_SUFFIX:-abc123}}"; (set -C; : >"$1") && printf "%s\\n" "$1" ;;
*) exec "{shutil.which("mktemp", path=os.pathsep.join(clean_path))}" "$@" ;;
esac''')
fixed_path = {"PATH": os.pathsep.join([str(fixed_name), env["PATH"]])}
def close_scenario(workspace="w1", tab="w1:t9", label="task-planner", remaining=()):
    return {"agent get": ok({"type": "agent_info", "agent": {"name": "task-planner", "agent_status": "idle",
                                                              "workspace_id": workspace, "tab_id": tab, "pane_id": "w1:p9"}}),
            "tab get": ok({"type": "tab_info", "tab": {"tab_id": tab, "label": label}}),
            "agent list": ok({"type": "agent_list", "agents": [{"name": n, "agent_status": "idle", "workspace_id": "w1",
                                                                "tab_id": "w1:t9", "pane_id": "w1:p9"} for n in remaining]})}
listing = {"agent list": ok({"type": "agent_list", "agents": [
    {"name": "task-planner", "agent_status": "working", "workspace_id": "w1", "tab_id": "w1:t2", "pane_id": "w1:p2"},
    {"name": None, "agent_status": "idle", "workspace_id": "w1", "tab_id": "w1:t1", "pane_id": "w1:p1"},
    {"name": "other-reviewer", "agent_status": "idle", "workspace_id": "w2", "tab_id": "w2:t1", "pane_id": "w2:p1"}]})}

# The hc backend (herdr-app). Each case has its own HOME, log and scenario, so they run at the same time.
hc_env = {key: value for key, value in env.items() if not key.startswith("HERDR_")}
hc_env.update(HC_TERMINAL_ID="t1", HC_SESSION="never-a-real-core")
silent_sleep = base / "silent sleep"
silent_sleep.mkdir()
stub(silent_sleep / "sleep", 'printf "%s\\n" "$1" >>"$FAKE_HC/sleeps"')

class HC:
    """One squad call under hc. record: the address launch recorded for the role; None for no record."""
    def __init__(self, *args, record="t9", drop=(), extra=None, real_sleep=False, setup=None, name="task-role",
                 cwd=None, home_in=home, **scenario):
        self.home = Path(tempfile.mkdtemp(prefix="hc-", dir=home_in))
        self.folder = Path(tempfile.mkdtemp(prefix="hc calls ", dir=base))
        self.state = self.home / ".local/share/skad-squad/interactive/run"
        self.state.mkdir(parents=True)
        self.brief = self.state / "role-brief.md"
        self.brief.write_text("Brief: criteria and plan.\n")
        self.report = self.state / "role-report.md"
        self.record = self.home / f".local/share/skad-squad/dispatch/{name}.{hc_env['HC_SESSION']}.hc.json"
        sandbox = self.home / ".config/skad-squad/sandbox"
        self.settings = sandbox / f"{name}.Ab12Cd.hc.json"
        if record:
            self.record.parent.mkdir(parents=True)
            self.record.write_text(json.dumps({"name": name, "tab": record, "pane": record, "report": str(self.report),
                                               "sandbox_settings": os.path.realpath(self.settings)}))
        if setup:
            setup(self)
        (self.folder / "scenario.json").write_text(json.dumps(dict({"name": name}, **scenario)))
        run_env = dict(hc_env, HOME=str(self.home), FAKE_HC=str(self.folder), FAKE_HERDR_LOG=str(self.folder / "herdr.jsonl"),
                       **(extra or {}))
        if not real_sleep:
            run_env["PATH"] = os.pathsep.join([str(silent_sleep), run_env["PATH"]])
        for key in drop:
            run_env.pop(key, None)
        began = time.monotonic()
        result = subprocess.run([str(script), *(str(a(self) if callable(a) else a) for a in args)], env=run_env, text=True,
                                capture_output=True, timeout=120, cwd=cwd)
        self.elapsed = time.monotonic() - began
        self.code, self.out, self.err = result.returncode, result.stdout, result.stderr
        # After a launch, its own file: whatever it left in the settings folder.
        self.settings = next(sandbox.glob(f"{name}.*.hc.json"), self.settings)
        log = self.folder / "calls.jsonl"
        self.calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        self.herdr = (self.folder / "herdr.jsonl").exists()
        self.sleeps = (self.folder / "sleeps").read_text().split() if (self.folder / "sleeps").exists() else []
    def called(self, command):
        # The preflight's own look at t1 is not a call about a role.
        return [call for call in self.calls if call[0] == command and call[1:2] != ["t1"]]
    def acted(self):
        return [call[0] for call in self.calls if call[0] in ("run", "send", "kill", "rm", "wait", "read")]
pool = ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 2))
def begin(**cases):
    # name=(args, options) → name: a running HC case.
    return {label: pool.submit(HC, *args, **options) for label, (args, options) in cases.items()}
def hc_cases(running=None, **cases):
    # The same, finished; running: slow cases that began earlier.
    return {label: future.result() for label, future in {**(running or {}), **begin(**cases)}.items()}
def codes(cases):
    return {label: case.code for label, case in cases.items()}

def check_hc_calls():
    everything = [call for folder in base.glob("hc calls *") for call in map(json.loads, (folder / "calls.jsonl").read_text().splitlines()
                  if (folder / "calls.jsonl").exists() else ())]
    check(len(everything) > 500 and not any(call[:1] in (["server"], ["update"], ["keep"], ["keys"]) for call in everything)
          and not any(flag in call[:call.index("--")] if "--" in call else flag in call for call in everything for flag in ("--force", "--keep")),
          "no hc case ever used --force, --keep, hc keys or a server command")
brief_of, tree = (lambda case: case.brief), str(worktree)
one = ("status", "task-role")
ended = [["kill", "t9", "--json"], ["rm", "t9", "--json"]]
def sent(turn, status="done"):
    return {"stdout": json.dumps({"started": True, "status": status, "turn": turn})}
herdr_files = {}
def beside_herdr(case):
    # The same name live in Herdr: its record and settings must survive.
    for path in (case.record, case.settings):
        path = path.with_name("task-role.json")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("herdr's\n")
        herdr_files.setdefault(case, []).append(path)
# squad acts only on terminals that this coordinator's launches recorded: label, name and address.
foreign = dict(label=dict(label="t2"), unlabelled=dict(record_fields={"labels": {}}), renamed=dict(record_fields={"name": "other"}),
               other_address=dict(record="t8"), unrecorded=dict(record=None))
def foreign_cases(*commands):
    cases = {}
    for command in commands:
        for label, options in foreign.items():
            options = dict(options)
            fields = options.pop("record_fields", None)
            scenario = dict(options, **({} if fields is None else {"fields": fields}))
            cases[f"{command[0]} {label}"] = (command, scenario)
        cases[f"{command[0]} id"] = ((command[0], "t9") + command[2:], dict(name="t9"))
    return hc_cases(**cases)
def all_refused(d):
    return (all(case.code == (2 if label.endswith(" id") else 4) and not case.acted() and not case.out for label, case in d.items()))

def launch():
    # Static checks.
    check(subprocess.run(["bash", "-n", str(script)]).returncode == 0 and os.access(script, os.X_OK),
          "squad parses with bash -n and is executable")
    result, calls = run("help")
    check(result.returncode == 0 and "launch" in result.stdout and not calls, "help prints usage to stdout and exits 0")
    result, calls = run()
    check(result.returncode == 2 and "launch" in result.stderr and not result.stdout and not calls,
          "no arguments prints usage to stderr and exits 2")
    result, calls = run("bogus")
    check(result.returncode == 2 and "squad: error:" in result.stderr, "unknown command exits 2")

    # Environment preflight.
    commands = (("launch", "planner", "task-planner", str(worktree), str(brief)),
                ("prompt", "task-planner", "hello"), ("wait", "task-planner"),
                ("collect", "task-planner"), ("read", "task-planner"), ("status",), ("close", "task-planner"))
    outside = [run(*command, drop_env=("HERDR_ENV",)) for command in commands]
    check(all(r.returncode == 3 and "not inside a Herdr pane" in r.stderr and not c for r, c in outside),
          "outside Herdr refuses with exit 3 and no herdr calls")
    missing_ids = {variable: run("status", drop_env=(variable,))
                   for variable in ("HERDR_WORKSPACE_ID", "HERDR_TAB_ID", "HERDR_PANE_ID")}
    check(all(r.returncode == 3 and variable in r.stderr and not c for variable, (r, c) in missing_ids.items()),
          "missing HERDR_WORKSPACE_ID, HERDR_TAB_ID or HERDR_PANE_ID → exit 3, no herdr calls")
    result, calls = run("status", scenario={"status server": {"stdout": json.dumps({"status": "stopped", "compatible": True}), "code": 0}})
    stopped = result.returncode == 3
    result, calls = run("status", scenario={"status server": herdr_error("server_unavailable")})
    check(stopped and result.returncode == 3 and not called(calls, "agent"), "server not running → exit 3")
    result, calls = run("status", scenario={"status server": {"stdout": json.dumps({"status": "running", "compatible": False}), "code": 0}})
    check(result.returncode == 3, "incompatible server → exit 3")

    # Herdr version: the protocol is tested with 0.8.x and 0.9.x; other versions only warn.
    for version in ("0.10.0", "1.8.0", "0.7.5"):
        result, calls = run("status", scenario={"--version": {"stdout": f"herdr {version}", "code": 0}})
        check(result.returncode == 0 and f"squad: warning: herdr {version} is outside the tested 0.8.x and 0.9.x range" in result.stderr
              and called(calls, "--version"), f"herdr {version} warns on stderr, still exit 0")
    for version in ("0.8.5", "0.9.5"):
        result, calls = run("status", scenario={"--version": {"stdout": f"herdr {version}", "code": 0}})
        check(result.returncode == 0 and "warning" not in result.stderr, f"herdr {version} no warning")
    result, calls = run("status", scenario={"--version": {"stdout": "", "code": 1}})
    check(result.returncode == 0 and "squad: warning: herdr version unknown" in result.stderr,
          "unknown herdr version warns, still exit 0")

    # Launch every role from its template. Planner and reviewer get exactly one --settings with a
    # generated sandbox file next to the brief; implementers launch with the template args only.
    for role in roles:
        kind, args, body = template_parts(role)
        role_brief = state / f"{role}-brief.md"
        role_brief.write_text(f"Brief for {role}: criteria and plan.\n")
        name = f"task-{role}"
        sandboxed = role in ("planner", "reviewer")
        settings_before = set(sandbox_dir.glob("*"))
        result, calls = run("launch", role, name, str(worktree), str(role_brief))
        tab_create = called(calls, "tab", "create")
        start = called(calls, "agent", "start")
        prompt = called(calls, "agent", "prompt")
        try:
            launched = json.loads(result.stdout)
        except ValueError:
            launched = {}
        launched_args = agent_args(start, name, kind)
        rest, values = settings_split(launched_args or [])
        settings_path = values[0] if values else ""
        check(result.returncode == 0
              and tab_create == [["tab", "create", "--workspace", "w1", "--cwd", worktree_real,
                                  "--label", name, "--no-focus"]]
              and launched_args is not None and rest == args
              and (len(values) == 1 and unique_settings(settings_path, name) if sandboxed else launched_args == args)
              and len(prompt) == 1 and prompt[0][2] == name
              and prompt[0][3] == assignment(body, role, role_brief, state / f"{role}-report.md", coordinator=not sandboxed)
              and prompt[0][4:] == started
              and not called(calls, "agent", "wait")
              and not called(calls, "tab", "close")
              and launched == {"name": name, "role": role, "kind": kind, "workspace": "w1", "tab": "w1:t9",
                               "pane": "w1:p9", "worktree": worktree_real, "brief": os.path.realpath(role_brief),
                               "report": os.path.realpath(state / f"{role}-report.md"), "coordinator": "w1:p1",
                               "model": args[args.index("--model") + 1] if "--model" in args else "",
                               "effort": args[args.index("--effort") + 1] if "--effort" in args else "",
                               "sandbox_settings": settings_path if sandboxed else "", "session": ""},
              f"launch {role} records tab create, agent start argv equal to template args minus `--`"
              + (" plus one --settings" if sandboxed else ", unchanged")
              + ", prompt containing body and brief file"
              + (" without a Coordinator ID (no Herdr socket in the sandbox)" if sandboxed else " and the Coordinator ID") + ("" if result.returncode == 0 else f" ({result.stderr.strip()})"))
        if sandboxed:
            role_report = state / f"{role}-report.md"
            check(load_settings(settings_path) == expected_settings(role_report, *work_trees, worktree_git_dir, common_dir,
                                                                    sandbox_real)
                  and stat.S_IMODE(os.stat(settings_path).st_mode) == 0o600
                  and stat.S_IMODE(os.stat(sandbox_dir).st_mode) == 0o700
                  and role_report.is_file() and not role_report.is_symlink() and role_report.stat().st_size == 0
                  and stat.S_IMODE(role_report.stat().st_mode) == 0o600,
                  f"{role}: sandbox settings (0600, in a 0700 folder outside private state) fail closed, allow "
                  "writes only to its report (created empty, 0600), deny every work tree of the repo (main, this, "
                  "siblings, relative; not "
                  "the missing one), its git dir, the common git dir and the settings folder (user allowWrite "
                  "entries merge in), and allow no network")
        else:
            check(set(sandbox_dir.glob("*")) == settings_before and not (state / f"{role}-report.md").exists(),
                  f"{role}: no sandbox settings file is written and its report is not created")
        if role == "planner":
            check("criteria and plan" not in prompt[0][3] and f"Report path: {os.path.realpath(state)}/planner-report.md"
                  in prompt[0][3], "prompt names brief and report paths, not brief contents")

    # Report paths: derived from the brief name unless --report overrides them.
    derived = {}
    for brief_name, report_name in (("reviewer-2-brief.md", "reviewer-2-report.md"), ("notes.md", "notes-report.md")):
        named = state / brief_name
        named.write_text("Brief.\n")
        result, calls = run("launch", "reviewer", "task-reviewer", str(worktree), str(named))
        derived[brief_name] = result.returncode == 0 and json.loads(result.stdout)["report"] == os.path.realpath(state / report_name)
    check(all(derived.values()), "report derived from <role>-brief.md, or <stem>-report.md for other names")
    custom = interactive_root / "other state" / "custom report.md"
    result, calls = run("launch", "planner", "task-planner", "--report", str(custom), str(worktree), str(brief))
    custom_ok = (result.returncode == 0 and json.loads(result.stdout)["report"] == os.path.realpath(custom)
                 and f"Report path: {os.path.realpath(custom)}" in called(calls, "agent", "prompt")[0][3])
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), "--report", str(worktree / "r.md"))
    check(custom_ok and result.returncode == 2 and not called(calls, "tab", "create"),
          "--report overrides; a report inside the worktree → exit 2")
    # From private state up to / with .., then down into the worktree.
    escape = Path(str(interactive_root) + "/.." * (len(Path(interactive_real).parts) - 1) + str(worktree) + "/new dir/r.md")
    result, calls = run("launch", "planner", "task-planner", "--report", str(escape), str(worktree), str(brief))
    escaped = result.returncode == 2 and "outside the worktree" in result.stderr and not called(calls, "tab", "create")
    dotted = interactive_root / "not yet" / ".." / "." / "dotted-report.md"
    result, calls = run("launch", "planner", "task-planner", "--report", str(dotted), str(worktree), str(brief))
    check(escaped and result.returncode == 0
          and json.loads(result.stdout)["report"] == os.path.realpath(interactive_root / "dotted-report.md"),
          "--report is resolved before the worktree check: a ../ escape into the worktree → exit 2")

    # A sandboxed role can write only inside ~/.local/share/skad-squad/interactive, so its report must be there;
    # implementers keep any report outside the worktree.
    outside_report = base / "other state" / "custom report.md"
    outside_brief_dir = home / "briefs"
    outside_brief_dir.mkdir()
    outside_brief = outside_brief_dir / "planner-brief.md"
    outside_brief.write_text("Brief outside private state.\n")
    escape_state = interactive_root / ".." / "elsewhere-report.md"
    state_brief = state_root / "planner-brief.md"
    state_brief.write_text("Brief in private state but outside interactive/.\n")
    clear_sandbox_dir()
    refused_reports = [run("launch", role, f"task-{role}", *report, str(worktree), str(role_brief))
                       for role in ("planner", "reviewer")
                       for report, role_brief in ((("--report", str(outside_report)), brief),
                                                  (("--report", str(escape_state)), brief),
                                                  (("--report", str(state_root / "install-manifest.json")), brief),
                                                  ((), outside_brief), ((), state_brief))]
    implementer_report, implementer_calls = run("launch", "implementer", "task-implementer", "--report",
                                                str(outside_report), str(worktree), str(brief))
    check(all(r.returncode == 2 and "~/.local/share/skad-squad/interactive" in r.stderr and not called(c, "tab", "create")
              for r, c in refused_reports) and len(refused_reports) == 10
          and not list(sandbox_dir.glob("*.json"))
          and implementer_report.returncode == 0
          and json.loads(implementer_report.stdout)["report"] == os.path.realpath(outside_report),
          "planner/reviewer report outside ~/.local/share/skad-squad/interactive (explicit, ../ escape, install state "
          "or derived from the brief) "
          "→ exit 2, no tab create; implementers keep it")

    # Validation happens before any tab is created.
    inside_brief = worktree / "brief.md"
    inside_brief.write_text("Brief inside the worktree.\n")
    empty_brief = state / "empty-brief.md"
    empty_brief.write_text("")
    invalid = (("launch", "architect", "task-x", str(worktree), str(brief)),
               ("launch", "implementer implementer-sensitive", "task-x", str(worktree), str(brief)),
               ("launch", "planner", "Task_Upper", str(worktree), str(brief)),
               ("launch", "planner", "a" * 33, str(worktree), str(brief)),
               ("launch", "planner", "task-x", str(base / "missing"), str(brief)),
               ("launch", "planner", "task-x", str(base), str(brief)),
               ("launch", "planner", "task-x", str(worktree), str(state / "missing-brief.md")),
               ("launch", "planner", "task-x", str(worktree), str(empty_brief)),
               ("launch", "planner", "task-x", str(worktree), str(inside_brief)),
               ("launch", "planner", "task-x", str(worktree)))
    results = [run(*command) for command in invalid]
    check(all(r.returncode == 2 and not called(c, "tab", "create") for r, c in results),
          "invalid role / name / worktree / missing, empty or in-worktree brief → exit 2, no tab create")
    inside_brief.unlink()

    # Implementers only run in a linked worktree; planner and reviewer may read the main checkout.
    subdirectory = repo / "sub dir"
    subdirectory.mkdir()
    refused = [run("launch", role, f"task-{role}", str(path), str(brief))
               for role in ("implementer-simple", "implementer", "implementer-sensitive")
               for path in (repo, subdirectory)]
    check(all(r.returncode == 2 and "linked worktree" in r.stderr and not called(c, "tab", "create") for r, c in refused),
          "implementer refuses the main checkout")
    accepted = [run("launch", role, f"task-{role}", str(repo), str(brief)) for role in ("planner", "reviewer")]
    linked, linked_calls = run("launch", "implementer", "task-implementer", str(worktree / "."), str(brief))
    check(all(r.returncode == 0 and called(c, "tab", "create")[0][5] == os.path.realpath(repo) for r, c in accepted)
          and linked.returncode == 0 and called(linked_calls, "tab", "create")[0][5] == worktree_real,
          "planner accepts the main checkout; implementer accepts the linked worktree")
    # The sandbox denies writes to the launch directory (the tab's cwd), its work tree and git dirs.
    main_git_dir, main_common_dir = git_dirs(repo)
    denied_settings = {}
    for label, path in (("main checkout", repo), ("subdirectory", subdirectory)):
        result, calls = run("launch", "planner", "task-planner", str(path), str(brief))
        denied_settings[label] = load_settings(json.loads(result.stdout)["sandbox_settings"]) if result.returncode == 0 else None
    check(main_git_dir == main_common_dir
          and denied_settings["main checkout"] == expected_settings(state / "planner-report.md", *work_trees, main_git_dir,
                                                                    sandbox_real)
          and denied_settings["subdirectory"] == expected_settings(state / "planner-report.md", os.path.realpath(subdirectory),
                                                                   *work_trees, main_git_dir, sandbox_real),
          "planner in the main checkout or a subdirectory: denyWrite names the launch directory, every work tree "
          "and .git once each")

    # A template whose command does not start with claude or codex (e.g. an env prefix) is rejected.
    bad_templates = base / "bad templates"
    bad_templates.mkdir()
    planner_template = (templates_dir / f"{template_prefix}planner.md").read_text()
    (bad_templates / f"{template_prefix}planner.md").write_text(planner_template.replace("command: claude ", "command: env A=1 claude ", 1))
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(bad_templates)})
    check(result.returncode == 2 and "claude or codex" in result.stderr and not called(calls, "tab", "create"),
          "a template command not starting with claude or codex → exit 2, no tab create")

    # --effort overrides the template's effort for claude, appends it when absent, refuses codex.
    _, reviewer_args, _ = template_parts("reviewer")
    result, calls = run("launch", "reviewer", "task-reviewer", "--effort", "medium", str(worktree), str(brief))
    start = called(calls, "agent", "start")
    expected = list(reviewer_args)
    if "--effort" in expected:
        expected[expected.index("--effort") + 1] = "medium"
    rest, values = settings_split(start[0][start[0].index("--") + 1:] if start else [])
    check(result.returncode == 0 and "--effort" in reviewer_args and start
          and rest == expected and len(values) == 1 and json.loads(result.stdout)["effort"] == "medium",
          "launch --effort medium replaces the template's --effort in the argv and records it in the JSON")
    no_effort = base / "no effort templates"
    no_effort.mkdir()
    planner_template_text = (templates_dir / f"{template_prefix}planner.md").read_text()
    command = planner_template_text.split("command: ", 1)[1].splitlines()[0].split(" ")
    if "--effort" in command:
        del command[command.index("--effort"):command.index("--effort") + 2]
    stripped_args = command[1:-1]
    (no_effort / f"{template_prefix}planner.md").write_text(planner_template_text.replace(
        planner_template_text.split("command: ", 1)[1].splitlines()[0], " ".join(command), 1))
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), "--effort", "high",
                        extra_env={"SQUAD_TEMPLATES_DIR": str(no_effort)})
    start = called(calls, "agent", "start")
    rest, values = settings_split(start[0][start[0].index("--") + 1:] if start else [])
    appended = (result.returncode == 0 and rest == stripped_args + ["--effort", "high"] and len(values) == 1
                and json.loads(result.stdout)["effort"] == "high")
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(no_effort)})
    start = called(calls, "agent", "start")
    rest, values = settings_split(start[0][start[0].index("--") + 1:] if start else [])
    check(appended and result.returncode == 0 and rest == stripped_args and len(values) == 1
          and json.loads(result.stdout)["effort"] == "",
          "launch --effort appends it when the template has none; without --effort the argv is unchanged and effort is empty")
    invalid_efforts = [run("launch", "reviewer", "task-reviewer", *option, str(worktree), str(brief))
                       for option in (("--effort", "xhigh"), ("--effort", "max"), ("--effort", "extreme"),
                                      ("--effort", "HIGH"), ("--effort", ""), ("--effort",))]
    check(all(r.returncode == 2 and "squad: error:" in r.stderr and not called(c, "tab", "create")
              for r, c in invalid_efforts),
          "launch --effort with an invalid, capped or missing level → exit 2, no tab create")
    result, calls = run("launch", "reviewer", "task-reviewer", "--effort", "medium", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(codex_templates)})
    refused_codex = result.returncode == 2 and "codex" in result.stderr and not called(calls, "tab", "create")
    result, calls = run("launch", "reviewer", "task-reviewer", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(codex_templates)})
    check(refused_codex and result.returncode == 0 and json.loads(result.stdout)["effort"] == ""
          and called(calls, "agent", "start")[0][-2:] == ["--sandbox", "read-only"],
          "launch --effort on a codex template → exit 2, no tab create; without it codex launches unchanged")
    check(json.loads(result.stdout or "{}").get("sandbox_settings") == "" and "Claude Code sandbox" in result.stderr
          and called(calls, "agent", "prompt")[0][3].endswith("\nCoordinator ID: w1:p1"),
          "a codex reviewer template gets no --settings, keeps the Coordinator ID, and squad says the Claude Code "
          "sandbox does not apply")

    # --model overrides the claude template's model in place, appends it when absent, refuses codex,
    # and accepts only one plain word: Herdr types the argv into a shell unquoted.
    def launched(result, calls):
        start = called(calls, "agent", "start")
        rest, values = settings_split(start[0][start[0].index("--") + 1:] if start else [])
        payload = json.loads(result.stdout) if result.returncode == 0 and result.stdout else {}
        return rest, values, payload
    result, calls = run("launch", "reviewer", "task-reviewer", "--model", "sonnet", str(worktree), str(brief))
    rest, values, payload = launched(result, calls)
    expected = list(reviewer_args)
    if "--model" in expected:
        expected[expected.index("--model") + 1] = "sonnet"
    check(result.returncode == 0 and "--model" in reviewer_args and rest == expected and rest.count("--model") == 1
          and len(values) == 1 and payload.get("model") == "sonnet" and payload.get("effort") == "high",
          "launch --model sonnet replaces the reviewer template's --model in place (one --model, one --settings) "
          "and records it in the JSON")
    _, implementer_args, _ = template_parts("implementer")
    result, calls = run("launch", "implementer", "task-implementer", "--model", "claude-sonnet-5-5",
                        str(worktree), str(brief))
    start = called(calls, "agent", "start")
    expected = list(implementer_args)
    if "--model" in expected:
        expected[expected.index("--model") + 1] = "claude-sonnet-5-5"
    check(result.returncode == 0 and start and start[0][start[0].index("--") + 1:] == expected
          and json.loads(result.stdout).get("model") == "claude-sonnet-5-5",
          "launch --model on an implementer replaces its template's model and records the full model ID")
    result, calls = run("launch", "reviewer", "task-reviewer", str(worktree), str(brief))
    rest, values, payload = launched(result, calls)
    check(result.returncode == 0 and rest == list(reviewer_args) and len(values) == 1
          and payload.get("model") == "opus",
          "without --model the reviewer argv is unchanged and the JSON records the template's model")
    no_model = base / "no model templates"
    no_model.mkdir()
    command = planner_template_text.split("command: ", 1)[1].splitlines()[0].split(" ")
    if "--model" in command:
        del command[command.index("--model"):command.index("--model") + 2]
    no_model_args = command[1:-1]
    (no_model / f"{template_prefix}planner.md").write_text(planner_template_text.replace(
        planner_template_text.split("command: ", 1)[1].splitlines()[0], " ".join(command), 1))
    result, calls = run("launch", "planner", "task-planner", "--model", "opus", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(no_model)})
    rest, values, payload = launched(result, calls)
    appended = (result.returncode == 0 and rest == no_model_args + ["--model", "opus"] and len(values) == 1
                and payload.get("model") == "opus")
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(no_model)})
    rest, values, payload = launched(result, calls)
    check(appended and result.returncode == 0 and rest == no_model_args and len(values) == 1
          and payload.get("model") == "",
          "launch --model appends it when the template has none; without --model the argv is unchanged and model is empty")
    result, calls = run("launch", "reviewer", "task-reviewer", "--model", "opus", "--effort", "medium",
                        str(worktree), str(brief))
    rest, values, payload = launched(result, calls)
    expected = list(reviewer_args)
    expected[expected.index("--model") + 1] = "opus"
    expected[expected.index("--effort") + 1] = "medium"
    check(result.returncode == 0 and rest == expected and len(values) == 1
          and payload.get("model") == "opus" and payload.get("effort") == "medium",
          "launch --model with --effort applies both and keeps the single generated --settings")
    invalid_models = [run("launch", "reviewer", "task-reviewer", *option, str(worktree), str(brief))
                      for option in (("--model", ""), ("--model", "-x"), ("--model", "--settings"), ("--model", "a b"),
                                     ("--model", "op;us"), ("--model", "x$y"), ("--model", "opus[1m]"),
                                     ("--model", "op`us`"), ("--model", "opüs"), ("--model",))]
    check(all(r.returncode == 2 and ("invalid model" in r.stderr or "--model needs" in r.stderr)
              and not called(c, "tab", "create") for r, c in invalid_models),
          "launch --model with an empty, flag-like, shell-special, non-ASCII or missing value → exit 2, no tab create")
    result, calls = run("launch", "reviewer", "task-reviewer", "--model", "gpt-6.1-sol", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(codex_templates)})
    refused_codex = (result.returncode == 2 and "codex" in result.stderr and "--model" in result.stderr
                     and not called(calls, "tab", "create"))
    result, calls = run("launch", "reviewer", "task-reviewer", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(codex_templates)})
    check(refused_codex and result.returncode == 0 and json.loads(result.stdout).get("model") == ""
          and called(calls, "agent", "start")[0][-2:] == ["--sandbox", "read-only"],
          "launch --model on a codex template → exit 2, no tab create; without it the codex JSON model is empty")
    result, _ = run("help")
    check("--model MODEL" in result.stdout, "help documents launch --model")

def sandbox():
    # Fail closed: planner and reviewer never start without an OS sandbox or with a template that
    # could replace or bypass the generated settings; squad refuses before opening a tab (exit 3).
    clear_sandbox_dir()
    def refused_before_tab(result, calls, *words):
        return (result.returncode == 3 and not called(calls, "tab", "create") and not called(calls, "agent", "start")
                and all(word in result.stderr for word in words) and not list(sandbox_dir.glob("*.json")))
    missing = {
        "Linux without bwrap": (sandbox_path("Linux", "socat"), ("bwrap",)),
        "Linux without socat": (sandbox_path("Linux", "bwrap"), ("socat",)),
        "Linux without either": (sandbox_path("Linux"), ("bwrap", "socat")),
        "macOS without sandbox-exec": (sandbox_path("Darwin", "bwrap", "socat"), ("sandbox-exec",)),
        "unsupported OS": (sandbox_path("FreeBSD", "bwrap", "socat", "sandbox-exec"), ("FreeBSD",)),
    }
    for label, (path, words) in missing.items():
        outcomes = [run("launch", role, f"task-{role}", str(worktree), str(brief), extra_env={"PATH": path})
                    for role in ("planner", "reviewer")]
        check(all(refused_before_tab(result, calls, *words) for result, calls in outcomes),
              f"{label}: planner and reviewer refused with exit 3 before any tab, no settings written")
    macos_path = sandbox_path("Darwin", "sandbox-exec")
    macos, macos_calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                             extra_env={"PATH": macos_path})
    rest, values = settings_split(agent_args(called(macos_calls, "agent", "start"), "task-planner", "claude") or [])
    unsandboxed = {role: run("launch", role, f"task-{role}", str(worktree), str(brief),
                             extra_env={"PATH": sandbox_path("Linux")})
                   for role in ("implementer-simple", "implementer", "implementer-sensitive")}
    check(macos.returncode == 0 and len(values) == 1 and unique_settings(values[0], "task-planner")
          and all(result.returncode == 0
                  and agent_args(called(calls, "agent", "start"), f"task-{role}", "claude") == template_parts(role)[1]
                  for role, (result, calls) in unsandboxed.items()),
          "macOS with sandbox-exec launches the planner sandboxed; implementers launch unchanged without any sandbox tool")
    # Bash 3.2 on macOS cannot make a heredoc in the sandbox; zsh can. The Linux cases compare the whole file without env.
    macos_settings = {}
    for role in ("planner", "reviewer"):
        for shell in ("/bin/bash", "/bin/zsh"):
            macos_report = state / f"macos-{role}-{os.path.basename(shell)}-report.md"
            result, calls = run("launch", role, f"macos-{role}", "--report", str(macos_report), str(worktree), str(brief),
                                extra_env={"PATH": macos_path, "SHELL": shell})
            values = settings_split(agent_args(called(calls, "agent", "start"), f"macos-{role}", "claude") or [])[1]
            macos_settings[role, shell] = (result.returncode == 0 and len(values) == 1 and load_settings(values[0]) == dict(
                expected_settings(macos_report, *work_trees, worktree_git_dir, common_dir, sandbox_real),
                env={"CLAUDE_CODE_SHELL": "/bin/zsh"}))
    check(all(macos_settings.values()),
          "macOS: the settings also make the role's Bash tool use /bin/zsh, whatever the user's shell, and allow no other "
          f"write than on Linux: {macos_settings}")
    clear_sandbox_dir()

    # Template flags that would replace the generated settings, bypass permissions or add writable dirs,
    # and the word the refusal names.
    unsafe_flags = {"--settings /tmp/other.json": "--settings", "--settings={}": "--settings",
                    "--setting-sources user --settings x.json": "--settings",
                    "--dangerously-skip-permissions": "--dangerously-skip-permissions",
                    "--allow-dangerously-skip-permissions": "--allow-dangerously-skip-permissions",
                    "--permission-mode bypassPermissions": "bypassPermissions",
                    "--permission-mode=bypassPermissions": "bypassPermissions", "--add-dir /tmp": "--add-dir",
                    # Drift that would run code outside the sandbox: repo hooks, MCP servers, plugins.
                    "--setting-sources project": "--setting-sources", "--setting-sources=project": "--setting-sources",
                    "--mcp-config /tmp/m.json": "--mcp-config", "--mcp-config={}": "--mcp-config",
                    "--plugin-dir /tmp": "--plugin-dir", "--plugin-dir=/tmp": "--plugin-dir",
                    # Replacing or dropping the template's own --setting-sources user.
                    "REPLACE --setting-sources user,project": "--setting-sources", "REPLACE": "--setting-sources"}
    for flags, word in unsafe_flags.items():
        write_unsafe(flags)
        outcomes = [run("launch", role, f"task-{role}", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(unsafe_templates)}) for role in ("planner", "reviewer")]
        check(all(refused_before_tab(result, calls, word) for result, calls in outcomes),
              f"planner/reviewer template with {flags} → exit 3 before any tab, no settings written")

    # Only the settings path is typed by Herdr; it is under HOME, so brief folders may have any name.
    spaced = interactive_root / "repo" / "task two" / "planner-brief.md"
    spaced.parent.mkdir(parents=True)
    spaced.write_text("Brief in a folder with a space.\n")
    shell_chars = interactive_root / "repo" / "task{a,b}" / "planner-brief.md"
    shell_chars.parent.mkdir(parents=True)
    shell_chars.write_text("Brief in a folder with brace characters.\n")
    accepted_briefs = [run("launch", "planner", "task-planner", str(worktree), str(path)) for path in (spaced, shell_chars)]
    check(all(r.returncode == 0 for r, c in accepted_briefs),
          "brief folders with spaces or shell characters are fine: the settings path does not derive from them")
    spaced_home = Path(tempfile.mkdtemp(prefix="spaced home ", dir=base))
    try:
        spaced_brief = spaced_home / ".local/share/skad-squad/interactive/run/planner-brief.md"
        spaced_brief.parent.mkdir(parents=True)
        spaced_brief.write_text("Brief.\n")
        result, calls = run("launch", "planner", "task-planner", str(worktree), str(spaced_brief),
                            extra_env={"HOME": str(spaced_home)})
        check(result.returncode == 3 and not called(calls, "tab", "create")
              and str(spaced_home) in result.stderr
              and not list((spaced_home / ".config/skad-squad/sandbox").glob("*.json")),
              "a HOME whose sandbox settings path Herdr would type unquoted → exit 3 before any tab")
    finally:
        shutil.rmtree(spaced_home)

    # A launch never reuses a settings file, whatever sits at its path; the settings folder must be a real folder.
    clear_sandbox_dir()
    sandbox_dir.mkdir(parents=True, exist_ok=True)
    target = sandbox_dir / "task-planner.abc123.json"
    elsewhere = base / "elsewhere.json"
    for label, make in (("a file", lambda: target.write_text("other")), ("a directory", lambda: target.mkdir()),
                        ("a symlink", lambda: target.symlink_to(elsewhere))):
        make()
        result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), extra_env=fixed_path)
        check(result.returncode == 3 and not called(calls, "tab", "create") and target.name in result.stderr
              and list(sandbox_dir.iterdir()) == [target] and not elsewhere.exists()
              and (target.is_dir() if label == "a directory" else target.is_symlink() if label == "a symlink" else target.read_text() == "other"),
              f"{label} already at the launch's settings path → exit 3 before any tab, left untouched")
        target.rmdir() if label == "a directory" else target.unlink()
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), extra_env=dict(fixed_path, FAKE_SUFFIX="a;b"))
    odd = result.returncode == 3 and not called(calls, "tab", "create") and not list(sandbox_dir.iterdir())
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), extra_env=fixed_path)
    check(odd and result.returncode == 0 and [path.name for path in sandbox_dir.iterdir()] == [target.name],
          "a random part that a shell could read otherwise → exit 3; a plain one names the file")
    shutil.rmtree(sandbox_dir)
    # A plain (quotable) target, so only the symlink rule can refuse it.
    real_sandbox = home / "real-sandbox"
    real_sandbox.mkdir()
    sandbox_dir.symlink_to(real_sandbox)
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief))
    check(result.returncode == 3 and not called(calls, "tab", "create") and not list(real_sandbox.iterdir())
          and "symlink" in result.stderr,
          "a symlinked settings folder → exit 3 before any tab, nothing written through it")
    sandbox_dir.unlink()

    # The folders the sandbox may write must exist before Claude Code starts (bubblewrap ignores
    # missing paths): launch creates ~/.local/share/skad-squad/interactive and the report's folder.
    # F7: the sandbox may write only the report file, so squad creates it as an empty regular file and
    # refuses (exit 2, before any tab) anything that would redirect or share that write.
    clear_sandbox_dir()
    victim = base / "victim.txt"
    victim.write_text("keep\n")
    planted = base / "planted-target"
    def report_refused(result, calls, *words):
        return (result.returncode == 2 and not called(calls, "tab", "create") and not called(calls, "agent", "start")
                and all(word in result.stderr for word in words) and not list(sandbox_dir.glob("*.json")))
    cases = {}
    def make(label, path, create):
        path.parent.mkdir(parents=True, exist_ok=True)
        create(path)
        cases[label] = path
    make("dangling symlink", state / "dangling-report.md", lambda p: p.symlink_to(planted))
    make("symlink to a file", state / "linked-report.md", lambda p: p.symlink_to(victim))
    make("directory", state / "dir-report.md", lambda p: p.mkdir())
    make("fifo", state / "fifo-report.md", lambda p: os.mkfifo(p))
    make("hard link", state / "hard-report.md", lambda p: os.link(victim, p))
    make("report with content", state / "full-report.md", lambda p: p.write_text("an earlier report\n"))
    for label, path in cases.items():
        result, calls = run("launch", "reviewer", "task-reviewer", "--report", str(path), str(worktree), str(brief))
        check(report_refused(result, calls) and victim.read_text() == "keep\n" and not planted.exists()
              and (path.is_symlink() or path.exists()),
              f"F7: a report path that is a {label} → exit 2 before any tab, nothing written through it")
    derived_dir = state / "derived-brief.md"
    derived_dir.write_text("Brief whose derived report is a directory.\n")
    (state / "derived-report.md").mkdir()
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(derived_dir))
    check(report_refused(result, calls), "F7: a derived report path that is a directory → exit 2 before any tab")
    # A symlinked folder below interactive/, even one that stays inside it, is refused as given.
    real_run = interactive_root / "real run"
    real_run.mkdir()
    linked_run = interactive_root / "repo" / "linked-run"
    linked_run.symlink_to(real_run)
    (real_run / "planner-brief.md").write_text("Brief reached through a symlinked folder.\n")
    explicit, explicit_calls = run("launch", "planner", "task-planner", "--report", str(linked_run / "r.md"),
                                   str(worktree), str(brief))
    derived, derived_calls = run("launch", "planner", "task-planner", str(worktree), str(linked_run / "planner-brief.md"))
    escaped, escaped_calls = run("launch", "planner", "task-planner", "--report",
                                 str(linked_run / ".." / ".." / "escaped-report.md"), str(worktree), str(brief))
    after_dots, after_dots_calls = run("launch", "planner", "task-planner", "--report",
                                       str(state / ".." / "linked-run" / "r2.md"), str(worktree), str(brief))
    check(report_refused(explicit, explicit_calls, str(linked_run)) and report_refused(derived, derived_calls, str(linked_run))
          and report_refused(escaped, escaped_calls) and report_refused(after_dots, after_dots_calls, str(linked_run))
          and not any((real_run / name).exists() for name in ("r.md", "r2.md", "planner-report.md"))
          and not (interactive_root / "escaped-report.md").exists(),
          "F7: a report path through a symlinked folder below interactive/ (explicit, derived, followed by .. or "
          "reached after ..) "
          "→ exit 2 before any tab")
    accepted_alias, alias_calls = run("launch", "planner", "task-planner", "--report",
                                      str(interactive_root / "repo" / "task" / ".." / "task" / "alias-report.md"),
                                      str(worktree), str(brief))
    check(accepted_alias.returncode == 0 and (state / "alias-report.md").is_file(),
          "F7: .. between real folders below interactive/ is fine")
    # The relaunch after agent_not_ready finds its own empty report and accepts it.
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief))
    check(result.returncode == 0 and (state / "planner-report.md").is_file() and (state / "planner-report.md").stat().st_size == 0,
          "F7: an existing empty report (a relaunch) is accepted")

    # F8: git before 2.36 has no `worktree list -z`; squad then reads git's own worktree records.
    old_git = base / "old git"
    old_git.mkdir()
    real_git = shutil.which("git", path=os.pathsep.join(clean_path))
    stub(old_git / "git", f'''for arg in "$@"; do
    if [ "$arg" = -z ]; then
        echo "error: unknown switch z" >&2
        exit 129
    fi
done
exec "{real_git}" "$@"''')
    clear_sandbox_dir()
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        extra_env={"PATH": os.pathsep.join([str(fake_bin), str(old_git)] + clean_path)})
    check(result.returncode == 0
          and load_settings(json.loads(result.stdout)["sandbox_settings"]) == expected_settings(
              state / "planner-report.md", *work_trees, worktree_git_dir, common_dir, sandbox_real),
          "F8: with a git that has no worktree list -z, denyWrite still names every work tree"
          + ("" if result.returncode == 0 else f" ({result.stderr.strip()})"))

def turns():
    victim = base / "victim.txt"
    victim.write_text("keep\n")
    # N7: a successful close removes the settings file that the role's record names, and the record; refusals and
    # failures keep them. Roles launched before the names were unique have <name>.json.
    planner_record = state_root / "dispatch/task-planner.json"
    def close_recorded(scenario, path, tab_id="w1:t9"):
        # The exit code, whether the file at path is still there, whether the record is, and stderr.
        planner_record.parent.mkdir(parents=True, exist_ok=True)
        planner_record.write_text(json.dumps({"name": "task-planner", "tab": tab_id, "pane": "w1:p9", "sandbox_settings": str(path)}))
        result, calls = run("close", "task-planner", scenario=scenario)
        return result.returncode, os.path.lexists(path), planner_record.exists(), result.stderr
    def settings_after_close(scenario, tab_id="w1:t9"):
        outcomes = []
        for file_name in ("task-planner.json", "task-planner.Ab12Cd.json"):
            sandbox_dir.mkdir(parents=True, exist_ok=True)
            path = Path(sandbox_real) / file_name
            path.write_text("{}")
            outcomes.append(close_recorded(scenario, path, tab_id)[:3])
        return outcomes
    close_ok = {"agent get": ok({"type": "agent_info", "agent": {"name": "task-planner", "agent_status": "idle",
                                                                 "workspace_id": "w1", "tab_id": "w1:t9", "pane_id": "w1:p9"}}),
                "tab get": ok({"type": "tab_info", "tab": {"tab_id": "w1:t9", "label": "task-planner"}}),
                "agent list": ok({"type": "agent_list", "agents": []})}
    close_foreign = dict(close_ok, **{"tab get": ok({"type": "tab_info", "tab": {"tab_id": "w1:t9", "label": "other"}})})
    labelled = {"tab_id": "w1:t5", "label": "task-planner", "workspace_id": "w1", "number": 1, "focused": False,
                "pane_count": 1, "agent_status": "unknown"}
    close_fallback = {"agent get": herdr_error("agent_not_found"),
                      "tab list": [ok({"type": "tab_list", "tabs": [labelled]}), ok({"type": "tab_list", "tabs": []})]}
    outcomes = [settings_after_close(close_ok), settings_after_close(close_fallback, "w1:t5"), settings_after_close(close_foreign)]
    check(outcomes == [[(0, False, False)] * 2, [(0, False, False)] * 2, [(4, True, True)] * 2],
          f"N7: close removes the recorded settings file, old or new name (also on the labelled-tab fallback), and keeps it when it refuses: {outcomes}")
    # Whatever the record says, close deletes nothing but a regular file of this role in the settings folder.
    clear_sandbox_dir()
    real_folder = Path(sandbox_real)
    outside_file, other_role = home / "task-planner.json", real_folder / "task-reviewer.Ab12Cd.json"
    longer_name, hc_file = real_folder / "task-planner-2.Ab12Cd.json", real_folder / "task-planner.Ab12Cd.hc.json"
    nested, user_file = real_folder / "sub/task-planner.json", real_folder / "task-planner.notes.json"
    nested.parent.mkdir()
    for path in (outside_file, other_role, longer_name, hc_file, nested, user_file):
        path.write_text("keep")
    link = real_folder / "task-planner.Li12nk.json"
    link.symlink_to(victim)
    foreign_paths = (outside_file, other_role, longer_name, hc_file, nested, user_file, link, f"{sandbox_real}/../../../task-planner.json",
                     f"{sandbox_real}/sub/../task-reviewer.Ab12Cd.json")
    outcomes = {str(path): close_recorded(close_ok, path) for path in foreign_paths}
    check(all(outcome[:3] == (0, True, False) and "kept" in outcome[3] for outcome in outcomes.values()) and victim.read_text() == "keep\n",
          "close keeps a recorded settings path outside the folder, of another role or app, or that is a link, and says so"
          + "".join(f" ({path}: {outcome})" for path, outcome in outcomes.items() if outcome[:3] != (0, True, False)))
    own_file = real_folder / "task-planner.Ab12Cd.json"
    own_file.write_text("{}")
    other_tab = close_recorded(close_ok, own_file, "w1:t4")
    planner_record.unlink()
    result, calls = run("close", "task-planner", scenario=close_ok)
    check(other_tab[:3] == (0, True, True) and "kept" in other_tab[3] and result.returncode == 0 and own_file.exists(),
          "close keeps the settings file of a record for another tab, whose role may be running, and of no record at all")
    outside_file.unlink()
    clear_sandbox_dir()

    fresh_home = Path(tempfile.mkdtemp(prefix="fresh-home-"))
    try:
        fresh_brief = fresh_home / "planner-brief.md"
        fresh_brief.write_text("Brief.\n")
        fresh_report = fresh_home / ".local/share/skad-squad/interactive/new/planner-report.md"
        result, calls = run("launch", "planner", "task-planner", "--report", str(fresh_report), str(worktree),
                            str(fresh_brief), extra_env={"HOME": str(fresh_home)})
        settings = load_settings(json.loads(result.stdout or "{}").get("sandbox_settings", ""))
        check(result.returncode == 0 and fresh_report.is_file() and fresh_report.stat().st_size == 0 and settings is not None
              and settings["sandbox"]["filesystem"]["allowWrite"] == [os.path.realpath(fresh_report)],
              "launch creates interactive/, the report's folder and the empty report, and allows writes only to it")
    finally:
        shutil.rmtree(fresh_home)

    taken = {"agent list": ok({"type": "agent_list", "agents": [
        {"name": "task-planner", "agent_status": "idle", "workspace_id": "w1", "tab_id": "w1:t4", "pane_id": "w1:p4"}]})}
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), scenario=taken)
    check(result.returncode == 4 and "squad prompt" in result.stderr and not called(calls, "tab", "create"),
          "name taken → exit 4, no tab create")

    clear_sandbox_dir()
    planner_record.unlink(missing_ok=True)
    not_ready = {"agent start": herdr_error("agent_not_ready", "startup dialog")}
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), scenario=not_ready)
    recorded = json.loads(planner_record.read_text()) if planner_record.is_file() else {}
    check(result.returncode == 6 and not called(calls, "tab", "close") and not called(calls, "agent", "prompt") and not result.stdout
          and "w1:t9" in result.stderr and "w1:p9" in result.stderr and "squad close task-planner" in result.stderr
          and [str(path) for path in Path(sandbox_real).iterdir()] == [recorded.get("sandbox_settings")],
          "agent_not_ready → exit 6, tab kept (no tab close), its settings file kept and recorded")
    nobody, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        scenario=dict(not_ready, **{"agent get": herdr_error("agent_not_found")}))
    check(nobody.returncode == 6 and not called(calls, "tab", "close")
          and json.loads(planner_record.read_text())["sandbox_settings"] != recorded.get("sandbox_settings"),
          "agent_not_ready and no live agent of that name → exit 6, tab kept, and the launch replaces an older record")
    Path(recorded.get("sandbox_settings") or os.devnull + "/none").unlink(missing_ok=True)
    collected, _ = run("collect", "task-planner", scenario={"agent wait": ok({"type": "agent_info", "agent": {"agent_status": "blocked"}})})
    result, calls = run("close", "task-planner", scenario=dict(close_fallback, **{"tab list": [
        ok({"type": "tab_list", "tabs": [dict(labelled, tab_id="w1:t9")]}), ok({"type": "tab_list", "tabs": []})]}))
    check((collected.returncode, collected.stdout) == (6, "blocked\n") and result.returncode == 0
          and not list(sandbox_dir.iterdir()) and not planner_record.exists(),
          "after agent_not_ready collect reports blocked, and close removes the settings file and the record")

    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        scenario={"agent start": herdr_error("agent_start_failed")})
    closed_tab = (result.returncode == 1 and called(calls, "tab", "close") == [["tab", "close", "w1:t9"]]
                  and "agent_start_failed" in result.stderr and "closed the tab" in result.stderr
                  and not called(calls, "agent", "prompt") and not list(sandbox_dir.iterdir()))
    no_tab, _ = run("launch", "planner", "task-planner", str(worktree), str(brief), scenario={"tab create": herdr_error("server_error")})
    closed_tab = closed_tab and no_tab.returncode == 1 and not list(sandbox_dir.iterdir())
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        scenario={"agent start": herdr_error("agent_start_failed"), "tab close": herdr_error("tab_busy")})
    check(closed_tab and result.returncode == 1 and "could not close the tab" in result.stderr and len(list(sandbox_dir.iterdir())) == 1,
          "agent start failure → created tab closed (or reported if it cannot be), exit 1; the settings file goes only with the tab")
    clear_sandbox_dir()

    # A new tab's shell needs a moment before herdr can start an agent in it: agent_pane_busy is retried.
    # `sleep` is stubbed to record its argument, so these cases take no real time.
    sleep_bin, sleep_log = base / "sleep bin", base / "sleep.log"
    sleep_bin.mkdir()
    stub(sleep_bin / "sleep", 'printf "%s\\n" "$1" >>"$FAKE_SLEEP_LOG"')
    busy = herdr_error("agent_pane_busy", "agent target pane w1:p9 is not an available shell")
    def launch_starts(*starts, **scenario):
        # The same settings path each time, so that whole outputs can be compared.
        sleep_log.write_text("")
        clear_sandbox_dir()
        result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                            scenario=dict(scenario, **{"agent start": list(starts)}),
                            extra_env={"PATH": os.pathsep.join([str(sleep_bin), fixed_path["PATH"]]), "FAKE_SLEEP_LOG": str(sleep_log)})
        return result, calls, [float(line) for line in sleep_log.read_text().splitlines()]
    agent_started = ok({"type": "agent_started", "agent": {"name": "task-planner"}, "argv": []})
    first, first_calls, first_sleeps = launch_starts(agent_started)
    result, calls, sleeps = launch_starts(busy, busy, agent_started)
    starts = called(calls, "agent", "start")
    check(first.returncode == 0 and not first_sleeps and result.returncode == 0 and result.stdout == first.stdout
          and len(starts) == 3 and [c for i, c in enumerate(calls) if c not in calls[:i]] == first_calls
          and len(called(calls, "tab", "create")) == 1 and sleeps == [0.25, 0.25]
          and len(result.stderr.splitlines()) <= len(first.stderr.splitlines()) + 1,
          "agent_pane_busy, then started → same pane retried every 0.25 s, launch goes on as usual with one note at most")

    result, calls, sleeps = launch_starts(busy)
    closed_tab = (result.returncode == 1 and called(calls, "tab", "close") == [["tab", "close", "w1:t9"]]
                  and "did not become ready" in result.stderr and "10 s" in result.stderr
                  and "closed the tab" in result.stderr and not called(calls, "agent", "prompt"))
    check(closed_tab and len(called(calls, "tab", "create")) == 1 and 9 <= sum(sleeps) <= 11
          and len(called(calls, "agent", "start")) == len(sleeps) + 1,
          "agent_pane_busy for about 10 s → tab closed, exit 1, says the shell did not become ready")
    result, calls, sleeps = launch_starts(busy, **{"tab close": herdr_error("tab_busy")})
    check(result.returncode == 1 and "did not become ready" in result.stderr and "could not close the tab" in result.stderr,
          "agent_pane_busy to the end and the tab cannot be closed → reported, exit 1")

    for before in ((), (busy, busy)):
        label = f"after {len(before)} busy answers"
        result, calls, sleeps = launch_starts(*before, herdr_error("agent_not_ready", "startup dialog"))
        check(result.returncode == 6 and len(called(calls, "agent", "start")) == len(before) + 1
              and not called(calls, "tab", "close") and not called(calls, "agent", "prompt"),
              f"agent_not_ready {label} → not retried, exit 6, tab kept")
        result, calls, sleeps = launch_starts(*before, herdr_error("agent_start_failed"))
        check(result.returncode == 1 and len(called(calls, "agent", "start")) == len(before) + 1
              and called(calls, "tab", "close") == [["tab", "close", "w1:t9"]] and "agent_start_failed" in result.stderr
              and "did not become ready" not in result.stderr,
              f"another start error {label} → not retried, tab closed, exit 1")

    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), scenario={
        "tab create": ok({"type": "tab_created", "tab": {"tab_id": "w1:t9", "label": "task-planner"}, "root_pane": {}})})
    no_pane = (result.returncode == 1 and called(calls, "tab", "close") == [["tab", "close", "w1:t9"]]
               and not called(calls, "agent", "start"))
    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief), scenario={
        "tab create": ok({"type": "tab_created", "tab": {}, "root_pane": {"pane_id": "w1:p9"}})})
    check(no_pane and result.returncode == 1 and not called(calls, "tab", "close") and not called(calls, "agent", "start"),
          "tab create without a pane id → the created tab is closed, exit 1; without a tab id nothing is closed")

    result, calls = run("launch", "planner", "task-planner", str(worktree), str(brief),
                        scenario={"agent prompt": herdr_error("agent_prompt_stalled")})
    stalled = result.returncode == 7 and not called(calls, "tab", "close")
    result, calls = run("prompt", "task-planner", "more work", scenario={"agent prompt": herdr_error("agent_prompt_stalled")})
    check(stalled and result.returncode == 7, "prompt stalled → exit 7")
    result, calls = run("prompt", "task-planner", "more work", scenario={"agent prompt": herdr_error("agent_blocked")})
    check(result.returncode == 6, "prompt to a blocked agent → exit 6")

    # A role still idle right after submission: success only once working is observed;
    # no start within the bound → exit 7.
    def launch_planner(scenario):
        return run("launch", "planner", "task-planner", str(worktree), str(brief), scenario=scenario)
    late_start = {"prompt states": ["idle", "idle", "idle", "working", "working", "done"]}
    outcomes = {}
    for label, command in (("launch", launch_planner), ("prompt", lambda s: run("prompt", "task-planner", "more work", scenario=s))):
        result, calls = command(late_start)
        prompt = called(calls, "agent", "prompt")
        outcomes[label] = (result.returncode == 0 and len(prompt) == 1 and prompt[0][4:] == started
                           and not called(calls, "agent", "wait") and "working" in result.stderr)
    check(all(outcomes.values()), "a role still idle right after submission: launch and prompt succeed only after working is observed")
    never = {"prompt states": ["idle", "idle", "idle"]}
    unmatched = {"prompt states": ["idle", "unknown", "unknown"]}
    returned_idle = {"agent prompt": ok({"type": "agent_prompted", "agent": {"agent_status": "idle"}})}
    no_start = []
    for scenario in (never, unmatched, returned_idle, {"agent prompt": herdr_error("timeout")}):
        for result, calls in (launch_planner(scenario), run("prompt", "task-planner", "more work", scenario=scenario)):
            no_start.append(result.returncode == 7 and not result.stdout and "squad status task-planner" in result.stderr
                            and not called(calls, "tab", "close"))
    check(all(no_start) and len(no_start) == 8,
          "no turn start within the bound (stalled, unmatched, idle or timeout) → launch and prompt exit 7, tab kept")
    turn_started = []
    for status in ("blocked", "done"):
        scenario = {"agent prompt": ok({"type": "agent_prompted", "agent": {"agent_status": status}})}
        result, calls = launch_planner(scenario)
        prompted, _ = run("prompt", "task-planner", "more work", scenario=scenario)
        turn_started.append(result.returncode == 0 and json.loads(result.stdout)["name"] == "task-planner"
                            and prompted.returncode == 0 and status in result.stderr)
    check(all(turn_started), "a turn already blocked or done after submission counts as started for launch and prompt")

    # Prompt, wait and read.
    answer = state / "answer.txt"
    answer.write_text("Answer: option 1.\n")
    result, calls = run("prompt", "--wait", "task-planner", "--file", str(answer),
                        scenario={"agent prompt": ok({"type": "agent_prompted", "agent": {"agent_status": "idle"}})})
    check(result.returncode == 0 and result.stdout.strip() == "idle"
          and called(calls, "agent", "prompt") == [["agent", "prompt", "task-planner", "Answer: option 1.", "--wait", "--timeout", "540000"]],
          "prompt --wait --file sends the file and prints the settled status")
    result, calls = run("prompt", "--timeout", "1000", "task-planner", "--wait", "--", "--text starting with dashes")
    check(result.returncode == 124 and result.stdout.strip() == "working"
          and called(calls, "agent", "prompt") == [["agent", "prompt", "task-planner", "--text starting with dashes",
                                                    "--wait", "--timeout", "1000"]],
          "prompt options may appear anywhere and -- ends them; still working → 124")
    result, calls = run("prompt", "task-planner")
    check(result.returncode == 2 and not called(calls, "agent", "prompt"), "prompt without text → exit 2")
    statuses = {"idle": 0, "done": 0, "blocked": 6, "working": 124, "unknown": 124}
    waits = {status: run("wait", "task-planner", scenario={"agent wait": ok({"type": "agent_info", "agent": {"agent_status": status}})})
             for status in statuses}
    timeout_result, timeout_calls = run("wait", "--timeout", "2000", "task-planner",
                                        scenario={"agent wait": herdr_error("wait_timeout")})
    check(all(waits[s][0].returncode == code and waits[s][0].stdout.strip() == s for s, code in statuses.items())
          and called(waits["idle"][1], "agent", "wait") == [["agent", "wait", "task-planner", "--timeout", "540000"]]
          and timeout_result.returncode == 124 and timeout_result.stdout.strip() == "working"
          and called(timeout_calls, "agent", "wait")[0][-1] == "2000",
          "wait idle→0 / blocked→6 / timeout→124")
    result, calls = run("wait", "ghost", scenario={"agent wait": herdr_error("agent_not_found")})
    check(result.returncode == 5, "unknown agent → exit 5")
    result, calls = run("read", "task-planner")
    raw_result, raw_calls = run("read", "--lines", "50", "task-planner", "--source", "visible",
                                scenario={"agent read": {"stdout": "plain text output", "code": 0}})
    check(result.returncode == 0 and result.stdout == "role output line\nsecond line\n"
          and called(calls, "agent", "read") == [["agent", "read", "task-planner", "--source", "recent-unwrapped", "--lines", "40"]]
          and raw_result.stdout.strip() == "plain text output"
          and called(raw_calls, "agent", "read") == [["agent", "read", "task-planner", "--source", "visible", "--lines", "50"]],
          "read prints text")
    result, calls = run("read", "--source", "everything", "task-planner")
    check(result.returncode == 2 and not called(calls, "agent", "read"), "read rejects an unknown source")

def commands():
    # Status and close.
    result, calls = run("status", scenario=listing)
    single, single_calls = run("status", "task-planner")
    check(result.returncode == 0 and result.stdout == "task-planner\tworking\tw1:t2\tw1:p2\n"
          and single.stdout == "task-planner\tidle\tw1:t9\tw1:p9\n"
          and called(single_calls, "agent", "get") == [["agent", "get", "task-planner"]],
          "status lists only the coordinator workspace")
    result, calls = run("close", "task-planner", scenario=close_scenario())
    closed = (result.returncode == 0 and result.stdout.strip() == "closed task-planner w1:t9"
              and called(calls, "tab", "close") == [["tab", "close", "w1:t9"]] and called(calls, "agent", "list"))
    refusals = [run("close", "task-planner", scenario=close_scenario(**kwargs)) for kwargs in
                ({"workspace": "w2"}, {"label": "someone-else"}, {"tab": "w1:t1"})]
    check(closed and all(r.returncode == 4 and not called(c, "tab", "close") for r, c in refusals),
          "close succeeds; refuses foreign workspace, mismatched label, or own tab (no tab close call)")
    result, calls = run("close", "task-planner", scenario=close_scenario(remaining=("task-planner",)))
    check(result.returncode == 1, "close fails when the agent is still listed afterwards")

    # Without a live agent of that name (e.g. after agent_not_ready), close falls back to the
    # unique tab of the coordinator's workspace labelled with the name, never its own tab.
    def tab(tab_id, label, workspace="w1"):
        return {"tab_id": tab_id, "label": label, "workspace_id": workspace, "number": 1, "focused": False,
                "pane_count": 1, "agent_status": "unknown"}
    def fallback_scenario(*tabs, after=None):
        listing = ok({"type": "tab_list", "tabs": list(tabs)})
        remaining = ok({"type": "tab_list", "tabs": list(after if after is not None else [])})
        return {"agent get": herdr_error("agent_not_found"), "tab list": [listing, remaining]}
    coordinator_tab, other_tab = tab("w1:t1", "coordinator"), tab("w1:t6", "task-reviewer")
    result, calls = run("close", "task-planner", scenario=fallback_scenario(
        coordinator_tab, tab("w1:t5", "task-planner"), other_tab, tab("w2:t5", "task-planner", "w2"),
        after=[coordinator_tab, other_tab]))
    check(result.returncode == 0 and result.stdout.strip() == "closed task-planner w1:t5"
          and called(calls, "tab", "list")[0] == ["tab", "list", "--workspace", "w1"]
          and called(calls, "tab", "close") == [["tab", "close", "w1:t5"]],
          "close falls back to the unique labelled tab when no agent has the name")
    result, calls = run("close", "task-planner", scenario=fallback_scenario(
        tab("w1:t5", "task-planner"), tab("w1:t7", "task-planner")))
    ambiguous = result.returncode == 4 and not called(calls, "tab", "close")
    result, calls = run("close", "task-planner", scenario=fallback_scenario(tab("w1:t1", "task-planner")))
    check(ambiguous and result.returncode == 4 and "own tab" in result.stderr and not called(calls, "tab", "close"),
          "close fallback refuses several labelled tabs and the coordinator's own tab")
    result, calls = run("close", "task-planner", scenario=fallback_scenario(coordinator_tab, tab("w2:t5", "task-planner", "w2")))
    none = result.returncode == 5 and not called(calls, "tab", "close")
    result, calls = run("close", "task-planner", scenario={"agent get": herdr_error("server_error")})
    check(none and result.returncode == 1 and not called(calls, "tab", "list") and not called(calls, "tab", "close"),
          "close fallback: no labelled tab → exit 5; other agent get errors do not fall back")
    result, calls = run("close", "task-planner", scenario=fallback_scenario(
        tab("w1:t5", "task-planner"), after=[tab("w1:t5", "task-planner")]))
    check(result.returncode == 1 and called(calls, "tab", "close") == [["tab", "close", "w1:t5"]],
          "close fallback fails when the tab is still listed afterwards")

    # --level: the model and effort of roles.md's table, for the roles that level uses.
    def level_launch(role, *flags):
        path = state / f"{role}-level-brief.md"
        path.write_text("Brief.\n")
        result, calls = run("launch", *flags, role, "task-level", str(worktree), str(path))
        if result.returncode != 0:
            return result.returncode, bool(called(calls, "tab", "create"))
        argv = called(calls, "agent", "start")[0]
        printed = json.loads(result.stdout)
        used = (argv[argv.index("--model") + 1], argv[argv.index("--effort") + 1])
        return used if used == (printed["model"], printed["effort"]) and argv.count("--model") == argv.count("--effort") == 1 else None
    expected_levels = {
        ("implementer-simple", "--level", "N1"): ("opus", "medium"),
        ("implementer-simple", "--level", "N1", "--docs"): ("opus", "medium"),
        ("implementer", "--level", "N2"): ("opus", "medium"),
        ("implementer", "--level", "N2", "--docs"): ("sonnet", "high"),
        ("reviewer", "--level", "N2"): ("opus", "high"),
        ("reviewer", "--level", "N2", "--docs"): ("opus", "medium"),
        ("planner", "--level", "N3"): ("opus", "high"),
        ("implementer", "--level", "N3"): ("opus", "high"),
        ("implementer-sensitive", "--level", "N3"): ("opus", "high"),
        ("reviewer", "--level", "N3"): ("opus", "high"),
        ("reviewer", "--level", "N2", "--delta"): ("opus", "medium"),
        ("reviewer", "--level", "N3", "--delta"): ("opus", "medium"),
        ("reviewer", "--level", "N3", "--delta", "--sensitive"): ("opus", "high"),
        ("planner", "--level", "N3", "--effort", "medium"): ("opus", "medium"),
        ("implementer", "--effort", "low", "--model", "haiku", "--level", "N2"): ("haiku", "low"),
    }
    wrong = {case: got for case, want in expected_levels.items() if (got := level_launch(*case)) != want}
    check(not wrong, "launch --level picks the table's model and effort; explicit flags win" + (f": {wrong}" if wrong else ""))
    refused_levels = [("planner", "--level", "N2"), ("implementer-sensitive", "--level", "N2"), ("reviewer", "--level", "N1"),
                      ("implementer", "--level", "N1"), ("implementer-simple", "--level", "N2"), ("implementer", "--level", "N0"),
                      ("implementer", "--level", "N3", "--docs"), ("implementer", "--level", "N2", "--delta"),
                      ("reviewer", "--level", "N1", "--delta"), ("reviewer", "--level", "N3", "--docs", "--delta"),
                      ("reviewer", "--level", "N2", "--delta", "--sensitive"), ("reviewer", "--level", "N3", "--sensitive"),
                      ("reviewer", "--delta"), ("implementer", "--docs"), ("reviewer", "--level")]
    wrong = {case: got for case in refused_levels if (got := level_launch(*case)) != (2, False)}
    check(not wrong, "launch --level refuses levels, roles and flags that do not go together, before any tab" + (f": {wrong}" if wrong else ""))
    result, calls = run("launch", "--level", "N2", "implementer", "task-level", str(worktree), str(brief),
                        extra_env={"SQUAD_TEMPLATES_DIR": str(codex_level_templates)})
    check(result.returncode == 2 and "--level applies only to claude" in result.stderr and not called(calls, "tab", "create"),
          "launch --level refuses a codex template before any tab")

    # brief: a skeleton with the facts filled in; works outside Herdr and never overwrites.
    head = subprocess.run(git + ["-C", str(worktree), "rev-parse", "HEAD"], env=env, check=True, text=True,
                          capture_output=True).stdout.strip()
    new_brief = state / "new folder" / "implementer-brief.md"
    result, calls = run("brief", "--base", "main", "implementer", str(worktree), str(new_brief), drop_env=("HERDR_ENV",))
    text = new_brief.read_text() if new_brief.is_file() else ""
    marker = "<!-- squad: fill in -->"
    check(result.returncode == 0 and result.stdout.strip() == os.path.realpath(new_brief) and not calls
          and all(line in text for line in (f"# Brief: implementer\n", f"- Worktree: {worktree_real}\n", f"- Base: main ({head})\n",
                                            f"- HEAD at briefing: {head}\n",
                                            f"- Report: {os.path.realpath(new_brief.parent)}/implementer-report.md\n"))
          and text.count(marker) == text.count("\n## ") == 5
          and "run only the tests that cover the changed files" in text and "left to\nthe coordinator" in text and new_brief.stat().st_mode & 0o777 == 0o600,
          "brief writes a private skeleton with worktree, base, SHA and report path, also outside Herdr")
    result, calls = run("launch", "implementer", "task-level", str(worktree), str(new_brief))
    unfilled = result.returncode == 2 and "fill in" in result.stderr and not called(calls, "tab", "create")
    new_brief.write_text(text.replace(marker, "Done."))
    result, calls = run("launch", "implementer", "task-level", str(worktree), str(new_brief))
    check(unfilled and result.returncode == 0, "launch refuses a brief with sections still to fill in, and takes it once filled")
    dangling, link_target = state / "link-brief.md", state / "link-target.md"
    dangling.symlink_to(link_target)
    bad_briefs = [run("brief", *args)[0].returncode for args in (
        ("--base", "main", "implementer", str(worktree), str(new_brief)),
        ("--base", "main", "implementer", str(worktree), str(dangling)),
        ("--base", "main", "implementer", str(worktree), str(worktree / "x-brief.md")),
        ("--base", "no-such-ref", "implementer", str(worktree), str(state / "a-brief.md")),
        ("--base", "--all", "implementer", str(worktree), str(state / "a-brief.md")),
        ("--base", "main", "tester", str(worktree), str(state / "a-brief.md")),
        ("--base", "main", "implementer", str(base), str(state / "a-brief.md")),
        ("implementer", str(worktree), str(state / "a-brief.md")))]
    check(bad_briefs == [2] * 8 and "Done." in new_brief.read_text() and not link_target.exists()
          and not (worktree / "x-brief.md").exists() and not (state / "a-brief.md").exists(),
          f"brief never overwrites or follows a link, and refuses the worktree, bad refs, roles and usage: {bad_briefs}")

    # collect: wait, then the report recorded by launch.
    collect_brief = state / "collect-brief.md"
    collect_brief.write_text("Brief.\n")
    collect_report = state / "collect-report.md"
    record = state_root / "dispatch" / "task-collect.json"
    result, calls = run("launch", "implementer", "task-collect", str(worktree), str(collect_brief))
    check(result.returncode == 0 and record.is_file() and json.loads(record.read_text()) == json.loads(result.stdout)
          and record.stat().st_mode & 0o777 == 0o600, "launch records its JSON line privately for collect")
    missing, _ = run("collect", "task-collect")
    collect_report.write_text("")
    empty, _ = run("collect", "task-collect")
    collect_report.write_text("".join(f"line {n}\n" for n in range(1, 6)))
    launched = record.stat().st_mtime
    os.utime(collect_report, (launched - 60, launched - 60))
    old, _ = run("collect", "task-collect")
    check([r.returncode for r in (missing, empty, old)] == [8, 8, 8] and not (missing.stdout + empty.stdout + old.stdout)
          and "squad read task-collect" in missing.stderr,
          "collect exits 8 for a report that is missing, empty or older than the launch")
    os.utime(collect_report, (launched + 1, launched + 1))
    result, calls = run("collect", "task-collect")
    short, _ = run("collect", "--lines", "2", "task-collect")
    check(result.returncode == 0 and result.stdout == f"{os.path.realpath(collect_report)}\n\n" + collect_report.read_text()
          and "more lines" not in result.stderr and called(calls, "agent", "wait") == [["agent", "wait", "task-collect", "--timeout", "540000"]]
          and short.stdout.endswith("\n\nline 1\nline 2\n") and "3 more lines" in short.stderr,
          "collect waits, prints the report's path and first lines, and says how many are left")
    collected = {status: run("collect", "task-collect", scenario={"agent wait": ok({"type": "agent_info", "agent": {"agent_status": status}})})[0]
                 for status in ("done", "blocked", "working", "unknown")}
    timed_out, _ = run("collect", "--timeout", "2000", "task-collect", scenario={"agent wait": herdr_error("wait_timeout")})
    gone, _ = run("collect", "task-collect", scenario={"agent wait": herdr_error("agent_not_found")})
    check({s: r.returncode for s, r in collected.items()} == {"done": 0, "blocked": 6, "working": 124, "unknown": 124}
          and collected["blocked"].stdout == "blocked\n" and (timed_out.returncode, timed_out.stdout) == (124, "working\n")
          and gone.returncode == 5, "collect keeps wait's output and exit codes when the turn has not settled")
    other_pane, _ = run("collect", "task-collect", scenario={"agent get": ok({"type": "agent_info", "agent": {
        "name": "task-collect", "agent_status": "idle", "workspace_id": "w1", "tab_id": "w1:t7", "pane_id": "w1:p7"}})})
    unrecorded, _ = run("collect", "never-launched")
    check(other_pane.returncode == 4 and not other_pane.stdout and unrecorded.returncode == 5,
          "collect refuses an agent in another pane than the launch, or without a record")
    result, calls = run("close", "task-collect", scenario=close_scenario(label="task-collect"))
    check(result.returncode == 0 and not record.exists() and collect_report.exists(),
          "close removes the dispatch record and keeps the report")
    record.mkdir()
    collect_report.unlink()
    result, calls = run("launch", "implementer", "task-collect", str(worktree), str(collect_brief))
    check(result.returncode == 0 and "cannot write the dispatch record" in result.stderr and record.is_dir()
          and not list(record.iterdir()) and called(calls, "agent", "prompt"),
          "launch still sends the assignment when the record cannot be written, and says so")
    record.rmdir()

    # Invocation from other shells.
    for shell in ("bash", "zsh"):
        if not shutil.which(shell):
            print(f"SKIP invocation from {shell}: not installed")
            continue
        result, calls = run("status", shell=shell, scenario=listing)
        check(result.returncode == 0 and result.stdout == "task-planner\tworking\tw1:t2\tw1:p2\n",
              f"invocation from {shell}")

def verify():
    # verify: run a command at a clean HEAD outside the sandbox and keep the evidence; works outside Herdr.
    checked = base / "verify repo"
    subprocess.run(git + ["init", "-q", str(checked)], env=env, check=True)
    evidence = state / "verify"
    no_commit = run("verify", str(checked), str(evidence / "no-commit.txt"), "--", "true", drop_env=("HERDR_ENV",))[0]
    (checked / ".gitignore").write_text("ignored\n")
    (checked / "tracked").write_text("one\n")
    (checked / "folder").mkdir()
    (checked / "folder/file").write_text("x\n")
    subprocess.run(git + ["-C", str(checked), "add", "."], env=env, check=True)
    subprocess.run(git + ["-C", str(checked), "commit", "-q", "-m", "init"], env=env, check=True)
    (checked / "ignored").write_text("fine\n")
    checked_real = os.path.realpath(checked)
    def checked_git(*args):
        return subprocess.run(git + ["-C", str(checked), *args], env=env, check=True, text=True, capture_output=True).stdout.strip()
    checked_head = checked_git("rev-parse", "HEAD")
    def verify(name, *command, options=(), **kwargs):
        path = evidence / name
        result, calls = run("verify", *options, str(checked), str(path), "--", *command, drop_env=("HERDR_ENV",), **kwargs)
        return result, calls, path.read_text(errors="replace") if path.is_file() else ""
    probe = ("import os, sys; print(os.getcwd()); print(sys.argv[1:]); print(repr(sys.stdin.read())); "
             "sys.stdout.flush(); print('to stderr', file=sys.stderr)")
    arguments = ["two words", "$(touch pwned)", "", "*", "a;b", "--lines"]
    result, calls, text = verify("pass.txt", sys.executable, "-c", probe, *arguments)
    out_lines = result.stdout.splitlines()
    command_line = next((line for line in text.splitlines() if line.startswith("- Command: ")), "")
    requoted = subprocess.run(["bash", "-c", 'eval "set -- $1"; printf "%s\\0" "$@"', "_", command_line[len("- Command: "):]],
                              text=True, capture_output=True, cwd=base).stdout.split("\0")[:-1]
    check(result.returncode == 0 and not calls and len(out_lines) == 2 and out_lines[0] == os.path.realpath(evidence / "pass.txt")
          and "PASSED" in out_lines[1] and checked_head in out_lines[1] and "exit code 0" in out_lines[1],
          "verify outside Herdr: exit 0, no herdr calls, and only the path and a one-line verdict on stdout")
    check(f"{checked_real}\n{arguments!r}\n''\nto stderr\n" in text and not (checked / "pwned").exists(),
          "verify runs the argv unchanged, without a shell, in the worktree, with an empty stdin, and keeps stdout and stderr")
    check(all(line in text for line in (f"- Worktree: {checked_real}\n", f"- HEAD: {checked_head}\n", "- Exit code: 0\n", "- Duration: "))
          and requoted == [sys.executable, "-c", probe, *arguments] and text.splitlines()[-1].endswith(": " + out_lines[1])
          and (evidence / "pass.txt").stat().st_mode & 0o777 == 0o600,
          "verify's private file holds worktree, SHA, unambiguous command, exit code, duration and, last, the verdict")

    many = "import sys; [print('row', n) for n in range(1, 101)]; sys.exit(3)"
    result, calls, text = verify("fail.txt", sys.executable, "-c", many)
    short, _, _ = verify("fail-short.txt", sys.executable, "-c", many, options=("--lines", "2"))
    rows = [f"row {n}" for n in range(1, 101)]
    check(result.returncode == short.returncode == 9 and "FAILED" in result.stdout.splitlines()[1]
          and "exit code 3" in result.stdout.splitlines()[1] and result.stdout.splitlines()[2:] == rows[-40:]
          and short.stdout.splitlines()[2:] == rows[-2:] and "\n".join(rows) in text and "- Exit code: 3\n" in text,
          "verify exits 9 for a failed command, prints its last lines (40, or --lines) and keeps its code and full output in the file")
    quiet, _, quiet_text = verify("quiet.txt", "false")
    codes = {code: verify(f"code-{code}.txt", "sh", "-c", f"exit {code}")[0].returncode for code in (2, 8, 124)}
    unstarted, _, unstarted_text = verify("unstarted.txt", "no-such-command-here")
    check(quiet.returncode == 9 and len(quiet.stdout.splitlines()) == 2 and "Exit code: 1\n" in quiet_text
          and set(codes.values()) == {9} and unstarted.returncode == 9 and "- Exit code: 127\n" in unstarted_text
          and "FAILED" in unstarted_text and "no-such-command-here" in unstarted.stdout,
          f"verify: the command's own code never becomes squad's, and one that cannot start is a failure: {codes}")

    # A run that leaves another tree or HEAD is no evidence for the SHA, even when the command passes.
    def invalid(name, *command):
        result, _, text = verify(name, *command)
        checked_git("reset", "-q", "--hard", checked_head)
        checked_git("clean", "-fdq")
        return (result.returncode == 9 and "NOT VALID" in result.stdout.splitlines()[1] and "not valid" in result.stderr.lower()
                and "NOT VALID" in text.splitlines()[-1] and "PASSED" not in result.stdout + text)
    commit = "git -c user.name=t -c user.email=t -c commit.gpgsign=false commit -q --allow-empty -m moved"
    checked_git("config", "status.showUntrackedFiles", "no")
    changed = {"edited": invalid("edited.txt", "sh", "-c", "echo two > tracked"),
               "untracked": invalid("untracked.txt", "touch", "new file"),
               "moved": invalid("moved.txt", "sh", "-c", commit),
               "failed and edited": invalid("both.txt", "sh", "-c", "echo two > tracked; exit 1")}
    check(all(changed.values()), f"verify says the evidence is not valid when the tree or HEAD changed: {changed}")
    lost, _, _ = verify("lost.txt", "rm", str(evidence / "lost.txt"))
    check(lost.returncode == 9 and "NOT VALID" in lost.stdout, "verify does not pass when the command removed the evidence file")

    # Refusals: exit 2 and the command never runs.
    ran = base / "verify-ran"
    touch = ("touch", str(ran))
    taken, link, link_to = evidence / "taken.txt", evidence / "link.txt", evidence / "link-to.txt"
    evidence.mkdir(exist_ok=True)
    taken.write_text("keep\n")
    link.symlink_to(link_to)
    os.mkfifo(evidence / "fifo")
    into_tree = evidence / "into-tree"
    into_tree.symlink_to(checked)
    free = str(evidence / "free.txt")
    refused_runs = [no_commit.returncode] + [run("verify", *args)[0].returncode for args in (
        (str(base), free, "--", *touch), (str(base / "missing"), free, "--", *touch), (str(checked / "folder"), free, "--", *touch),
        (str(checked), str(checked / "out.txt"), "--", *touch), (str(checked), str(into_tree / "ignored-out"), "--", *touch),
        (str(checked), str(taken), "--", *touch), (str(checked), str(link), "--", *touch),
        (str(checked), str(evidence / "fifo"), "--", *touch), (str(checked), str(evidence), "--", *touch),
        (str(checked), free, "--"), (str(checked), free), (str(checked), free, "--", ""), (str(checked), free, *touch),
        (str(checked), "--", *touch), ("--lines", "0", str(checked), free, "--", *touch),
        ("--bogus", str(checked), free, "--", *touch))]
    for change in ("tracked", "untracked"):
        (checked / change).write_text("changed\n")
        refused_runs.append(run("verify", str(checked), free, "--", *touch)[0].returncode)
        checked_git("reset", "-q", "--hard")
        checked_git("clean", "-fdq")
    check(set(refused_runs) == {2} and not ran.exists() and not os.path.lexists(free) and not link_to.exists()
          and taken.read_text() == "keep\n" and not (evidence / "no-commit.txt").exists(),
          f"verify refuses bad trees, changes, output paths and usage without running the command: {refused_runs}")
    result, _, _ = verify("git-env.txt", "true", extra_env={"GIT_DIR": str(repo / ".git"), "GIT_WORK_TREE": str(repo)})
    check(result.returncode == 0 and checked_head in result.stdout, "verify checks the given worktree whatever GIT_DIR says")

    # An empty or missing worktree argument must not fall back to the caller's own repository.
    fallback = [subprocess.run([str(script), "verify", argument, free, "--", *touch], env=env, cwd=checked, text=True,
                               capture_output=True).returncode for argument in ("", str(checked / "tracked"))]
    check(fallback == [2, 2] and not ran.exists() and not os.path.lexists(free),
          f"verify refuses an empty or non-directory worktree, even from inside a clean repository: {fallback}")

    # What git says on stderr is not a change (GIT_TRACE makes it talk on every call), but the user still sees it.
    result, _, text = verify("git-warning.txt", "true", extra_env={"GIT_TRACE": "1"})
    check(result.returncode == 0 and "PASSED" in text.splitlines()[-1] and "git status after" not in text
          and "status --porcelain" in result.stderr, "verify: a git warning is not a changed tree, and it reaches stderr")

    # The command never holds the evidence file itself: on Linux, reopening /dev/stdout would truncate or overwrite it.
    reopen = "echo one; echo two > /dev/stderr; echo three >> /dev/stdout; echo four; (sleep 1; echo five) &"
    result, _, text = verify("reopened.txt", "sh", "-c", reopen)
    kinds, _, kinds_text = verify("kinds.txt", sys.executable, "-c",
                                  "import os, stat; print([stat.S_ISREG(os.fstat(fd).st_mode) for fd in (1, 2)])")
    check(result.returncode == kinds.returncode == 0 and "\none\ntwo\nthree\nfour\nfive\n" in text
          and "PASSED" in text.splitlines()[-1] and "\n[False, False]\n" in kinds_text,
          "verify keeps all output, in order, when the command reopens /dev/stdout or leaves a background writer")

    # A file that cannot take all the output (here a size limit, like a full disk) is no evidence of a pass.
    # Ignoring SIGXFSZ turns the limit into a write error; Python already ignores it, restore_signals would undo that.
    capped = evidence / "capped.txt"
    result = subprocess.run([str(script), "verify", str(checked), str(capped), "--", sys.executable, "-c", "print('x' * 9000)"],
                            env=env, text=True, capture_output=True, restore_signals=False,
                            preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096)))
    check(result.returncode == 9 and "NOT VALID" in result.stdout and "PASSED" not in result.stdout + capped.read_text()
          and "not valid" in result.stderr, f"verify never passes when the evidence could not be written: {result.returncode}")

    # The same folder in another letter case is still the worktree (macOS default file systems).
    other_case = base / "VERIFY REPO"
    if other_case.is_dir():
        inside = [run("verify", str(checked), str(other_case / name), "--", *touch)[0].returncode for name in ("folder/ignored", "new/ignored")]
        check(inside == [2, 2] and not ran.exists() and not (checked / "folder/ignored").exists() and not (checked / "new").exists(),
              f"verify refuses an output file inside the worktree under another letter case: {inside}")
    else:
        print("SKIP verify output under another letter case: case-sensitive file system")

    # --timeout ends the command and everything it started, also what left its process group or lost its parent, and
    # what ignores a polite signal; each of them would hold the output open for 300 s.
    def alive(pid):
        state = subprocess.run(["ps", "-o", "stat=", "-p", pid], text=True, capture_output=True).stdout.strip()
        return bool(state) and not state.startswith("Z")
    def limited(name, milliseconds, body):
        pids = base / f"{name}.pids"
        began = time.monotonic()
        result, _, text = verify(f"{name}.txt", "sh", "-c", body, str(pids), options=("--timeout", str(milliseconds)))
        elapsed = time.monotonic() - began
        started = pids.read_text().split() if pids.is_file() else []
        until = time.monotonic() + 10
        while any(map(alive, started)) and time.monotonic() < until:
            time.sleep(0.1)
        left = [pid for pid in started if alive(pid)]
        for pid in left:
            os.kill(int(pid), signal.SIGKILL)
        return result, text, elapsed, len(started), left
    own_session = f"'{sys.executable}' -c 'import os, sys, time; os.setsid(); print(os.getpid(), file=open(sys.argv[1], \"a\"), flush=True); time.sleep(300)' \"$0\""
    polite = f"echo started; echo $$ >>\"$0\"; (sleep 300 & echo $! >>\"$0\"); {own_session} & sleep 300"
    limits = {"tree": limited("limit-tree", 4000, polite),
              "deaf": limited("limit-deaf", 1000, "trap '' TERM INT HUP; echo $$ >>\"$0\"; echo started; while :; do sleep 1; done"),
              "left behind": limited("limit-behind", 1000, "echo started; sleep 300 & echo $! >>\"$0\"")}
    facts = {label: (result.returncode, count, len(left), round(elapsed)) for label, (result, _, elapsed, count, left) in limits.items()}
    check([fact[:3] for fact in facts.values()] == [(9, 3, 0), (9, 1, 0), (9, 1, 0)] and all(fact[3] < 60 for fact in facts.values())
          and all("TIMED OUT" in line and checked_head in line and f"limit of {limit} ms" in line and "PASSED" not in result.stdout + text
                  and "\nstarted\n" in text and f"- Time limit: {limit} ms\n" in text
                  for (result, text, *_), limit in zip(limits.values(), (4000, 1000, 1000))
                  for line in (text.splitlines()[-1], result.stdout.splitlines()[1])),
          "verify --timeout ends the command and all it started, keeps the output so far and says TIMED OUT, never PASSED "
          f"(exit, started, left, s): {facts}")
    result, text, *_ = limited("limit-edited", 1000, "echo two > tracked; echo $$ >>\"$0\"; sleep 300")
    checked_git("reset", "-q", "--hard", checked_head)
    check(result.returncode == 9 and all(words in text.splitlines()[-1] for words in ("TIMED OUT", "NOT VALID", "the work tree changed")),
          "verify names both the time limit and a changed tree")
    # The command has ended and its group is empty, but a process out of reach holds the output. This ps reports what
    # would follow if the system gave the group's number away: a stranger with a child in the group of `other`.
    pids, fake_ps = base / "limit-reused.pids", base / "reused ps/ps"
    other = subprocess.Popen(["sleep", "300"], start_new_session=True)
    fake_ps.parent.mkdir()
    fake_ps.write_text(f"#!/bin/sh\nread -r job <'{pids}'\necho \"999999998 1 $job\"\necho '999999997 999999998 {other.pid}'\n")
    fake_ps.chmod(0o755)
    result, _, text = verify("limit-reused.txt", "sh", "-c", f"echo $$ >\"$0\"; {own_session} &", str(pids), options=("--timeout", "1500"),
                             extra_env={"PATH": os.pathsep.join([str(fake_ps.parent), env["PATH"]])})
    spared = other.poll() is None
    other.kill()
    other.wait()
    holder = pids.read_text().split()[1:]
    for pid in holder:
        os.kill(int(pid), signal.SIGKILL)
    check(result.returncode == 9 and "TIMED OUT" in text.splitlines()[-1] and len(holder) == 1 and spared,
          "verify --timeout signals no process group once the command's own is empty; it only stops reading the output "
          f"(exit, holders, other group spared): {(result.returncode, len(holder), spared)}")
    result, _ = run("help")
    check("the command cannot read the terminal (a password prompt)" in " ".join(result.stdout.split()),
          "help says that a command with a time limit cannot read the terminal")
    # A limit of its own, so that another run of this suite is not mistaken for a timer left behind.
    unused = 300000 + os.getpid() % 90000
    within = {code: verify(f"within-{code}.txt", "sh", "-c", f"echo row; echo error >&2; exit {code}", options=("--timeout", str(unused)))
              for code in (0, 3)}
    timers = subprocess.run(["ps", "-A", "-o", "args="], text=True, capture_output=True).stdout.splitlines()
    check([result.returncode for result, *_ in within.values()] == [0, 9] and f"sleep {unused // 1000}.{unused % 1000:03d}" not in timers
          and "PASSED" in within[0][0].stdout and "FAILED" in within[3][0].stdout and "exit code 3" in within[3][0].stdout
          and all("\nrow\nerror\n" in text and "TIMED OUT" not in text and not result.stderr for result, _, text in within.values()),
          "verify --timeout changes nothing for a command that ends in time, and leaves no timer behind")
    bad_limits = [run("verify", *option, str(checked), str(evidence / "bad-limit.txt"), "--", *touch)[0].returncode
                  for option in (("--timeout", "0"), ("--timeout", "2s"), ("--timeout", ""), ("--timeout", "-5"))]
    check(bad_limits == [2] * 4 and not ran.exists() and not (evidence / "bad-limit.txt").exists(),
          f"verify refuses a time limit that is not a positive number of ms, without running the command: {bad_limits}")

    # Interrupted: killed, or Ctrl-C with a command that handles it and exits 0; neither leaves a verdict.
    # make test starts the suites with &, so they inherit an ignored SIGINT: restore it, as in a terminal.
    interrupted = {}
    handled = "trap 'echo handled; exit 0' INT; echo started; sleep 2 & wait"
    for name, number, body, *limit in (("killed", signal.SIGKILL, "echo started; sleep 2"), ("ctrl-c", signal.SIGINT, handled),
                                       ("ctrl-c with a limit", signal.SIGINT, handled, "--timeout", "300000")):
        path = evidence / f"{name}.txt"
        process = subprocess.Popen([str(script), "verify", *limit, str(checked), str(path), "--", "sh", "-c", body], env=env,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
                                   preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
        deadline = time.time() + 20
        while time.time() < deadline and not (path.is_file() and "\nstarted\n" in path.read_text()):
            time.sleep(0.05)
        os.killpg(process.pid, number)
        output, _ = process.communicate(timeout=20)
        text = path.read_text() if path.is_file() else ""
        interrupted[name] = (process.returncode not in (0, 9) and "\nstarted\n" in text and "interrupted" in text
                             and (not limit or "\nhandled\n" in text)
                             and not any(word in text + output for word in ("PASSED", "FAILED", "NOT VALID", "- Exit code:")))
    check(all(interrupted.values()), f"verify leaves no verdict when interrupted, and the file says what that means: {interrupted}")

def races():
    # Races of two launches of one name, on both backends. Each case has its own HOME, logs and scenarios.
    rival = base / "rival repo"
    subprocess.run(git + ["init", "-q", str(rival)], env=env, check=True)
    subprocess.run(git + ["-C", str(rival), "commit", "-q", "--allow-empty", "-m", "init"], env=env, check=True)
    class Side:
        """One coordinator of a race: its own repository, brief, report, call log and scenario; a shared HOME."""
        def __init__(self, app, race_home, label, tree, extra=None):
            self.app, self.tree = app, tree
            self.folder = Path(tempfile.mkdtemp(prefix=f"race {label} ", dir=base))
            self.brief = race_home / f".local/share/skad-squad/interactive/{label}/planner-brief.md"
            self.brief.parent.mkdir(parents=True)
            self.brief.write_text(f"Brief of {label}.\n")
            self.report = self.brief.with_name("planner-report.md")
            self.log, self.scenario = self.folder / "calls.jsonl", self.folder / "scenario.json"
            self.env = dict(env if app == "herdr" else hc_env, HOME=str(race_home), FAKE_HC=str(self.folder), **(extra or {}))
            if app == "herdr":
                self.env.update(FAKE_HERDR_LOG=str(self.log), FAKE_HERDR_SCENARIO=str(self.scenario))
            self.env["PATH"] = os.pathsep.join([str(silent_sleep), self.env["PATH"]])
            self.launch = [str(script), "launch", "planner", "task-race", str(tree), str(self.brief)]
        def squad(self, *args, **scenario):
            # Returns the call's exit code, stdout and stderr; the log of earlier calls stays.
            self.scenario.write_text(json.dumps(dict({"name": "task-race"}, **scenario)))
            result = subprocess.run([str(script), *args], env=self.env, text=True, capture_output=True, timeout=60)
            return result.returncode, result.stdout, result.stderr
        def calls(self, *prefix):
            lines = self.log.read_text().splitlines() if self.log.exists() else []
            return [call for call in map(json.loads, lines) if call[:len(prefix)] == list(prefix)]
        def settings(self):
            # What the role was started with: its one --settings.
            starts = self.calls("agent", "start") if self.app == "herdr" else self.calls("run")
            values = settings_split(starts[-1])[1] if starts else []
            return values[0] if len(values) == 1 else None
        def confined(self):
            # The file named in the argv says what this launch asked for: its report and its work trees.
            trees = (os.path.realpath(rival), *git_dirs(rival)) if self.tree == rival else (*work_trees, *git_dirs(worktree))
            path = self.settings()
            return path is not None and load_settings(path) == expected_settings(self.report, *trees, os.path.dirname(path))
    hc_running = ["starting", "idle", "idle", "working"]
    def close_answers(app, tab="w1:t9"):
        # What the app says while the running role of a race is closed.
        if app == "hc":
            return {"states": ["working"]}
        return {"tab get": ok({"type": "tab_info", "tab": {"tab_id": tab, "label": "task-race"}})}
    def race(app, on, first_wins, refused="agent_name_taken", **answers):
        """L starts; at its first call of kind `on` a whole launch W of the same name runs. The app starts
        only one of them and refuses the other's name. Returns the winner, the loser and what they said."""
        race_home = Path(tempfile.mkdtemp(prefix="race-", dir=home))
        winner, loser = Side(app, race_home, "winner", rival), Side(app, race_home, "loser", worktree)
        refusal = {"run": hc_error("name_taken", 1)} if app == "hc" else {
            "tab create": ok({"type": "tab_created", "tab": {"tab_id": "w1:t7", "label": "x"}, "root_pane": {"pane_id": "w1:p7"}}),
            "agent start": herdr_error(refused), **answers}
        scenarios = {winner: {"states": hc_running}, loser: refusal}
        first, second = (winner, loser) if first_wins else (loser, winner)
        second.scenario.write_text(json.dumps(dict({"name": "task-race"}, **scenarios[second])))
        said = second.folder / "result.json"
        results = {first: first.squad(*first.launch[1:], meanwhile={"on": on, "argv": second.launch, "env": second.env,
                                                                    "result": str(said)}, **scenarios[first])}
        results[second] = tuple(json.loads(said.read_text()))
        facts = {"home": race_home, "won": results[winner], "lost": results[loser], "confined": winner.confined(),
                 "files": sorted(os.path.realpath(path) for path in (race_home / ".config/skad-squad/sandbox").iterdir()),
                 "records": [json.loads(path.read_text()) for path in (race_home / ".local/share/skad-squad/dispatch").iterdir()],
                 "report": winner.report.is_file() and winner.report.stat().st_size == 0,
                 "winner_ended": winner.calls("tab", "close") + winner.calls("kill"),
                 "loser_ended": loser.calls("tab", "close") + loser.calls("kill") + loser.calls("rm")}
        facts["closed"] = winner.squad("close", "task-race", **close_answers(app))
        facts["left"] = [path for folder in (".config/skad-squad/sandbox", ".local/share/skad-squad/dispatch")
                         for path in (race_home / folder).iterdir()]
        return winner, facts
    def two_cores(*sessions):
        """One name and one HOME in two hc cores: the launches need not even overlap."""
        race_home = Path(tempfile.mkdtemp(prefix="race-", dir=home))
        sides = [Side("hc", race_home, label, tree, {"HC_SESSION": session})
                 for label, tree, session in zip(("one", "two"), (rival, worktree), sessions)]
        codes = [side.squad(*side.launch[1:], states=hc_running)[0] for side in sides]
        # Also where the file system, unlike the one the tests run on, ignores case.
        names = {path.name.lower() for path in (race_home / ".local/share/skad-squad/dispatch").iterdir()}
        confined = [side.confined() for side in sides]
        def collected(side):
            side.report.write_text("report of " + side.brief.parent.name + "\n")
            os.utime(side.report, (time.time() + 5, time.time() + 5))
            return side.squad("collect", "task-race", states=["done:1"])[1].splitlines()
        reports = [collected(side)[-1:] for side in sides]
        closed = sides[0].squad("close", "task-race", **close_answers("hc"))[0]
        return {"codes": codes, "records": len(names), "confined": confined, "reports": reports, "closed": closed, "other": sides[1].confined(),
                "status": sides[1].squad("status", "task-race", states=["working"])[0],
                "closed too": sides[1].squad("close", "task-race", **close_answers("hc"))[0]}
    def sandbox_files(race_home):
        folder = race_home / ".config/skad-squad/sandbox"
        return {os.path.realpath(path) for path in folder.iterdir()} if folder.is_dir() else set()
    def reused(app, on):
        """While a role is being closed, its name is already free and a new launch takes it."""
        race_home = Path(tempfile.mkdtemp(prefix="race-", dir=home))
        old, new = Side(app, race_home, "old", worktree), Side(app, race_home, "new", rival)
        launched = old.squad(*old.launch[1:], states=hc_running)[0]
        new.scenario.write_text(json.dumps({"name": "task-race", "states": hc_running,
            "tab create": ok({"type": "tab_created", "tab": {"tab_id": "w1:t8", "label": "x"}, "root_pane": {"pane_id": "w1:p8"}})}))
        said = new.folder / "result.json"
        closed = old.squad("close", "task-race", **close_answers(app),
                           meanwhile={"on": on, "argv": new.launch, "env": new.env, "result": str(said)})
        code, out, _ = json.loads(said.read_text())
        records = [path.read_text() for path in (race_home / ".local/share/skad-squad/dispatch").iterdir()]
        return {"launched": launched, "closed": closed[0], "new": code, "confined": new.confined(), "record": records == [out],
                "files": sandbox_files(race_home) == {new.settings()}}
    def interrupted(app, on, number):
        """squad is killed at its first call of kind `on`. Returns its exit code, whether its settings file is
        still there, and whether the next launch of the name works with a file of its own."""
        race_home = Path(tempfile.mkdtemp(prefix="race-", dir=home))
        side, after = Side(app, race_home, "cut", worktree), Side(app, race_home, "next", rival)
        pid_file = side.folder / "pid"
        side.scenario.write_text(json.dumps({"name": "task-race", "meanwhile": {"on": on, "signal": number, "pid_file": str(pid_file)}}))
        cut = subprocess.run(["/bin/sh", "-c", 'echo $$ >"$0"; exec "$@"', str(pid_file), *side.launch], env=side.env, text=True,
                             capture_output=True, timeout=60)
        left = sandbox_files(race_home)
        launched = after.squad(*after.launch[1:], states=hc_running)[0]
        closed = after.squad("close", "task-race", **close_answers(app))[0]
        return cut.returncode, len(left), launched == closed == 0 and after.settings() not in left and sandbox_files(race_home) == left
    with ThreadPoolExecutor(max_workers=min(5, os.cpu_count() or 2)) as racing:
        reuses = {app: racing.submit(reused, app, on) for app, on in (("herdr", "tab close"), ("hc", "rm"))}
        cuts = {(app, on, number.name): racing.submit(interrupted, app, on, number) for app, on, number in (
            ("herdr", "tab create", signal.SIGTERM), ("herdr", "tab create", signal.SIGHUP), ("herdr", "tab create", signal.SIGKILL),
            ("herdr", "agent start", signal.SIGTERM), ("hc", "run", signal.SIGTERM), ("hc", "run", signal.SIGKILL))}
        races = {(app, order): racing.submit(race, app, on, *how) for app, order, on, *how in (
            ("herdr", "while the loser checks the name", "agent list", False),
            ("herdr", "while the loser checks the name (then stops at a dialog)", "agent list", False, "agent_not_ready"),
            ("herdr", "while the winner opens its tab", "tab create", True),
            ("hc", "while the loser checks the name", "ls", False),
            ("hc", "while the winner starts its terminal", "run", True))}
        unknown = {label: racing.submit(race, "herdr", "agent list", False, "agent_not_ready", **{"agent get": answer})
                   for label, answer in (("an error", herdr_error("server_busy")), ("no pane", ok({"type": "agent_info", "agent": {}})))}
        cores = {sessions: racing.submit(two_cores, *sessions) for sessions in (("core.a", "core-a"), ("Core", "core"))}
        for (app, order), future in races.items():
            winner, facts = future.result()
            case = f"{app} race, the other launch runs {order}"
            check(facts["won"][0] == 0 and facts["confined"], f"{case}: the winner's --settings file is its own (report and work trees)")
            check(facts["records"] == [json.loads(facts["won"][1] or "null")] and facts["report"] and not facts["winner_ended"],
                  f"{case}: the winner's record, report and {'tab' if app == 'herdr' else 'terminal'} are untouched")
            check(facts["lost"][0] == 4 and "task-race" in facts["lost"][2] and "already exists" in facts["lost"][2] and not facts["lost"][1]
                  and facts["loser_ended"] == ([["tab", "close", "w1:t7"]] if app == "herdr" else [])
                  and facts["files"] == [winner.settings()],
                  f"{case}: the loser exits 4, names the role, ends only what it opened and leaves no settings file "
                  f"(exit {facts['lost'][0]}, {len(facts['files'])} files)")
            check(facts["closed"][0] == 0 and not facts["left"], f"{case}: closing the winner removes its settings file and record")
        # Only not_found says that nobody else has the name: after any other answer the winner's record must stay.
        for label, future in unknown.items():
            winner, facts = future.result()
            check(facts["won"][0] == 0 and facts["records"] == [json.loads(facts["won"][1] or "null")] and not facts["winner_ended"]
                  and facts["lost"][0] == 1 and not facts["lost"][1] and "agent get" in facts["lost"][2] and "task-race" in facts["lost"][2]
                  and facts["loser_ended"] == [["tab", "close", "w1:t7"]] and facts["files"] == [winner.settings()]
                  and facts["closed"][0] == 0 and not facts["left"],
                  f"herdr race, the loser stops at a dialog and agent get answers with {label}: it exits 1, closes its own tab and "
                  f"leaves the winner's record and settings file (exit {facts['lost'][0]}, {len(facts['files'])} files)")
        reuses = {app: future.result() for app, future in reuses.items()}
        check(all(facts == {"launched": 0, "closed": 0, "new": 0, "confined": True, "record": True, "files": True} for facts in reuses.values()),
              f"a launch that takes the name during a close keeps its settings file and record; the closed role's go: {reuses}")
        cuts = {case: future.result() for case, future in cuts.items()}
        check(cuts == {("herdr", "tab create", "SIGTERM"): (-15, 0, True), ("herdr", "tab create", "SIGHUP"): (-1, 0, True),
                       ("herdr", "tab create", "SIGKILL"): (-9, 1, True), ("herdr", "agent start", "SIGTERM"): (-15, 1, True),
                       ("hc", "run", "SIGTERM"): (-15, 1, True), ("hc", "run", "SIGKILL"): (-9, 1, True)},
              "a launch cut before the role starts removes its settings file (kill -9 leaves it), one cut later keeps it, "
              f"and the next launch of the name works: {cuts}")
        for sessions, future in cores.items():
            facts = future.result()
            check(facts == {"codes": [0, 0], "records": 2, "confined": [True, True], "reports": [["report of one"], ["report of two"]],
                            "closed": 0, "other": True, "status": 0, "closed too": 0},
                  f"one name in two hc cores, {' and '.join(sessions)}: each role keeps its own settings and record, also when "
                  f"the other is closed: {facts}")

def hc_launch():
    # Which app: the environment decides; SQUAD_BACKEND only chooses between two that are present.
    in_herdr = {key: env[key] for key in ("HERDR_ENV", "HERDR_WORKSPACE_ID", "HERDR_TAB_ID", "HERDR_PANE_ID")}
    status_call = ("status",)
    d = hc_cases(
        herdr=(status_call, dict(extra=in_herdr, drop=("HC_TERMINAL_ID",))), hc=(status_call, {}),
        both=(status_call, dict(extra=in_herdr)), neither=(status_call, dict(drop=("HC_TERMINAL_ID",))),
        both_herdr=(status_call, dict(extra=dict(in_herdr, SQUAD_BACKEND="herdr"))),
        both_hc=(status_call, dict(extra=dict(in_herdr, SQUAD_BACKEND="hc"))),
        hc_hc=(status_call, dict(extra={"SQUAD_BACKEND": "hc"})),
        absent_herdr=(status_call, dict(extra={"SQUAD_BACKEND": "herdr"})),
        absent_hc=(status_call, dict(extra=dict(in_herdr, SQUAD_BACKEND="hc"), drop=("HC_TERMINAL_ID",))),
        absent_both=(status_call, dict(extra={"SQUAD_BACKEND": "hc"}, drop=("HC_TERMINAL_ID",))),
        invalid=(status_call, dict(extra=dict(in_herdr, SQUAD_BACKEND="tmux"))),
        invalid_alone=(status_call, dict(extra={"SQUAD_BACKEND": "Herdr"})))
    used = {label: ("herdr" if case.herdr else "") + ("hc" if case.calls else "") for label, case in d.items()}
    check(codes(d) == dict(herdr=0, hc=0, both=3, neither=3, both_herdr=0, both_hc=0, hc_hc=0, absent_herdr=3, absent_hc=3,
                           absent_both=3, invalid=3, invalid_alone=3)
          and used == dict(herdr="herdr", hc="hc", both="", neither="", both_herdr="herdr", both_hc="hc", hc_hc="hc",
                           absent_herdr="", absent_hc="", absent_both="", invalid="", invalid_alone=""),
          f"HERDR_ENV or HC_TERMINAL_ID alone picks its app; both need SQUAD_BACKEND; an absent or invalid choice → exit 3: {used}")
    check(all("Herdr" in d[case].err and "herdr-app" in d[case].err for case in ("both", "neither"))
          and "SQUAD_BACKEND=herdr" in d["both"].err and "SQUAD_BACKEND=hc" in d["both"].err
          and "native dispatch" in d["neither"].err, "the refusals for both and neither name both apps and what to do")

    # hc preflight.
    no_hc = os.pathsep.join([str(herdr_only), str(tools)])
    d = hc_cases(
        no_hc=(status_call, dict(extra={"PATH": no_hc}, real_sleep=True)), gone=(status_call, dict(own="missing")),
        ended=(status_call, dict(own="finished")), down=(status_call, dict(get=hc_error("unavailable", 5))),
        garbage=(status_call, dict(get={"stdout": "not json"})), option=(status_call, dict(extra={"HC_TERMINAL_ID": "--help"})),
        remote=(status_call, dict(extra={"HC_TERMINAL_ID": "vps/t1"})))
    check(set(codes(d).values()) == {3} and not any(case.called("ls") or case.herdr for case in d.values())
          and not d["option"].calls and not d["remote"].calls,
          f"hc missing, not answering, or not knowing this live terminal → exit 3: {codes(d)}")
    d = hc_cases(**{version: (status_call, {"--version": {"stdout": version}}) for version in ("hc 0.1.99", "hc 0.2.0", "hc 1.1.0", "")})
    check(set(codes(d).values()) == {0} and [("warning" in case.err) for case in d.values()] == [False, True, True, True],
          "hc outside 0.1.x, or without a version, only warns")

    # status and read.
    listing_hc = {"stdout": json.dumps({"hidden_finished": 0, "terminals": [
        {"address": "t9", "agent": "claude-code", "cwd": "/w", "name": "task-role", "state": "live", "status": "blocked", "turn": 2},
        {"address": "t10", "agent": "claude", "cwd": "/w", "name": "fresh", "state": "live", "turn": 0},
        {"address": "t11", "agent": "claude", "cwd": "/w", "name": "object", "state": "live", "status": {"state": "idle"}, "turn": 0}]})}
    d = hc_cases(all=(status_call, dict(ls=listing_hc)), one=(one, dict(states=["done:1"])), silent=(one, dict(states=["starting"])),
                 word=(one, dict(states=["done:1"], fields={"status": "done"})), ended=(one, dict(states=["finished"])), missing=(one, dict(states=["missing"])),
                 broken=(status_call, dict(ls={"stdout": "{}"})), failed=(status_call, dict(ls=hc_error("unavailable", 5))))
    check(codes(d) == dict(all=0, one=0, silent=0, word=0, ended=5, missing=5, broken=1, failed=1)
          and d["all"].out == "task-role\tblocked\tt9\tt9\nfresh\tunknown\tt10\tt10\nobject\tidle\tt11\tt11\n"
          and d["all"].called("ls") == [["ls", "--label", "squad-coordinator=t1", "--json"]]
          and d["one"].out == d["word"].out == "task-role\tdone\tt9\tt9\n" and d["silent"].out == "task-role\tunknown\tt9\tt9\n"
          and "has ended" in d["ended"].err and not d["ended"].out,
          f"hc status: this terminal's roles, or one; the status as an object or a string; no status yet is unknown; an ended or missing one → exit 5: {codes(d)}")
    text_out = {"stdout": "\n".join(f"row {n}" for n in range(1, 31)) + "\n\n  \n"}
    read_call = ("read", "--lines", "3", "task-role")
    d = hc_cases(recent=(read_call, dict(read=text_out)), default=(("read", "task-role"), {}),
                 visible=(read_call + ("--source", "visible"), dict(read=text_out)),
                 detection=(read_call + ("--source", "detection"), dict(read=text_out)),
                 ended=(read_call, dict(read=text_out, states=["finished"])), failed=(read_call, dict(read=hc_error("unavailable", 5))))
    last_rows = "row 28\nrow 29\nrow 30\n"
    check(codes(d) == dict(recent=0, default=0, visible=0, detection=0, ended=0, failed=1)
          and all(d[case].out == last_rows for case in ("recent", "visible", "detection", "ended"))
          and d["recent"].called("read") == [["read", "t9", "--lines", "3"]] and d["default"].called("read") == [["read", "t9", "--lines", "40"]]
          and d["default"].out == "role output line\nsecond line\n" and d["visible"].called("read") == [["read", "t9", "--lines", "0"]]
          and "visible screen" in d["detection"].err,
          "hc read prints the last lines without the screen's blank end, also of an ended role")

    d = foreign_cases(("read", "task-role"), ("status", "task-role"))
    check(all_refused(d), f"hc read and status refuse a terminal squad did not launch from here, and IDs as names: {codes(d)}")

    # launch: every role, by claude's absolute path, with exactly the options that keep the sandbox and the role alive.
    fake_claude = str(fake_bin / "claude")
    # What the role's terminal shows: after hc run, when ready, before the send, and once the turn starts.
    starts_well = ["starting", "idle", "idle", "working"]
    def launch_role(role="implementer", *flags, **options):
        return (("launch", *flags, role, options.get("name", "task-role"), tree, brief_of), dict(dict(record=None, states=starts_well), **options))
    # Cases that poll to the end take seconds even without real sleeps: they run beside the next ones.
    to_send = ["starting", "idle", "idle"]
    slow_start = begin(silent=launch_role("planner", states=["starting"]))
    slow_turn = begin(never=launch_role(states=to_send + ["idle"]), stale=launch_role(states=to_send + ["done:3"], send=sent(3)),
                      error=launch_role(states=to_send + ["error:3"], send=sent(3)))
    d = hc_cases(**{role: launch_role(role, setup=beside_herdr) for role in roles})
    for role, case in d.items():
        _, args, body = template_parts(role)
        sandboxed = role in ("planner", "reviewer")
        settings_ok = not sandboxed or unique_settings(os.path.realpath(case.settings), "task-role", "hc.json",
                                                       os.path.realpath(case.settings.parent))
        program = [fake_claude, *args] + (["--settings", os.path.realpath(case.settings)] if sandboxed else [])
        runs, sends = case.called("run"), case.called("send")
        expected_text = assignment(body, role, case.brief, case.report, coordinator=False).replace("herdr agent prompt", "hc send") \
            + ("" if sandboxed else "\nCoordinator ID: t1")
        expected_json = {"name": "task-role", "role": role, "kind": "claude", "workspace": "hc", "tab": "t9", "pane": "t9",
                         "worktree": worktree_real, "brief": os.path.realpath(case.brief), "report": os.path.realpath(case.report),
                         "coordinator": "t1", "model": args[args.index("--model") + 1], "effort": args[args.index("--effort") + 1],
                         "sandbox_settings": os.path.realpath(case.settings) if sandboxed else "", "session": hc_env["HC_SESSION"]}
        check(case.code == 0 and not case.herdr and settings_ok
              and runs == [["run", "--bg", "--json", "--name", "task-role", "--cwd", worktree_real, "--no-notify", "--outlive-parent",
                            "--label", "squad-coordinator=t1", "--", *program]]
              and "--keep" not in runs[0] and runs[0].count("--settings") == (1 if sandboxed else 0)
              and sends == [["send", "--json", "--", "t9", expected_text]] and "herdr agent prompt" not in expected_text
              and not case.called("kill") and json.loads(case.out) == expected_json
              and json.loads(case.record.read_text()) == expected_json and case.record.stat().st_mode & 0o777 == 0o600,
              f"hc launch {role}: hc run with claude's absolute path, the template's args"
              + (", one --settings" if sandboxed else "") + ", no --keep; then the assignment with hc send"
              + (" and no Coordinator ID" if sandboxed else " and this terminal's ID") + ("" if case.code == 0 else f" ({case.err.strip()})"))
        if sandboxed:
            check(load_settings(case.settings) == expected_settings(case.report, *work_trees, worktree_git_dir, common_dir,
                                                                    os.path.realpath(case.settings.parent))
                  and case.settings.stat().st_mode & 0o777 == 0o600 and case.report.is_file() and case.report.stat().st_size == 0,
                  f"hc launch {role}: the same fail-closed sandbox settings as under Herdr")
        else:
            check(not case.settings.exists(), f"hc launch {role}: no sandbox settings")
    check(all(path.read_text() == "herdr's\n" for paths in herdr_files.values() for path in paths) and len(herdr_files) == 5,
          "hc launch leaves the files of a Herdr role with the same name alone")
    d = hc_cases(spaced=launch_role("planner", home_in=base), overrides=launch_role("reviewer", "--level", "N2", "--docs"),
                 relative=launch_role(cwd=base, extra={"PATH": "fake bin" + os.pathsep + env["PATH"]}))
    check(set(codes(d).values()) == {0} and d["spaced"].called("run")[0][-1] == os.path.realpath(d["spaced"].settings)
          and d["overrides"].called("run")[0].count("--effort") == 1 and json.loads(d["overrides"].out)["effort"] == "medium"
          and os.path.isabs((d["relative"].called("run") or [[""]])[0][d["relative"].called("run")[0].index("--") + 1]),
          f"hc launch: a HOME with spaces works (no shell types the argv), --level applies, claude's path is always absolute: {codes(d)}")

    # Every refusal comes before hc run and leaves no settings, record or report.
    def taken(state):
        return {"stdout": json.dumps({"hidden_finished": 0, "terminals": [
            {"address": "t4", "agent": "claude", "cwd": "/w", "name": "task-role", "state": state, "turn": 0}]})}
    def old_report(case):
        case.report.write_text("an earlier report\n")
    no_claude = os.pathsep.join([str(silent_sleep), str(base / "no claude"), str(tools)])
    (base / "no claude").mkdir()
    for tool in ("hc", "uname", "bwrap", "socat"):
        (base / "no claude" / tool).symlink_to(fake_bin / tool)
    write_unsafe("REPLACE")
    d = hc_cases(
        codex=launch_role("reviewer", extra={"SQUAD_TEMPLATES_DIR": str(codex_templates)}),
        codex_implementer=launch_role("implementer", extra={"SQUAD_TEMPLATES_DIR": str(codex_level_templates)}),
        id_name=launch_role("planner", name="t7"), live=launch_role("planner", ls=taken("live")),
        finished=launch_role("planner", ls=taken("finished")), ls_failed=launch_role("planner", ls=hc_error("unavailable", 5)),
        ls_garbage=launch_role("planner", ls={"stdout": "{}"}),
        no_claude=launch_role("planner", extra={"PATH": no_claude}, real_sleep=True),
        unsafe=launch_role("planner", extra={"SQUAD_TEMPLATES_DIR": str(unsafe_templates)}),
        no_sandbox=launch_role("reviewer", extra={"FAKE_UNAME": "FreeBSD"}), report=launch_role("planner", setup=old_report))
    check(codes(d) == dict(codex=2, codex_implementer=2, id_name=2, live=4, finished=4, ls_failed=1, ls_garbage=1, no_claude=3,
                           unsafe=3, no_sandbox=3, report=2)
          and not any(case.acted() or case.record.exists() or case.settings.exists() or case.out
                      or (label != "report" and case.report.exists()) for label, case in d.items())
          and d["live"].called("ls") == [["ls", "--all", "--json"]],
          f"hc launch refuses codex, ID-like and taken names, a missing claude and an unsafe sandbox before hc run, leaving no file: {codes(d)}")

    # What started must be what was asked for: a user template named claude would drop the sandbox arguments.
    def closed_unsent(case):
        return (case.code == 1 and not case.out and not case.called("send") and case.called("kill") + case.called("rm") == ended
                and not case.record.exists() and not case.settings.exists())
    d = hc_cases(template=launch_role("planner", fields={"template": "claude"}),
                 argv=launch_role("planner", fields={"argv": ["claude", "--model", "haiku"]}),
                 dropped=launch_role("planner", fields={"argv": [fake_claude]}),
                 untold=launch_role("planner", fields={"argv": None}))
    check(all(closed_unsent(case) and "not the program" in case.err for case in d.values()),
          f"hc launch: another template or argv than requested → terminal closed, exit 1, nothing sent: {codes(d)}")
    own_terminal = {"stdout": json.dumps({"address": "t1", "state": "live"})}
    d = hc_cases(unseen=launch_role("planner", get=[own_terminal, hc_error("unavailable", 5), hc_error("not_found", 3)]))
    check(d["unseen"].code == 1 and not d["unseen"].called("send") and d["unseen"].called("kill") + d["unseen"].called("rm") == ended
          and "hc get failed (unavailable)" in d["unseen"].err and "closed the terminal" in d["unseen"].err and "not the program" not in d["unseen"].err,
          f"hc launch: a failed look at what started has its own message; terminal closed, exit 1, nothing sent: {codes(d)}")
    by_hand = "hc kill t9, then hc rm t9"
    d = hc_cases(kill=launch_role("planner", fields={"template": "claude"}, kill=hc_error("unavailable", 5)),
                 rm=launch_role("planner", fields={"template": "claude"}, rm=hc_error("unavailable", 5)),
                 record=launch_role("planner", setup=lambda case: case.record.mkdir(parents=True)))
    check(all(d[case].code == 1 and "could not close" in d[case].err and by_hand in d[case].err and not d[case].called("send") for case in ("kill", "rm"))
          and d["record"].code == 1 and "dispatch record" in d["record"].err and not d["record"].called("send")
          and d["record"].called("kill") + d["record"].called("rm") == ended,
          "hc launch says when it could not close the terminal, and how to; without a record it closes it, since squad would not recognize it later")

    # Starting: the assignment waits for the first status, and never answers a dialog.
    d = hc_cases(blocked=launch_role("planner", states=["starting", "starting", "blocked"]), error=launch_role("planner", states=["starting", "error"]))
    check(all(case.code == 6 and not case.called("send") and not case.called("kill") and not case.out and case.record.exists()
              and "has not received the assignment" in case.err and "squad close task-role" in case.err for case in d.values()),
          f"hc launch blocked or in error at startup → exit 6, terminal kept, nothing sent, and squad close will know it: {codes(d)}")
    d = hc_cases(slow_start, slow=launch_role("planner", states=["starting"] * 30 + ["idle", "idle", "working"]), ended=launch_role("planner", states=["starting", "starting", "finished"]))
    check(d["slow"].code == 0 and len(d["slow"].called("send")) == 1 and set(d["slow"].sleeps) == {"0.25"}
          and closed_unsent(d["silent"]) and 59 <= sum(map(float, d["silent"].sleeps)) <= 61 and "60 s" in d["silent"].err
          and closed_unsent(d["ended"]) and "second line" in d["ended"].err,
          f"hc launch waits for the first status; none in 60 s, or a program that ends, → its last output, terminal closed, exit 1: {codes(d)}")
    d = hc_cases(name_taken=launch_role("planner", run=hc_error("name_taken", 1)), spawn=launch_role("planner", run=hc_error("spawn_failed", 1)),
                 garbage=launch_role("planner", run={"stdout": "{}"}))
    check(codes(d) == dict(name_taken=4, spawn=1, garbage=1) and not any(set(case.acted()) - {"run"} for case in d.values())
          and all("hc ls --all" in d[case].err for case in ("spawn", "garbage"))
          and [case.settings.exists() for case in d.values()] == [False, True, True],
          f"hc run failures: a name taken meanwhile → exit 4 and no settings file; others → exit 1, and it stays, as the role may be running: {codes(d)}")

    # The turn start: working, blocked, or a turn counter above the one hc send saw; an old done does not count.
    d = hc_cases(slow_turn, late=launch_role(states=to_send + ["idle", "idle", "working"]), quick=launch_role(states=to_send + ["done:1"]),
                 blocked=launch_role(states=to_send + ["blocked:1"]), failed=launch_role(states=to_send + ["error:1"]),
                 recovers=launch_role(states=to_send + ["error:3", "error:3", "working:3"], send=sent(3, "error")),
                 ended=launch_role(states=to_send + ["finished"]))
    check(codes(d) == dict(late=0, quick=0, blocked=0, failed=0, recovers=0, never=7, stale=7, error=7, ended=5)
          and all(len(case.called("send")) == 1 and not case.called("kill") and case.record.exists() for case in d.values())
          and all(29 <= sum(map(float, d[case].sleeps)) <= 31 and "squad read" in d[case].err for case in ("never", "stale", "error"))
          and all("did not start" in d[case].err and "squad status task-role" in d[case].err for case in ("never", "stale"))
          and "reports error" in d["error"].err and "did not start" not in d["error"].err
          and "(error)" in d["failed"].err and "(working)" in d["recovers"].err,
          f"hc launch returns once the turn starts; an old done or idle for 30 s, or an error without a new turn, → exit 7, terminal and record kept: {codes(d)}")
    d = hc_cases(blocked=launch_role(send=hc_error("blocked", 9)), mismatch=launch_role(send=hc_error("status_mismatch", 10)),
                 finished=launch_role(send=hc_error("finished", 11)), gone=launch_role(send=hc_error("not_found", 3)),
                 other=launch_role(send=hc_error("unavailable", 5)), no_json=launch_role(send={"code": 9, "stderr": "plain"}),
                 garbage=launch_role(send={"stdout": "{}"}))
    check(codes(d) == dict(blocked=6, mismatch=7, finished=5, gone=5, other=1, no_json=6, garbage=1)
          and all("may have arrived" in d[case].err for case in ("other", "garbage"))
          and all(len(case.called("send")) == 1 and "--force" not in case.called("send")[0] and not case.called("kill") for case in d.values()),
          f"hc launch maps a refused hc send and never forces or repeats it: {codes(d)}")

    # Shortly after the first idle hc can still refuse a send, saying that nothing was typed (seen with hc 0.1.23).
    # Only that answer is safe to repeat; the same kind without those words may have typed something.
    unsettled = {"stderr": json.dumps({"error": {"kind": "unavailable", "message": "t9 is still starting: its output has not settled",
                                                 "hint": "nothing was typed; check hc read t9, then retry"}}), "code": 5}
    dialog_untyped = {"stderr": unsettled["stderr"].replace("unavailable", "blocked"), "code": 9}
    d = hc_cases(settles=launch_role("planner", send=[unsettled, unsettled, sent(0)]), untyped=launch_role("planner", send=dialog_untyped), never=launch_role("planner", send=unsettled),
                 dialog=launch_role("planner", send=[unsettled, hc_error("blocked", 9)]),
                 unsure=launch_role("planner", send=[unsettled, hc_error("unavailable", 5)]),
                 deadline=(("prompt", "--wait", "--timeout", "1000", "task-role", "more"), dict(send=unsettled, real_sleep=True)))
    check(codes(d) == dict(settles=0, untyped=6, never=7, dialog=6, unsure=1, deadline=7)
          and [len(d[case].called("send")) for case in ("settles", "untyped", "dialog", "unsure")] == [3, 1, 2, 2]
          and len({json.dumps(call) for call in d["settles"].called("send")}) == 1 and 10 <= len(d["never"].called("send")) <= 60
          and all("nothing was typed" in d[case].err and "may have arrived" not in d[case].err and not d[case].out for case in ("never", "deadline"))
          and "may have arrived" in d["unsure"].err and d["deadline"].elapsed < 5,
          f"hc launch and prompt repeat a send only while hc is unavailable and says that nothing was typed, for a limited time: {codes(d)}")
    check_hc_calls()

def hc_turns():
    # prompt: one hc send; the turn it starts must be a new one.
    prompt_call, wait_call = ("prompt", "task-role", "more work"), ("wait", "task-role")
    slow_turn = begin(never=(prompt_call, dict(states=["idle"])), stale=(prompt_call, dict(states=["done:3"], send=sent(3))),
                      stale_wait=(("prompt", "--wait") + prompt_call[1:], dict(states=["done:3"], send=sent(3))))
    # wait trusts only what hc get shows. hc wait also returns early, e.g. at once while a message to the coordinator
    # is pending: with real sleeps, that must neither spin, nor end the wait, nor lose the deadline.
    message = {"stdout": json.dumps({"ended": False, "reason": "message", "from": "t5", "status": "working", "terminal": "t9", "turn": 0})}
    check_in = {"stdout": json.dumps({"ended": False, "reason": "timeout", "status": "working", "terminal": "t9", "turn": 0}), "sleep": "timeout"}
    short_wait = ("wait", "--timeout", "2500", "task-role")
    slow_wait = begin(pending=(short_wait, dict(states=["working"], wait=message, real_sleep=True)),
                      failing=(short_wait, dict(states=["working"], wait=hc_error("unavailable", 5), real_sleep=True)),
                      check_in=(short_wait, dict(states=["working"], wait=check_in, real_sleep=True)),
                      silent=(short_wait, dict(states=["starting"], wait=check_in, real_sleep=True)),
                      then_done=(wait_call, dict(states=["working", "working", "working", "working", "done:1"], wait=message, real_sleep=True)))
    d = hc_cases(
        options=(("prompt", "task-role", "--", "--force"), dict(states=["idle", "working"])),
        file=(("prompt", "--file", brief_of, "task-role"), dict(states=["idle", "working"])),
        after_done=(prompt_call, dict(states=["done:3", "done:3", "done:4"], send=sent(3))),
        queued=(prompt_call, dict(states=["working:1"], send=sent(1, "working"))),
        blocked=(prompt_call, dict(states=["blocked:1"], send=hc_error("blocked", 9))),
        ended=(prompt_call, dict(states=["finished"])), missing=(prompt_call, dict(states=["missing"])),
        other=(prompt_call, dict(send=hc_error("unavailable", 5))))
    check(codes(d) == dict(options=0, file=0, after_done=0, queued=0, blocked=6, ended=5, missing=5, other=1)
          and d["options"].called("send") == [["send", "--json", "--", "t9", "--force"]]
          and d["file"].called("send") == [["send", "--json", "--", "t9", "Brief: criteria and plan."]]
          and not d["ended"].called("send") and not any(case.out for case in d.values()) and "may have arrived" in d["other"].err,
          f"hc prompt sends once, also text that looks like an option, and maps blocked, ended and missing roles: {codes(d)}")
    d = hc_cases(slow_turn)
    check(set(codes(d).values()) == {7} and not any(case.out for case in d.values()) and all(len(case.called("send")) == 1 for case in d.values()),
          f"hc prompt, with or without --wait: no new turn in 30 s → exit 7, and an old done is never reported: {codes(d)}")

    expected_waits = {"idle": 0, "done:1": 0, "blocked:1": 6, "error:1": 6}
    d = hc_cases(**{state: (wait_call, dict(states=[state])) for state in expected_waits})
    check(codes(d) == expected_waits and all(case.out == label.split(":")[0] + "\n" and not case.called("wait") for label, case in d.items())
          and "squad read" in d["error:1"].err, f"hc wait idle, done → 0; blocked, error → 6, with the status printed: {codes(d)}")
    d = hc_cases(turn=(wait_call, dict(states=["working", "working", "done:1"])),
                 ended=(wait_call, dict(states=["working", "working", "finished"])),
                 gone=(wait_call, dict(states=["working", "working", "missing"])),
                 rounded=(("wait", "--timeout", "1500", "task-role"), dict(states=["working", "working", "done:1"])))
    check(codes(d) == dict(turn=0, ended=5, gone=5, rounded=0) and d["turn"].called("wait") == [["wait", "t9", "--timeout", "540", "--json"]]
          and d["rounded"].called("wait") == [["wait", "t9", "--timeout", "2", "--json"]] and not d["turn"].sleeps,
          f"hc wait passes the timeout in seconds, rounded up, and reports a role that ends meanwhile as exit 5: {codes(d)}")
    d = hc_cases(slow_wait)
    counts = {label: (len(case.called("wait")), round(case.elapsed, 1)) for label, case in d.items()}
    check(codes(d) == dict(pending=124, failing=124, check_in=124, silent=124, then_done=0)
          and [d[case].out for case in ("pending", "failing", "check_in", "silent", "then_done")] == ["working\n"] * 3 + ["unknown\n", "done\n"]
          and all(2.5 <= d[case].elapsed < 8 and 1 <= len(d[case].called("wait")) <= 5 for case in ("pending", "failing", "check_in", "silent")),
          f"hc wait with a pending message, a failing hc wait or a silent role keeps its deadline without spinning (calls, s): {counts}")

    prompt_wait = ("prompt", "--wait") + prompt_call[1:]
    d = hc_cases(done=(prompt_wait, dict(states=["done:3", "working:3", "done:4"], send=sent(3))),
                 quick=(prompt_wait, dict(states=["done:3", "done:4"], send=sent(3))),
                 blocked=(prompt_wait, dict(states=["idle", "blocked:1"])), error=(prompt_wait, dict(states=["idle", "working", "error:1"])),
                 stale=(("prompt", "--wait", "--timeout", "1000", "task-role", "more"), dict(states=["done:3"], send=sent(3), real_sleep=True)),
                 working=(("prompt", "--wait", "--timeout", "1000", "task-role", "more"), dict(states=["idle", "working"], wait=check_in, real_sleep=True)))
    check(codes(d) == dict(done=0, quick=0, blocked=6, error=6, stale=124, working=124)
          and [case.out for case in d.values()] == ["done\n", "done\n", "blocked\n", "error\n", "working\n", "working\n"]
          and all(1 <= d[case].elapsed < 6 and len(d[case].called("send")) == 1 for case in ("stale", "working")),
          f"hc prompt --wait prints how the new turn ended, or working at the deadline, never an old done: {codes(d)}")

    # collect.
    def reported(case):
        case.report.write_text("the report\n")
        os.utime(case.report, (time.time() + 5, time.time() + 5))
    collect_call = ("collect", "task-role")
    d = hc_cases(done=(collect_call, dict(states=["working", "done:1"], setup=reported)), none=(collect_call, dict(states=["done:1"])),
                 blocked=(collect_call, dict(states=["blocked:1"], setup=reported)), error=(collect_call, dict(states=["error:1"], setup=reported)),
                 ended=(collect_call, dict(states=["finished"], setup=reported)), unrecorded=(collect_call, dict(record=None)))
    check(codes(d) == dict(done=0, none=8, blocked=6, error=6, ended=5, unrecorded=5) and d["done"].out == f"{d['done'].report}\n\nthe report\n"
          and d["blocked"].out == "blocked\n" and d["error"].out == "error\n" and not d["unrecorded"].called("get"),
          f"hc collect prints the recorded report once the turn settles, else keeps wait's output and codes: {codes(d)}")

    # close: kill, then rm, then confirm; its files go only once the terminal is gone.
    def with_files(case):
        case.settings.parent.mkdir(parents=True)
        case.settings.write_text("{}")
        beside_herdr(case)
        reported(case)
    close_call = ("close", "task-role")
    d = hc_cases(live=(close_call, {}), ended=(close_call, dict(states=["finished"])), blocked=(close_call, dict(states=["blocked"])),
                 retry=(close_call, dict(rm=[hc_error("status_mismatch", 10), hc_error("live", 1), {"stdout": "{}"}])),
                 raced=(close_call, dict(kill=hc_error("finished", 11))))
    d.update(hc_cases(**{f"{label} files": (close_call, dict(setup=with_files, **options)) for label, options in {
        "closed": {}, "kill fails": dict(kill=hc_error("unavailable", 5)), "rm fails": dict(rm=hc_error("unavailable", 5)),
        "never ends": dict(rm=hc_error("live", 1)), "still there": dict(undead=True)}.items()}))
    gone_ok = [label for label, case in d.items() if case.code == 0 and case.out == "closed task-role t9\n" and not case.record.exists()]
    kept = [label for label, case in d.items() if case.code == 1 and case.record.exists() and case.settings.exists() and not case.out]
    check(gone_ok == ["live", "ended", "blocked", "retry", "raced", "closed files"]
          and kept == ["kill fails files", "rm fails files", "never ends files", "still there files"]
          and d["live"].called("kill") + d["live"].called("rm") == ended and len(d["retry"].called("rm")) == 3
          and not d["closed files"].settings.exists() and d["closed files"].report.exists()
          and not d["kill fails files"].called("rm") and len(d["never ends files"].called("rm")) < 60,
          f"hc close ends and removes the terminal, retries hc rm, and drops the role's files only when it is gone: {codes(d)}")
    check(all(path.read_text() == "herdr's\n" for paths in herdr_files.values() for path in paths) and len(herdr_files) == 5,
          "hc close leaves the files of a Herdr role with the same name alone")
    # A role launched before the records had the session, in their name and as a field; and a live role of a core without
    # a session, whose record has the same file name but an empty session. An implementer's names no settings file.
    def under_old_name(settings, **fields):
        def move(case):
            reported(case)
            case.settings.parent.mkdir(parents=True)
            case.settings = case.settings.with_name("task-role.hc.json")
            case.settings.write_text("{}")
            old = case.record.with_name("task-role.hc.json")
            old.write_text(json.dumps(dict(json.loads(case.record.read_text()),
                                           sandbox_settings=os.path.realpath(case.settings) if settings else "", **fields)))
            case.record.unlink()
            case.record = old
        return move
    old_calls = dict(status=(one, ["idle"]), read=(("read", "task-role"), ["idle"]), wait=(wait_call, ["done:1"]),
                     collect=(collect_call, ["done:1"]), prompt=(prompt_call, ["idle", "working"]), close=(close_call, ["idle"]))
    for role, settings in (("reviewer", True), ("implementer", False)):
        def called_with(extra=None, **fields):
            return hc_cases(**{label: (call, dict(states=states, setup=under_old_name(settings, **fields), extra=extra))
                               for label, (call, states) in old_calls.items()})
        old_role, capitals, other_core = called_with(), called_with({"HC_SESSION": "Never-A-Real-Core"}), called_with(session="")
        check(all(set(codes(cases).values()) == {0} and not cases["close"].record.exists()
                  and cases["close"].settings.exists() != settings for cases in (old_role, capitals)),
              f"hc with a session still finds an old {role}, whose record has none: {codes(old_role)}, {codes(capitals)}")
        check(codes(other_core) == dict(status=4, read=4, wait=4, collect=5, prompt=4, close=4)
              and all(case.record.exists() and case.settings.exists() and not case.acted() for case in other_core.values()),
              f"hc with a session never takes the record of a live {role} in a core without one: {codes(other_core)}")
    d = hc_cases(own=(close_call, dict(address="t1", record="t1")), missing=(close_call, dict(states=["missing"])))
    check(codes(d) == dict(own=4, missing=5) and not any(case.acted() for case in d.values()),
          f"hc close refuses the coordinator's own terminal, and exits 5 without a terminal of that name: {codes(d)}")
    d = foreign_cases(prompt_call, wait_call, close_call, collect_call)
    del d["collect unrecorded"]
    check(all_refused(d) and len(d) == 23, f"hc prompt, wait, close and collect refuse a terminal squad did not launch from here: {codes(d)}")
    check_hc_calls()

part = names[0]
globals()[part.replace("-", "_")]()
if not checks:
    sys.exit(f"FAIL {part}: no checks ran")
check(not (herdr_side / "calls.jsonl").exists(), "under Herdr squad never calls hc")
if failures:
    sys.exit(1)
print(f"test-squad {part}: all checks pass")
PY
