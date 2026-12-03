# Roles and contracts

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).

Models are dispatch preferences, not promises of cost or quality.
Check the runtime catalogue and schema; record the requested and confirmed model
separately. If a required capability is missing, report a blocker.
Do not change global configuration to force it.

| Role | Native Claude | Native Codex (effort) | Herdr (CLI, model) |
|---|---|---|---|
| planner | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk, sandboxed |
| implementer-simple | sonnet, medium | gpt-6-luna, medium | Claude sonnet, medium |
| implementer | opus, high | gpt-6.1-sol, high | Claude opus, high |
| implementer-sensitive | opus, xhigh | gpt-6.1-sol, xhigh | Claude opus, xhigh |
| reviewer | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk, sandboxed |

Planner and reviewer use Opus in all Claude dispatches.
These are the template and frontmatter defaults; the coordinator picks each dispatch's
model and effort from [Model and effort by task](#model-and-effort-by-task).
Public names use hyphens; Codex TOML files/names use
`implementer_simple` and `implementer_sensitive` for local compatibility.
All three formats keep the same body, checked by `tests/check-roles.sh`.

## Model and effort by task

Spend in proportion to the consequence of the change. Pick each dispatch's role, model and
effort from this table:

| Situation | Role, model/effort |
|---|---|
| Docs/text-only change, even in a sensitive area | N2 at most: implementer sonnet/high (or implementer-simple sonnet/medium at N1); reviewer opus/medium |
| N2 behaviour change | implementer opus/medium; reviewer opus/high |
| N3, not sensitive | planner opus/medium if design approved, else high; implementer opus/high; reviewer opus/high |
| N3, sensitive code | planner opus/high; implementer-sensitive opus/xhigh; reviewer opus/xhigh |

Sensitive areas still escalate code changes; only pure docs/text drops a level.
A delta re-review ([SKILL.md](../SKILL.md#execution-limits)) runs at medium, or high after
implementer-sensitive.

Apply it per runtime: Herdr `squad launch --model M --effort E` (claude templates; codex
templates refuse both), native Claude Agent `model` and `effort`, and native Codex
`reasoning_effort` with the effort from the table, keeping the Codex models above.

## Contracts

- Planner: inspection only; current behaviour, reproduction, assigned level
  N0–N3 and reasons, criteria, exclusions, steps, validation and blockers.
- Implementers: sole writer in the specified worktree; SHA, files, evidence per
  criterion, checks run/omitted and risks. The sensitive role includes invariants.
  Each finding received includes a disposition and evidence.
- Reviewer: fresh context; final SHA reviewed, verdict, findings with priority,
  file/line, consequence and reproduction or reasoning; unproven criteria and
  limitations. Only binding repo standards.

No role creates agents, publishes, changes the tracker or merges. Only one implementer
writes at a time. For a repair round, the coordinator closes it and launches a fresh one
(same role and worktree) with a compact brief: original brief path, previous report path,
findings to fix and current SHA. The round counter persists, with at most two repair rounds
per request. A later request in the same PR gets a fresh implementer of the role its own
triage picks, with its own round count. Planner and reviewers are retired after their
reports are recorded.
Triage is already complete: no worker invokes process skills that dispatch
agents or ask the user questions; return doubts and blockers in the final report.

## Sensitive areas and permissions

Read AGENTS.md / CLAUDE.md for domain areas. Authentication, SQL, migrations,
security, critical architecture, irreversible changes and deployment require
escalation. If implementer-simple discovers them, it stops writing and returns the
assignment to the coordinator; it does not decide a design independently.

Native Claude planner and reviewer are not sandboxed: they deny editing tools, but their
Bash and MCP rest on the read-only contract, because native sub-agents share the
coordinator's process and sandbox settings and agent frontmatter cannot carry a sandbox.
Herdr is the enforced path ([read-only sandbox](#read-only-sandbox)).
The contract allows one write outside the worktree for every role: its report
file in private state, written with Bash when editing tools are disabled.
Native Codex sub-agents inherit the parent's sandbox and approval settings, which an agent
file cannot replace; the TOML is an instruction source, not a permission guarantee. In Herdr, implementers
run Claude Code with `--dangerously-skip-permissions` so edits, tests and commits do
not stop at invisible approvals, and deny
`Agent,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`;
implementer-simple also denies `Skill` (here and in its native frontmatter) and follows
the [extracted practices](superpowers.md#extracted-practices) instead. This does not
expand scope or authorise new actions: the contract limits them to the assignment.
The first bypass launch on a machine may show Claude Code's one-time confirmation
dialog (`agent_not_ready`); ask the user before accepting it.

In Herdr, planner and reviewer use `--permission-mode dontAsk` and `--setting-sources user`, allow
`Bash,Read,Grep,Glob,WebFetch,WebSearch` and deny
`Edit,Write,NotebookEdit,Agent,Skill,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`.
Both commands end in ` --`; Herdr drops it because the brief is sent with `herdr agent prompt`.
They do not use plan mode, and their Bash runs in a [read-only sandbox](#read-only-sandbox).
Every Herdr role also starts with `--strict-mcp-config` and no `--mcp-config`, so it loads
no MCP servers or their instructions: roles never use the tracker, and the coordinator
copies the criteria into the brief.
Native Claude agents retain their frontmatter and their own limits.

## Read-only sandbox

In Herdr, `squad launch` adds exactly one `--settings` to the planner's and reviewer's command:
a file it writes as `~/.config/skad-squad/sandbox/<name>.json` (0600, outside every folder the
sandbox can write) that runs every Bash command, and the processes it starts, in Claude Code's OS
sandbox (bubblewrap and socat on Linux, Seatbelt on macOS). WSL2 is supported as Linux; WSL1 and
native Windows have no sandbox, so Claude Code refuses to start planner and reviewer there
(`failIfUnavailable`); nothing runs unsandboxed.

- Bash writes only to the role's own report file and the per-user temp folder, plus the paths
  Claude Code always leaves writable (per its 2.1.335 binary: `/tmp/claude`, `~/.claude/debug`,
  `~/.npm/_logs` and some `/dev` nodes such as `/dev/null`; not probed live). It never writes
  to the launch folder, any work tree of the repository (main checkout and every linked worktree),
  its git dir or the shared git dir (no commits, branches or index changes), nor to the settings
  folder (denied too, as your own `allowWrite` entries merge in).
- `squad launch` creates the report empty (0600) in `~/.local/share/skad-squad/interactive`, and
  the role overwrites it in place (a heredoc). Next to it, the role cannot create, rename or remove
  files, folders or symlinks (verified live on Linux; macOS is unverified), so other runs' briefs,
  reports and records, install state (manifest, backups), profiles and the settings files stay out
  of reach. `squad launch` refuses (exit 2, before opening a tab) a report outside that folder, a
  report path that runs through a symlink below it, and an existing report that is not an empty
  regular file with a single link: a link or a shared file would carry the role's write elsewhere.
- Bash has no network (`git push`, `gh`, `curl` fail). On Linux it cannot open Unix sockets either
  (verified); macOS is unverified.
- It fails closed. `squad launch` refuses (exit 3, before opening a tab) without the OS sandbox;
  with a template that has `--settings`, `--add-dir`, a bypass flag, `--mcp-config`, `--plugin-dir`
  or anything but exactly one `--setting-sources user` (a second `--settings` silently replaces the
  first; repository hooks, MCP servers and plugins run outside the sandbox); when the settings path
  needs shell quoting or is anything but a regular file; or when its folder is a symlink. Claude
  Code refuses to start when the sandbox cannot, and ignores `dangerouslyDisableSandbox`.
- `--setting-sources user` keeps the repository's `.claude/settings*.json` (hooks, permissions,
  env, sandbox entries) from loading; with the sandbox set from `--settings`, Claude Code ignores
  project entries that would loosen it anyway.

Limits:

- Only Bash is sandboxed: Read, Grep and Glob read whatever the user can, and WebFetch and
  WebSearch keep their own network access. Claude Code's own process (not Bash) creates an empty
  `.claude/.cc-writes/` folder in the launch folder and, for a linked worktree, in the main
  checkout (seen live on Linux); git does not show an empty folder.
- The tool description Claude Code shows the model may list the worktree (or its git dir) as
  writable; it is not, and such writes fail.
- Herdr's control socket is a Unix socket, so a sandboxed planner or reviewer cannot run
  `herdr agent prompt`. `squad launch` sends it no `Coordinator ID`, so it returns its summary
  or Question in its final response and report file, and the coordinator relies on `squad wait`,
  the report file and `squad read` ([question relay](herdr.md#question-relay)). Implementers keep the ID.
- The per-user temp folder (`TMPDIR`, e.g. `/tmp/claude-<uid>`) is writable and holds every Claude
  Code session's scratchpad. A role can change files there and plant symlinks that outlive it, and
  a write that creates a file by name (`>`, `cat >`, `tee`) follows such a link, even a dangling
  one, wherever it points. A role that runs at the same time or later can also swap a file you
  created there for such a link. Treat that folder as untrusted at all times: the coordinator and
  implementers keep briefs, records and reports out of it, never run scripts from it, and write
  there only by creating a new file exclusively (not with the Write or Edit tools) and filling it
  in that same step, never with a plain redirect to a fixed name, and never write to it again by
  name (`>>`, a second `>`, `tee -a`). Prefer `mktemp -u` for a name nobody can predict and
  `set -C` before `>` for the write: `f=$(mktemp -u) && (set -C; cmd >"$f")`. `set -C` refuses an
  existing regular file or dangling link but still opens an existing fifo or device, which the
  unpredictable name rules out; it covers only the shell's own redirections, not `tee`; and
  filling a file that plain `mktemp` created reopens it by name. Create it directly in `TMPDIR`,
  as `mktemp -u` without a template does, not in a subfolder such as a session's scratchpad: a
  role can swap that folder for a link to any other folder, and even an exclusive create follows
  it. The same applies to the other paths the sandbox always leaves writable (`/tmp/claude`,
  `~/.claude/debug`, `~/.npm/_logs`).
- Your `~/.claude/settings.json` still loads: its sandbox entries (`excludedCommands`, `allowWrite`,
  `allowedDomains`, `allowAllUnixSockets`, `allowUnixSockets`, `allowLocalBinding`,
  `enableWeakerNestedSandbox`, `httpProxyPort`, `socksProxyPort`, `allowMachLookup` and
  `enableWeakerNetworkIsolation` on macOS, and `allowNestedUserNamespaces`, which on Linux lets
  Bash drop the read-only binds behind denyWrite) and `permissions.additionalDirectories` widen or
  weaken the roles' sandbox too, and `scripts/check-setup.sh` warns about them. Managed settings
  outrank `--settings`.
- A project's tests that need `~/.cache`, another writable folder or the network fail inside
  the sandbox; the reviewer reports them as checks not run.
- Native dispatch and Codex templates are not sandboxed (see above); `squad launch` says so for
  a codex planner or reviewer template.
