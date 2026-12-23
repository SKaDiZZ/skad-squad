#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$root" <<'PY'
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
roles = ("planner", "implementer-simple", "implementer", "implementer-sensitive", "reviewer")
question_relay = '''When a decision cannot be made from the brief (not a routine doubt), and a
coordinator ID is provided, send one message:
`herdr agent prompt <coordinator-id> "Question: <decision> Options: 1) … 2) … Recommended: …"`
Then end your turn; never wait or poll for the reply. The answer arrives later
in this same session; continue from there. Without a coordinator ID, put the
decision in your final report.'''
failures = []
def check(ok, message):
    print(("PASS " if ok else "FAIL ") + message)
    if not ok:
        failures.append(message)
    return ok
def markdown(path):
    return path.read_text().split("---", 2)[2].strip()
for folder, suffix, names in (
        ("agents", ".md", set(roles)),
        ("codex/agents", ".toml", {role.replace("-", "_") for role in roles}),
        ("herdr/templates", ".md", {f"ss-{role}" for role in roles})):
    check({p.stem for p in (root / folder).glob(f"*{suffix}")} == names,
          f"{folder}: exactly the five expected roles")
for role in roles:
    try:
        native = markdown(root / f"agents/{role}.md")
        herdr_path = root / f"herdr/templates/ss-{role}.md"
        template = markdown(herdr_path)
        toml = (root / f"codex/agents/{role.replace('-', '_')}.toml").read_text()
        body = re.search(r'developer_instructions = """\n(.*?)\n"""', toml, re.S)
        check(template.count(question_relay) == 1, f"{role}: decision relay ends the turn and resumes in the same session")
        shared = template.replace(question_relay + "\n\n", "", 1)
        check(body is not None and native == shared == body[1].strip(),
              f"{role}: shared body parity across three runtimes, apart from the Herdr decision relay")
        check("`Question: <decision> Options: 1) … 2) … Recommended: …`" in " ".join(native.split()),
              f"{role}: shared body states the Question format for decisions it cannot make")
        check("Keep command output short" in " ".join(native.split()),
              f"{role}: shared body keeps command output short (failures and summaries, not full logs)")
        check("Implement feedback in this same session" not in " ".join(native.split())
              and "in this same session; resolve" not in " ".join(native.split())
              and (not role.startswith("implementer") or "repair brief" in " ".join(native.split())),
              f"{role}: feedback may arrive in a fresh session's repair brief, not only the same session")
        if role == "reviewer":
            check("delta review" in " ".join(native.split()) and "full review" in " ".join(native.split()),
                  "reviewer: delta review checks the previous findings and touched code, or escalates to full")
        contract = " ".join(native.split("## Delivery contract", 1)[-1].split())
        check("## Delivery contract" in native and "brief file" in contract
              and "report path given in the assignment" in contract,
              f"{role}: delivery contract: brief file and report path")
        check("only that path and a summary of at most five lines" in contract
              and "never paste the full report there" in contract
              and "(status, SHA if any, blockers or Questions; a Question may exceed this)" in contract
              and "Without a report path, put the whole report in your final response" in contract
              and "a summary and its path" not in contract,
              f"{role}: with a report path the final response is only its path and a short summary")
        command = herdr_path.read_text().split("command: ", 1)[1].splitlines()[0]
        tab_argv = command.split(" ")
        check(tab_argv[0] == "claude" and "env" not in tab_argv,
              f"{role}: Herdr command starts with claude, no env prefix")
        check(all(tab_argv) and len(tab_argv) == len(shlex.split(command)),
              f"{role}: single-space argv split without quoted arguments")
        check("--strict-mcp-config" in tab_argv
              and not any(arg == "--mcp-config" or arg.startswith("--mcp-config=") for arg in tab_argv)
              and tab_argv.index("--strict-mcp-config") < len(tab_argv) - 1 and command.endswith(" --"),
              f"{role}: Herdr role starts without MCP servers (--strict-mcp-config, no --mcp-config)")
        if role.startswith("implementer"):
            argv = shlex.split(command)
            check(argv[0] == "claude" and "--dangerously-skip-permissions" in argv and command.endswith(" --")
                  and "Agent" in argv[argv.index("--disallowedTools") + 1].split(","),
                  f"{role}: Claude with git permissions, no invisible approvals or sub-agents")
            denied = {"Agent", "AskUserQuestion", "ExitPlanMode", "Workflow", "Artifact", "SendMessage"}
            native_deny = re.search(r"^disallowedTools: (.*)$", (root / f"agents/{role}.md").read_text(), re.M)
            native_deny = {tool.strip() for tool in native_deny[1].split(",")} if native_deny else set()
            skill_denied = role == "implementer-simple"
            check(set(argv[argv.index("--disallowedTools") + 1].split(",")) == denied | ({"Skill"} if skill_denied else set())
                  and native_deny == {"Agent"} | ({"Skill"} if skill_denied else set()),
                  f"{role}: Herdr and native deny lists" + (" include Skill" if skill_denied else " leave Skill allowed"))
        if role in ("planner", "reviewer"):
            argv = shlex.split(command)
            check(command.endswith(" --"), f"{role}: final separator, dropped by the Herdr launcher")
            flags = {flag: argv[argv.index(flag) + 1] for flag in
                     ("--model", "--permission-mode", "--allowedTools", "--disallowedTools") if flag in argv}
            check(flags.get("--model") == "opus" and flags.get("--permission-mode") == "dontAsk",
                  f"{role}: Claude Opus without plan mode or permission questions")
            check(set(flags.get("--allowedTools", "").split(",")) == {"Bash", "Read", "Grep", "Glob", "WebFetch", "WebSearch"}
                  and set(flags.get("--disallowedTools", "").split(",")) == {"Edit", "Write", "NotebookEdit", "Agent", "Skill", "AskUserQuestion", "ExitPlanMode", "Workflow", "Artifact", "SendMessage"},
                  f"{role}: read tools and write/dispatch limits")
            # squad launch appends the only --settings (the generated sandbox); a second one would replace it.
            sources = [arg for arg in argv if arg == "--setting-sources" or arg.startswith("--setting-sources=")]
            check(sources == ["--setting-sources"] and argv[argv.index("--setting-sources") + 1] == "user"
                  and not any(arg == flag or arg.startswith(flag + "=") for arg in argv
                              for flag in ("--settings", "--add-dir", "--dangerously-skip-permissions",
                                           "--allow-dangerously-skip-permissions", "--mcp-config", "--plugin-dir"))
                  and "bypassPermissions" not in command,
                  f"{role}: loads only user settings (one --setting-sources user, no other form), and no --settings, "
                  "--add-dir, --mcp-config, --plugin-dir or bypass flag that would replace, widen or escape the sandbox")
    except (OSError, IndexError) as error:
        check(False, f"{role}: {error}")
patterns = [("personal path", re.compile(r"/" + r"Users/")),
            # The SSH host token of a Git remote (user git, host github.com, colon) is not an email.
            ("email", re.compile(r"(?<![\w.+-])(?!git@github\.com:)[\w.+-]+@[\w-]+(?:\.[\w-]+)+")),
            ("ticket", re.compile(r"\b[A-Z]{2,5}-[0-9]+\b"))]
private = Path.home() / ".config/skad-squad/private-terms.txt"
terms = []
if private.is_file():
    terms = [line.strip() for line in private.read_text().splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
repo = root.parent.parent
instructions = [repo / "AGENTS.md", repo / "CLAUDE.md", repo / "INSTALL.md", repo / "scripts/check-setup.sh"]
for path in instructions:
    check(path.is_file(), f"{path.relative_to(repo)} present")
for path in sorted(list(root.rglob("*")) + instructions):
    if not path.is_file():
        continue
    content = path.read_text()
    for label, pattern in patterns:
        # The checker defines the patterns; it contains no private examples.
        if pattern.search(content):
            check(False, f"privacy ({label}): {path.relative_to(repo)}")
    if any(term.casefold() in content.casefold() for term in terms):
        check(False, f"privacy (private term, value hidden): {path.relative_to(repo)}")
check(not failures, "generic privacy and local private terms")
efforts = {}
for role in roles:
    native_effort = re.search(r"^effort: (\S+)$", (root / f"agents/{role}.md").read_text(), re.M)
    argv = (root / f"herdr/templates/ss-{role}.md").read_text().split("command: ", 1)[1].splitlines()[0].split(" ")
    herdr_effort = argv[argv.index("--effort") + 1] if argv.count("--effort") == 1 else None
    codex_effort = re.search(r'^model_reasoning_effort = "([^"]+)"$',
                             (root / f"codex/agents/{role.replace('-', '_')}.toml").read_text(), re.M)
    efforts[role] = (
        native_effort[1] if native_effort else None,
        herdr_effort,
        codex_effort[1] if codex_effort else None,
    )
check(all(native and native == herdr == codex_e and native in ("low", "medium", "high")
          for native, herdr, codex_e in efforts.values()),
      "every Herdr template and Codex TOML carries an effort equal to its native frontmatter effort, at most high: "
      + ", ".join(f"{role} {native}/{herdr}/{codex_e}" for role, (native, herdr, codex_e) in efforts.items()))
precedence = [re.search(r"^\s*line\s*=\s*'([^']+)'$", path.read_text(), re.M)
              for path in (repo / "INSTALL.md", repo / "scripts/check-setup.sh")]
check(all(precedence) and precedence[0][1] == precedence[1][1], "same precedence line in guide and checker")
skill = root / "skills/skad-squad/SKILL.md"
if check(skill.is_file(), "SKILL.md present"):
    check(len(skill.read_text().splitlines()) <= 120, "SKILL.md at most 120 lines")
    check(bool(re.search(r"^description: Use when", skill.read_text(), re.M)), "discoverable description")
    description = re.search(r"^description: (.*)$", skill.read_text(), re.M)
    check(description is not None and "brief" not in description[1] and "role" not in description[1]
          and "If the first message assigns a role" in skill.read_text(),
          "SKILL.md description does not auto-load the coordinator skill in role sessions")
    check("[question relay](references/herdr.md#question-relay)" in skill.read_text(),
          "SKILL.md points to the coordinator question relay")
    skill_text = skill.read_text()
    default_assignment = skill_text.split("## Default assignment", 1)[-1].split("\n## ", 1)[0]
    check("HERDR_ENV" in default_assignment and "[Claude Code](references/claude-code.md)" in default_assignment
          and "[Codex](references/codex.md)" in default_assignment
          and "no native substitution" not in skill_text and "no automatic fallback" not in skill_text,
          "SKILL.md: native fallback outside Herdr")
claude_code = (root / "skills/skad-squad/references/claude-code.md").read_text()
check("HERDR_ENV" in claude_code and "~/.claude/agents" in claude_code, "claude-code.md: fallback conditions")
roles_text = " ".join((root / "skills/skad-squad/references/roles.md").read_text().split())
sandbox_text = " ".join((root / "skills/skad-squad/references/sandbox.md").read_text().split())
check(all(fragment in sandbox_text for fragment in (
          "`--setting-sources user`", "exactly one `--settings`", "fails closed", "no network",
          "`~/.local/share/skad-squad/interactive`"))
      and "Native Claude planner and reviewer are not sandboxed" in roles_text
      and "sandbox.md#read-only-sandbox" in roles_text
      and "sandbox" in " ".join(claude_code.split()) and "not sandboxed" in " ".join(claude_code.split()),
      "sandbox.md states the Herdr read-only sandbox, its fail-closed start and limits; roles.md links it and, like claude-code.md, states the native limit")
temp_bullet = re.search(r"^- The per-user temp folder.*?(?=\n- |\n\n|\Z)",
                        (root / "skills/skad-squad/references/sandbox.md").read_text(), re.M | re.S)
temp_bullet = " ".join(temp_bullet[0].split()) if temp_bullet else ""
check(all(fragment in temp_bullet for fragment in (
          "follows such a link, even a dangling one", "can also swap a file you created there for such a link",
          "creating a new file exclusively (not with the Write or Edit tools) and filling it in that same step",
          "never with a plain redirect to a fixed name", "never write to it again by name",
          "Prefer `mktemp -u`", "`set -C` before `>`", "`f=$(mktemp -u \"${TMPDIR:-/tmp}/ss.XXXXXX\") && (set -C; cmd >\"$f\")`",
          "still opens an existing fifo or device", "not `tee`",
          "not in a subfolder such as a session's scratchpad",
          "(`/tmp/claude`, `~/.claude/debug`, `~/.npm/_logs`)"))
      and "While a sandboxed role runs" not in temp_bullet,
      "sandbox.md: files in temp are always created exclusively under an unpredictable name and filled in one step "
      "(mktemp -u with set -C, its limits), directly in TMPDIR rather than a swappable subfolder, never by a "
      "plain redirect to a fixed name or the Write/Edit tools, never written again by name, and likewise in the "
      "other writable paths")
temp_rule = " ".join(roles_text.split("## Temp files", 1)[-1].split())
check(all(fragment in temp_rule for fragment in (
          "untrusted at all times", "Keep briefs, records and reports out of it", "never run scripts from it",
          "creating a new file exclusively, directly in `TMPDIR`, and filling it in that same step",
          "`f=$(mktemp -u \"${TMPDIR:-/tmp}/ss.XXXXXX\") && (set -C; cmd >\"$f\")`", "Never use the Write or Edit tools, a fixed name or a subfolder",
          "never write to the file again by name", "`/tmp/claude`, `~/.claude/debug` and `~/.npm/_logs`")),
      "roles.md: every coordinator reads the short temp-file rule")
codex = (root / "skills/skad-squad/references/codex.md").read_text()
for name, text in (("claude-code.md", claude_code), ("codex.md", codex)):
    flat = " ".join(text.split())
    check(all(fragment in flat for fragment in (
              "Read your full assignment in the brief file <brief> before anything else.",
              "Worktree: <worktree>", "Report path: <report>", "delivery.md#state-and-human-gates", "Question:"))
          and "along with the brief" not in flat,
          f"{name}: native assignment names the brief file, worktree and report path")
herdr = (root / "skills/skad-squad/references/herdr.md").read_text()
before_launching = re.search(r"^## Before launching\n(.*?)(?=\n## |\Z)", herdr, re.M | re.S)
check(before_launching is not None and "report a blocker" not in before_launching[1]
      and "claude-code.md" in before_launching[1], "herdr.md: no blocker without Herdr")
follow_up = " ".join(herdr.split("## Follow-up, verification and cleanup", 1)[-1].split())
check('run only `squad status "$name"` and wait again if it is still `working`' in follow_up
      and 'run `squad read "$name"` only when the status is `unknown` or `blocked`' in follow_up
      and "if it is `idle` or `done`, continue as after exit 0" in follow_up
      and "read each role's report file, and run `squad read \"$name\"` for a role whose report is missing or "
          "empty: its final response carries the path and summary, or its Question." in follow_up
      and "If the report file is missing or empty, check `squad read \"$name\"` first" in follow_up
      and "write it to the report path and reply with its path." in follow_up,
      "herdr.md: waiting checkpoints use squad status; squad read only for unknown or blocked; reports come "
      "from the file; a rejected prompt is recovered from the terminal of a role with a missing or empty report")
check(not any(old in " ".join(herdr.split()) for old in
              ("when there is none", "for a role without one", "If the report file is missing,")),
      "herdr.md: no report rule keyed only on a missing report (launch creates sandboxed roles' reports empty)")
relay_section = re.search(r"^## Question relay\n\n(.*?)(?=\n## |\Z)", herdr, re.M | re.S)
coordinator_relay = " ".join(relay_section[1].split()) if relay_section else ""
check("`squad launch` creates their report empty" in coordinator_relay
      and "`squad read \"$name\"` when it is missing or empty" in coordinator_relay,
      "coordinator reads a sandboxed role's final response when its pre-created report is missing or empty")
delivery_text = " ".join((root / "skills/skad-squad/references/delivery.md").read_text().split())
check("a missing or empty report means they have not delivered, so read their final response "
      "([question relay](herdr.md#question-relay))" in delivery_text,
      "delivery.md: a missing or empty planner or reviewer report sends the coordinator to the final response")
check(all(fragment in delivery_text for fragment in (
          "The project's own instructions win", "roles run only the tests that cover the changed files",
          "The full set runs once on each commit that goes to review or, without a reviewer (N0, N1), to delivery",
          "reports it as left to the coordinator",
          "A text-only change or repair needs no full local run: say that CI runs it or, without CI, that it was not run",
          "already recorded as passed at the same SHA",
          "`--timeout <ms>", "about three times the usual duration", "do not repeat it",
          "Nobody waits for CI before pushing, delivering or merging (merging still needs the user's word)",
          "report any failure already visible")),
      "delivery.md: which tests run when, the time limit, and no waiting for CI")
check(all(fragment in coordinator_relay for fragment in
          ("brief/repo rules", "runtime's structured prompt", "role's options")),
      "coordinator answers locally or relays the role's options through a structured prompt")
check('Run `squad wait "$name"` until the role\'s Question turn ends before sending the answer '
      'with `squad prompt "$name" "$answer" --wait` to the same agent.' in coordinator_relay,
      "coordinator waits for the Question turn, then sends and waits for the answer turn on the same terminal")
check('A role idle after a Question is not delivery: do not record it as delivered or run '
      '`squad close` on it.' in coordinator_relay,
      "idle Question roles are not delivered or cleaned up")
references = root / "skills/skad-squad/references"
check(all("git worktree add" in text or "delivery.md#worktree" in text for text in
          ((references / "delivery.md").read_text(), herdr, claude_code, codex))
      and "## Worktree" in (references / "delivery.md").read_text(),
      "worktree rule documented in delivery.md, the Herdr protocol, claude-code.md and codex.md")
check("squad launch" in herdr and not any(raw in herdr for raw in ("herdr tab create", "herdr agent start", "herdr tab close")),
      "Herdr protocol launches and closes roles through the squad helper, with no raw herdr snippets")
roles_raw = (root / "skills/skad-squad/references/roles.md").read_text()
summary_rows = {}
for line in roles_raw.splitlines():
    match = re.match(r"^\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|$", line)
    if match and match[1] in roles:
        summary_rows[match[1]] = (match[2], match[3], match[4])
table_mismatches = []
for role in roles:
    agent_text = (root / f"agents/{role}.md").read_text()
    native_model = re.search(r"^model: (\S+)$", agent_text, re.M)
    native_effort = re.search(r"^effort: (\S+)$", agent_text, re.M)
    argv = (root / f"herdr/templates/ss-{role}.md").read_text().split("command: ", 1)[1].splitlines()[0].split(" ")
    herdr_model = argv[argv.index("--model") + 1] if argv.count("--model") == 1 else None
    herdr_effort = argv[argv.index("--effort") + 1] if argv.count("--effort") == 1 else None
    toml_text = (root / f"codex/agents/{role.replace('-', '_')}.toml").read_text()
    codex_model = re.search(r'^model = "([^"]+)"$', toml_text, re.M)
    codex_effort = re.search(r'^model_reasoning_effort = "([^"]+)"$', toml_text, re.M)
    row = summary_rows.get(role)
    if not (row and native_model and native_effort and herdr_model and herdr_effort and codex_model and codex_effort):
        table_mismatches.append(role)
        continue
    if (row[0] != f"{native_model[1]}, {native_effort[1]}"
            or row[1] != f"{codex_model[1]}, {codex_effort[1]}"
            or (row[2] != f"Claude {herdr_model}, {herdr_effort}"
                and not row[2].startswith(f"Claude {herdr_model}, {herdr_effort}, "))):
        table_mismatches.append(role)
check(len(summary_rows) == len(roles) and not table_mismatches,
      "roles.md summary table matches native, Codex and Herdr role files"
      + (": " + ", ".join(table_mismatches) if table_mismatches else ""))
check("## Model and effort by task" in roles_raw and all(fragment in roles_text for fragment in (
          "| Docs/text-only change, even in a sensitive area | N2 at most: implementer sonnet/high (or "
          "implementer-simple opus/medium at N1); reviewer opus/medium |",
          "| N2 behaviour change | implementer opus/medium; reviewer opus/high |",
          "| N3, not sensitive | planner opus/medium if design approved, else high; implementer opus/high; "
          "reviewer opus/high |",
          "| N3, sensitive code | planner opus/high; implementer-sensitive opus/high; reviewer opus/high |",
          "Sensitive areas still escalate code changes; only pure docs/text drops a level.",
          "`squad launch --level`", "`reasoning_effort`"))
      and "keeps the implementer's session" not in roles_text
      and "xhigh" not in roles_text and "xhigh" not in claude_code and "xhigh" not in codex,
      "roles.md: model and effort by task table, per-runtime dispatch, max effort high")
check("references/roles.md#model-and-effort-by-task" in skill_text and "delta" in skill_text
      and "round counter persists" in " ".join(skill_text.split()) and "keep their session" not in skill_text,
      "SKILL.md links the model/effort table, states delta re-reviews and a fresh implementer per repair round")
check(all(word in herdr for word in ("--level", "--model", "`model`", "squad brief", "squad collect")),
      "herdr.md documents squad launch --level and --model, the JSON model, squad brief and squad collect")
later_request = "A later request in the same PR gets a fresh implementer of the role its own triage picks, with its own round count."
skill_flat = " ".join(skill_text.split())
check(later_request in skill_flat
      and "For a repair round or a later request" not in skill_flat + roles_text,
      "SKILL.md: a repair round keeps the role; a later request gets its own triage, role and round count")
check("Code there is N3; a pure docs/text change there is N2 at most" in skill_flat,
      "SKILL.md triage: pure docs/text in a sensitive area is N2 at most, code there is N3 (matches roles.md table)")
stale = ("Keep the implementer alive until delivery", "Send feedback with SendMessage to the same ID",
         "followup/resume for each repair", "Keep the sole implementer", "Reuse the live implementer",
         "keep their session", "same implementer")
dispatch_docs = {name: " ".join((references / name).read_text().split())
                 for name in ("herdr.md", "claude-code.md", "codex.md", "superpowers.md")}
dispatch_docs["README.md"] = " ".join((root / "README.md").read_text().split())
check(not [(name, old) for name, text in dispatch_docs.items() for old in stale if old in text],
      "no dispatch doc keeps the implementer's session for repairs: "
      + ", ".join(f"{name}: {old}" for name, text in dispatch_docs.items() for old in stale if old in text))
# SKILL.md is the only place that states the repair and delta-review rules; the rest link to it.
limits = " ".join(skill_text.split("## Execution limits", 1)[-1].split("\n## ", 1)[0].split())
check(all(fragment in limits for fragment in (
          "close it and launch a fresh one (same role and worktree)", "original brief path, previous report path, findings to fix, current SHA",
          "at most two repair rounds per request; never reset it", "a fresh delta reviewer gets the previous findings and "
          "`git diff <reviewed SHA> <new SHA>` at medium effort (high after implementer-sensitive)",
          "if it asks for a full review with a reason, run one")),
      "SKILL.md execution limits state the repair round, its brief and limit, and the delta review")
dispatch_docs["roles.md"] = roles_text
rule_copies = [name for name, text in dispatch_docs.items() if name != "README.md"
               and ("SKILL.md#execution-limits" not in text or "git diff <reviewed SHA>" in text or "at most two" in text)]
check(not rule_copies, "references link SKILL.md's execution limits instead of repeating them"
      + (": " + ", ".join(rule_copies) if rule_copies else ""))
# What the coordinator reads for a Herdr task; keep it small, every session pays for it.
herdr_reading = sum(len(path.read_bytes()) for path in [skill] + [
    references / name for name in ("herdr.md", "roles.md", "delivery.md", "superpowers.md")])
check(herdr_reading <= 30000, f"the coordinator's Herdr reading is at most 30000 bytes: {herdr_reading}")
paths = [skill, root / "skills/skad-squad/references/delivery.md"] + [
    root / folder / name for role in roles for folder, name in (
        ("agents", role + ".md"),
        ("codex/agents", role.replace("-", "_") + ".toml"),
        ("herdr/templates", "ss-" + role + ".md"))]
for path in paths:
    content = path.read_text() if path.is_file() else ""
    paragraph = next((part for part in re.split(r"\n\s*\n", content) if "`language`" in part), "")
    paragraph = " ".join(paragraph.split())
    position = 0
    for fragment in ("AGENTS.md / CLAUDE.md", "`language`", "commits", "English"):
        position = paragraph.find(fragment, position)
        if position < 0:
            break
        position += len(fragment)
    check(position >= 0 and "Spanish" not in paragraph
          and all(word in content for word in ("PRs", "tickets", "es|en")),
          f"project-language rule in {path.relative_to(root)}")
def anchors(path):
    # GitHub-style heading anchors: lowercase, punctuation dropped, spaces to hyphens.
    return {re.sub(r"[^\w\- ]", "", heading.strip().lower()).replace(" ", "-")
            for heading in re.findall(r"^#{1,6} (.+)$", path.read_text(), re.M)}
broken = []
documents = sorted(set(root.rglob("*.md")) | {repo / name for name in ("README.md", "INSTALL.md", "PLAYBOOK.md", "AGENTS.md")})
for document in documents:
    text = re.sub(r"```.*?```", "", document.read_text(), flags=re.S)
    for link in re.findall(r"\]\(([^)\s]+)\)", text):
        if re.match(r"[a-z][a-z0-9+.-]*:", link):
            continue
        target, _, anchor = link.partition("#")
        resolved = (document.parent / target).resolve() if target else document
        if not resolved.exists() or (anchor and resolved.suffix == ".md" and anchor not in anchors(resolved)):
            broken.append(f"{document.relative_to(repo)} -> {link}")
check(not broken, "relative Markdown links resolve" + (": " + ", ".join(broken) if broken else ""))
# `make test` is quiet: FAIL/SKIP lines and each suite's last line, everything but PASS on failure, exit status kept.
# It runs make with fake SUITES only: a recipe that ignored them would run this checker again, recursively, so it
# needs the recipe to use $(SUITES), and a nested checker (the marker in its environment) never runs make test.
test_recipe = re.search(r"^test:\n((?:\t.*\n)+)", (repo / "Makefile").read_text(), re.M)
if os.environ.get("SKAD_SQUAD_MAKE_TEST_CHECK"):
    print("SKIP make test output: already inside the make test check")
elif not check(test_recipe is not None and "$(SUITES)" in test_recipe[1],
               "Makefile: the test recipe runs the suites listed in $(SUITES)"):
    pass
elif shutil.which("make"):
    suites = Path(tempfile.mkdtemp(prefix="make-test-check-"))
    try:
        fakes = {"pass": "echo 'PASS a'\necho 'PASS b'\necho 'SKIP c: no tool'\necho 'pass: 2 checks'\n",
                 "fail": "echo 'PASS x'\necho 'FAIL y'\necho 'Traceback: boom' >&2\nexit 1\n",
                 "silent": "exit 3\n",
                 "next": "echo 'PASS next'\necho 'NEXT RAN'\n"}
        for name, body in fakes.items():
            (suites / f"{name}.sh").write_text(body)
        make_env = {key: value for key, value in os.environ.items()
                    if key not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "VERBOSE", "SUITES")}
        make_env["SKAD_SQUAD_MAKE_TEST_CHECK"] = "1"
        def make_test(*names, verbose=False):
            result = subprocess.run(["make", "-s", "-C", str(repo), "test",
                                     "SUITES=" + " ".join(str(suites / f"{name}.sh") for name in names)]
                                    + (["VERBOSE=1"] if verbose else []),
                                    text=True, capture_output=True, timeout=60, env=make_env)
            return result.returncode, result.stdout + result.stderr
        rc, out = make_test("pass", "pass")
        check(rc == 0 and out == "SKIP c: no tool\npass: 2 checks\n" * 2,
              "make test prints only FAIL/SKIP lines and each suite's summary line when suites pass" + ("" if rc == 0 else f": {out!r}"))
        rc, out = make_test("fail", "next")
        check(rc != 0 and "FAIL y" in out and "Traceback: boom" in out and "PASS" not in out and "NEXT RAN" in out,
              "make test on a failing suite exits non-zero, shows its FAIL lines and stderr, hides PASS, still runs the rest")
        rc, out = make_test("silent", "next")
        check(rc != 0 and "silent.sh failed (exit 3)" in out and "NEXT RAN" in out,
              "make test keeps a silent suite's failure (non-zero), names it and still runs the rest")
        rc, out = make_test("pass", "fail", "next", verbose=True)
        check(rc != 0 and "PASS a" in out and "PASS x" in out and "Traceback: boom" in out
              and out.index("PASS a") < out.index("PASS x") < out.index("NEXT RAN"),
              "make test VERBOSE=1 prints everything in suite order, PASS lines included, and still fails")
    finally:
        shutil.rmtree(suites)
else:
    print("SKIP make test output: make is not installed")
# `make guides` must not fail just because no module has guide specs yet.
if shutil.which("make"):
    specs = sorted(str(path.relative_to(repo)) for path in repo.glob("methodology/*/docs/guides/*.json"))
    with tempfile.TemporaryDirectory(prefix="guides-check-") as recordings:
        # With specs, only print the command: rendering needs recordings, Pillow and ffmpeg.
        guides = subprocess.run(["make", "-s", "-C", str(repo), *(["-n"] if specs else []), "guides",
                                 f"RECORDINGS={recordings}"], text=True, capture_output=True, timeout=60)
    output = guides.stdout + guides.stderr
    check(guides.returncode == 0 and (all(spec in output for spec in specs) if specs else "no guide specs" in output),
          "make guides succeeds without specs and passes every spec otherwise" + ("" if guides.returncode == 0 else f": {output.strip()}"))
else:
    print("SKIP make guides: make is not installed")
if failures:
    sys.exit(1)
print("check-roles: all checks pass")
PY
