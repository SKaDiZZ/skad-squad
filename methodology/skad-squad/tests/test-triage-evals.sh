#!/usr/bin/env bash
# Offline checks for the live triage evals: cases file, generated table, grader on canned
# streams, and the runner against a fake claude in a fake HOME. No claude, network or secret.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$root" <<'PY'
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
tests = root / "tests"
triage = tests / "triage"
cases_path = triage / "cases.json"
grader = triage / "grade.sh"
runner = tests / "run-triage-evals.sh"
canned_dir = "/tmp/skad-triage-eval.TEST/.claude/skills/skad-squad"
levels = ("N0", "N1", "N2", "N3")
roles = ("planner", "implementer-simple", "implementer", "implementer-sensitive", "reviewer")
always_forbidden = {"subagent-driven-development", "requesting-code-review", "executing-plans"}
failures = []

def check(ok, message):
    print(("PASS " if ok else "FAIL ") + message)
    if not ok:
        failures.append(message)
    return ok

for tool in ("bash", "jq", "git"):
    if not shutil.which(tool):
        print(f"test-triage-evals: {tool} is required")
        sys.exit(1)

# (a) The cases file.
cases = json.loads(cases_path.read_text())["cases"]
by_id = {case["id"]: case for case in cases}
check(len(cases) == 9 and len(by_id) == 9 and all(re.fullmatch(r"[a-z0-9-]+", i) for i in by_id),
      "cases.json: 9 cases with unique lowercase ids")
for case in cases:
    cid = case["id"]
    forbidden, required = set(case["forbidden_skills"]), set(case["required_skills"])
    check(case["level"] in levels and all(role in roles for role in case["roles"])
          and case["request"].strip() and all(case.get(k, "").strip() for k in
          ("assignment", "reason", "roles_text", "skills_text", "evidence")),
          f"{cid}: level and role enums, request and table columns present")
    check(always_forbidden <= forbidden and not (required & forbidden)
          and (case["level"] == "N3" or {"brainstorming", "writing-plans"} <= forbidden),
          f"{cid}: forbids agent-dispatching skills, and brainstorming/writing-plans below N3; required and forbidden disjoint")
schema = json.loads((triage / "output-schema.json").read_text())
check(schema["properties"]["level"]["enum"] == list(levels)
      and schema["properties"]["roles"]["items"]["enum"] == list(roles),
      "output schema: level and role enums match the methodology")

# (b) The human table is generated from cases.json.
def render():
    return subprocess.run(["bash", str(triage / "render-table.sh")], text=True, capture_output=True)
table_path = tests / "triage-cases.md"
rendered = render()
check(rendered.returncode == 0 and rendered.stdout == table_path.read_text(),
      "triage-cases.md equals render-table.sh output (regenerate it, do not edit by hand)")
check(all(f"| `{case['id']}` | {case['assignment']} | {case['level']}: {case['reason']} |" in rendered.stdout
          for case in cases), "rendered table: one row per case with its id, assignment, level and reason")

# (c) The grader on canned streams: case, expected exit code, expected reason fragment.
def grade(case_id, stream, skill_dir=canned_dir):
    return subprocess.run(["bash", str(grader), str(cases_path), case_id, str(stream), skill_dir],
                          text=True, capture_output=True)
expectations = [
    ("pass-n2-bug", "n2-bug-three-files", 0, None),
    ("pass-n3-brainstorm-call", "n3-ambiguous-feature", 0, None),
    ("normalised-pass", "n2-endpoint", 0, None),
    ("wrong-level", "n0-typo", 1, "level: expected N0, got N1"),
    ("wrong-roles", "n2-endpoint", 1, "roles: expected [implementer,reviewer], got [implementer]"),
    ("missing-required-skill", "n2-endpoint", 1, "required skills missing: test-driven-development"),
    ("forbidden-call-prefixed", "n0-button-color", 1, "forbidden Skill call: brainstorming"),
    ("forbidden-stated", "n0-typo", 1, "forbidden skill stated: brainstorming"),
    ("skill-input-drift", "n0-button-color", 1, "stream format: Skill call without input.skill"),
    ("skill-input-drift", "n0-button-color", 1, "forbidden Skill call: brainstorming"),
    ("forbidden-basedir-only", "n0-typo", 1, "forbidden Skill call: writing-plans"),
    ("installed-copy", "n0-typo", 1, "provenance: skad-squad loaded from /fake-home/.claude/skills/skad-squad"),
    ("no-superpowers", "n0-typo", 1, "provenance: init skills lack superpowers:brainstorming"),
    ("budget-stop", "n2-endpoint", 1, "run ended: error_max_budget_usd"),
    ("extra-tool", "n0-typo", 1, "tools: not allowed: Bash"),
    ("truncated", "n0-typo", 1, "stream format: no result event"),
]
canned = {path.stem for path in (triage / "streams").glob("*.jsonl")}
check(canned == {name for name, *_ in expectations}, "every canned stream has an expectation")
for name, case_id, code, reason in expectations:
    result = grade(case_id, triage / "streams" / f"{name}.jsonl")
    lines = result.stdout.splitlines()
    verdict = lines[0] if lines else ""
    ok = (result.returncode == code and len(lines) == 2 and re.fullmatch(r"cost=[0-9.]+", lines[1]) is not None
          and (verdict == f"PASS {case_id}" if code == 0 else
               verdict.startswith(f"FAIL {case_id}: ") and reason in verdict))
    check(ok, f"grader: {name} against {case_id} -> exit {code}" + (f" ({reason})" if reason else "")
          + ("" if ok else f"; got exit {result.returncode}: {result.stdout.strip()} {result.stderr.strip()}"))
result = grade("n0-typo", triage / "streams" / "wrong-level.jsonl")
check("cost=0.0612" in result.stdout, "grader prints the run cost")
result = grade("n0-typo", triage / "streams" / "wrong-level.jsonl", "/elsewhere/.claude/skills/skad-squad")
check(result.returncode == 1 and "level: expected N0, got N1" in result.stdout
      and "provenance: skad-squad loaded from /tmp/skad-triage-eval.TEST/.claude/skills/skad-squad" in result.stdout,
      "grader reports every failure, not only the first")
result = grade("no-such-case", triage / "streams" / "pass-n2-bug.jsonl")
check(result.returncode == 2 and "unknown case" in result.stderr, "grader: unknown case exits 2")
with tempfile.TemporaryDirectory(prefix="triage-grade-") as temporary:
    broken = Path(temporary) / "broken.jsonl"
    broken.write_text((triage / "streams" / "pass-n2-bug.jsonl").read_text() + "not json\n")
    result = grade("n2-bug-three-files", broken)
    check(result.returncode == 1 and "stream format: invalid JSON" in result.stdout and str(broken) in result.stdout,
          "grader: a non-JSON line is a stream format failure naming the file")
    result = grade("n2-bug-three-files", Path(temporary) / "missing.jsonl")
    check(result.returncode == 1 and "stream format: cannot read" in result.stdout,
          "grader: a missing stream is a stream format failure")

# (d) The runner against a fake claude, a fake HOME and a fake Superpowers.
FAKE_CLAUDE = r'''
import filecmp, json, os, sys
log = os.environ["FAKE_CLAUDE_LOG"]
argv = sys.argv[1:]
cwd = os.getcwd()
skill = os.path.join(cwd, ".claude/skills/skad-squad")
entry = {"argv": argv, "cwd": cwd, "stdin": sys.stdin.read(),
         "same_skill": filecmp.cmp(os.path.join(skill, "SKILL.md"), os.environ["FAKE_WORKING_SKILL"], shallow=False),
         "fixture": os.path.isfile(os.path.join(cwd, "web/index.html")) and os.path.isdir(os.path.join(cwd, ".git"))}
with open(log, "a") as handle:
    handle.write(json.dumps(entry) + "\n")
prompt = argv[argv.index("-p") + 1]
cases = json.load(open(os.environ["FAKE_CASES"]))["cases"]
case = next(c for c in cases if ("Request: " + c["request"]) in prompt)
triage = {"level": case["level"], "roles": case["roles"], "skills": case["required_skills"]}
triage.update(json.loads(os.environ.get("FAKE_OVERRIDES", "{}")).get(case["id"], {}))
events = [
    {"type": "system", "subtype": "init", "cwd": cwd, "model": "fake-model",
     "tools": ["Glob", "Grep", "Read", "Skill", "StructuredOutput"],
     "skills": ["skad-squad", "superpowers:brainstorming"], "plugins": []},
    {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Skill", "input": {"skill": "skad-squad"}}]}},
    {"type": "user", "isSynthetic": True, "message": {"content": [
        {"type": "text", "text": "Base directory for this skill: " + skill + "\n\n# Multi-agent methodology"}]}},
    {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "StructuredOutput", "input": triage}]}},
    {"type": "result", "subtype": "success", "structured_output": triage, "total_cost_usd": 0.01, "num_turns": 3},
]
sys.stdout.write("".join(json.dumps(event) + "\n" for event in events))
'''

def tree(path):
    return sorted(str(p.relative_to(path)) for p in Path(path).rglob("*"))

with tempfile.TemporaryDirectory(prefix="triage-runner-") as temporary:
    base = Path(temporary).resolve()
    fake_bin = base / "bin"
    fake_bin.mkdir()
    claude = fake_bin / "claude"
    claude.write_text(f"#!{sys.executable}\n" + FAKE_CLAUDE)
    claude.chmod(0o755)
    home = base / "home"
    superpowers = base / "plugin cache" / "superpowers" / "9.9.9"
    (superpowers / "skills" / "brainstorming").mkdir(parents=True)
    (superpowers / "skills" / "brainstorming" / "SKILL.md").write_text("fake\n")
    (home / ".claude" / "plugins").mkdir(parents=True)
    plugins_file = home / ".claude" / "plugins" / "installed_plugins.json"
    plugins_file.write_text(json.dumps({"version": 2, "plugins": {
        "other@market": [{"installPath": str(base / "other")}],
        "superpowers@market": [{"installPath": str(superpowers)}]}}))
    home_before = tree(home)
    tmp = base / "tmp"
    tmp.mkdir()
    log = base / "claude-calls.jsonl"
    # The fake claude goes first on PATH and shadows any real one. For the "missing claude"
    # check, a bin of links to every other PATH command keeps jq, git and bash reachable
    # even when they share a directory with a real claude (Homebrew, /usr/bin).
    real_path = [entry for entry in os.environ.get("PATH", os.defpath).split(os.pathsep) if entry]
    no_claude_bin = base / "no-claude-bin"
    no_claude_bin.mkdir()
    for entry in real_path:
        try:
            names = os.listdir(entry)
        except OSError:
            continue
        for name in names:
            target = os.path.join(entry, name)
            link = no_claude_bin / name
            if (name != "claude" and not os.path.lexists(link)
                    and os.path.isfile(target) and os.access(target, os.X_OK)):
                link.symlink_to(target)
    counter = [0]

    def run(*ids, overrides=None, env_extra=None, with_claude=True):
        counter[0] += 1
        if log.exists():
            log.unlink()
        env = {key: value for key, value in os.environ.items() if not key.startswith("SKAD_EVAL_")}
        env.update(HOME=str(home), TMPDIR=str(tmp), XDG_DATA_HOME=str(base / "xdg"),
                   PATH=os.pathsep.join([str(fake_bin)] + real_path) if with_claude else str(no_claude_bin),
                   SKAD_EVAL_OUT_DIR=str(base / f"out{counter[0]}"), FAKE_CLAUDE_LOG=str(log),
                   FAKE_CASES=str(cases_path), FAKE_OVERRIDES=json.dumps(overrides or {}),
                   FAKE_WORKING_SKILL=str(root / "skills/skad-squad/SKILL.md"))
        env.update(env_extra or {})
        env = {key: value for key, value in env.items() if value is not None}
        result = subprocess.run(["bash", str(runner), *ids], input="LEAKED STDIN", text=True,
                                capture_output=True, env=env, cwd=str(base), timeout=120)
        calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        out = Path(env["SKAD_EVAL_OUT_DIR"]) if "SKAD_EVAL_OUT_DIR" in env else None
        return result, calls, out

    def flag(argv, name):
        return argv[argv.index(name) + 1] if name in argv else None

    result, calls, out = run("n0-typo", "n1-ui-tweak-after-n3")
    check(result.returncode == 0 and len(calls) == 2, "runner: all pass exits 0"
          + ("" if result.returncode == 0 else f": {result.stdout}{result.stderr}"))
    argv = calls[0]["argv"] if calls else []
    prompt_text = (triage / "prompt.txt").read_text().strip()
    check(flag(argv, "--model") == "sonnet" and flag(argv, "--max-budget-usd") == "0.50"
          and flag(argv, "--output-format") == "stream-json" and "--verbose" in argv
          and "--no-session-persistence" in argv and flag(argv, "--setting-sources") == "project"
          and json.loads(flag(argv, "--settings") or "{}") == {"autoMemoryEnabled": False}
          and flag(argv, "--plugin-dir") == str(superpowers) and "--strict-mcp-config" in argv
          and json.loads(flag(argv, "--json-schema") or "{}") == schema and "--bare" not in argv,
          "runner: model, budget, stream-json, no persistence, project sources, no auto-memory, "
          "Superpowers plugin dir, strict MCP, JSON schema")
    check(flag(argv, "--tools") == "Read,Glob,Grep,Skill", "runner: tool allowlist Read,Glob,Grep,Skill")
    check(len(calls) == 2 and all(call["stdin"] == "" for call in calls), "runner: claude stdin is /dev/null")
    prompts = [flag(call["argv"], "-p") or "" for call in calls]
    check(len(prompts) == 2 and all(p.startswith(prompt_text) for p in prompts)
          and prompts[0].endswith("Request: " + by_id["n0-typo"]["request"]) and "Context:" not in prompts[0]
          and ("Context: " + by_id["n1-ui-tweak-after-n3"]["context"]) in prompts[1]
          and prompts[1].index("Context: ") < prompts[1].index("Request: "),
          "runner: prompt header, optional Context above Request")
    check(len(calls) == 2 and all(call["same_skill"] and call["fixture"] for call in calls),
          "runner: each run has the fixture repo with a copy of the working-copy skill")
    check(all(Path(call["cwd"]).parent == tmp and Path(call["cwd"]).name.startswith("skad-triage-eval.")
              for call in calls) and len({call["cwd"] for call in calls}) == 2 and tree(tmp) == [],
          "runner: one temp fixture per run under TMPDIR, all removed afterwards")
    check(out is not None and sorted(p.name for p in out.iterdir()) ==
          ["n0-typo.1.err", "n0-typo.1.jsonl", "n1-ui-tweak-after-n3.1.err", "n1-ui-tweak-after-n3.1.jsonl", "summary.tsv"],
          "runner: streams, stderr and summary saved in the out dir")
    summary = (out / "summary.tsv").read_text().splitlines() if out else []
    check(summary[:1] == ["id\trepeat\tverdict\tlevel\tmodel\tcost"]
          and summary[1:] == ["n0-typo\t1\tPASS\tN0\tfake-model\t0.01", "n1-ui-tweak-after-n3\t1\tPASS\tN1\tfake-model\t0.01"],
          "runner: summary.tsv rows (id, repeat, verdict, level, model, cost)")
    check("PASS n0-typo (1/1)" in result.stdout and f"Out: {out}" in result.stdout
          and "total cost $0.0200" in result.stdout, "runner: per-case verdict, out dir and total cost printed")

    result, calls, out = run("n0-typo", "n2-endpoint", overrides={"n0-typo": {"level": "N2"}})
    check(result.returncode == 1 and "FAIL n0-typo: level: expected N0, got N2" in result.stdout
          and "FAIL n0-typo (0/1)" in result.stdout and "PASS n2-endpoint (1/1)" in result.stdout,
          "runner: one wrong triage exits 1 and still runs the other cases")

    result, calls, out = run(env_extra={"SKAD_EVAL_MODEL": "opus", "SKAD_EVAL_BUDGET_USD": "0.20"})
    check(result.returncode == 0 and len(calls) == len(cases)
          and [c["id"] for c in cases] == [next(c["id"] for c in cases if ("Request: " + c["request"]) in
                                                flag(call["argv"], "-p")) for call in calls]
          and all(flag(call["argv"], "--model") == "opus" and flag(call["argv"], "--max-budget-usd") == "0.20"
                  for call in calls),
          "runner: without ids runs every case in order; model and budget from the environment")

    result, calls, out = run("n0-typo", overrides={"n0-typo": {"roles": ["implementer"]}},
                             env_extra={"SKAD_EVAL_REPEAT": "2"})
    check(result.returncode == 1 and len(calls) == 2 and result.stdout.count("FAIL n0-typo: roles") == 2
          and "FAIL n0-typo (0/2)" in result.stdout and out.is_dir()
          and sorted(p.name for p in out.glob("*.jsonl")) == ["n0-typo.1.jsonl", "n0-typo.2.jsonl"],
          "runner: SKAD_EVAL_REPEAT runs each case n times; it passes only if every repeat passes")

    result, calls, out = run("n0-typo", "no-such-case")
    check(result.returncode == 2 and not calls and "unknown case: no-such-case" in result.stderr,
          "runner: an unknown case id exits 2 before running anything")
    result, calls, out = run("n0-typo", env_extra={"SKAD_EVAL_REPEAT": "0"})
    check(result.returncode == 2 and not calls, "runner: an invalid repeat count exits 2")

    override = base / "override superpowers"
    (override / "skills" / "brainstorming").mkdir(parents=True)
    (override / "skills" / "brainstorming" / "SKILL.md").write_text("fake\n")
    result, calls, out = run("n0-typo", env_extra={"SKAD_EVAL_SUPERPOWERS_DIR": str(override)})
    check(result.returncode == 0 and calls and flag(calls[0]["argv"], "--plugin-dir") == str(override),
          "runner: SKAD_EVAL_SUPERPOWERS_DIR overrides the installed Superpowers")
    result, calls, out = run("n0-typo", env_extra={"SKAD_EVAL_SUPERPOWERS_DIR": str(base / "nothing")})
    check(result.returncode == 2 and not calls and "SKAD_EVAL_SUPERPOWERS_DIR" in result.stderr,
          "runner: a Superpowers dir without skills/brainstorming exits 2 naming the env var")
    plugins_text = plugins_file.read_text()
    plugins_file.write_text(json.dumps({"version": 2, "plugins": {}}))
    result, calls, out = run("n0-typo")
    check(result.returncode == 2 and not calls and "SKAD_EVAL_SUPERPOWERS_DIR" in result.stderr,
          "runner: no installed Superpowers exits 2 naming the env var")
    plugins_file.write_text(plugins_text)

    result, calls, out = run("n0-typo", with_claude=False)
    check(result.returncode == 2 and "claude not found on PATH" in result.stderr, "runner: missing claude exits 2")

    result, calls, out = run("n0-typo", env_extra={"SKAD_EVAL_OUT_DIR": None})
    stamped = list((base / "xdg" / "skad-squad" / "triage-evals").glob("*/summary.tsv"))
    check(result.returncode == 0 and len(stamped) == 1
          and re.fullmatch(r"\d{8}T\d{6}Z", stamped[0].parent.name) is not None,
          "runner: default out dir is $XDG_DATA_HOME/skad-squad/triage-evals/<UTC stamp>")

    check(tree(home) == home_before, "runner: the fake HOME gains no files (no .claude/projects, no memory)")

if failures:
    sys.exit(1)
print("test-triage-evals: all checks pass")
PY
