# Planner and reviewer sandbox

Reference for a `squad launch` that exits 3, for changing the sandbox or its templates, and for a
sandboxed role's failed check. Normal dispatch does not need it: [herdr.md](herdr.md) has the rules.
Herdr here includes herdr-app ([hc.md](hc.md)), which gets the same sandbox.

## Read-only sandbox

In Herdr, `squad launch` adds exactly one `--settings` to the planner's and reviewer's command:
a file it writes as `~/.config/skad-squad/sandbox/<name>.<random>.json` (`<name>.<random>.hc.json` in
herdr-app; 0600, outside every folder the sandbox can write; [one per launch](#settings-files)) that runs every Bash command, and the processes it
starts, in Claude Code's OS sandbox (bubblewrap and socat on Linux, Seatbelt on macOS). WSL2 is supported as Linux; WSL1 and
native Windows have no sandbox, so Claude Code refuses to start planner and reviewer there
(`failIfUnavailable`); nothing runs unsandboxed.

- Bash writes only to the role's own report file and the per-user temp folder, plus the paths
  Claude Code always leaves writable (per its 2.1.335 binary: `/tmp/claude`, `~/.claude/debug`,
  `~/.npm/_logs` and some `/dev` nodes such as `/dev/null`; not probed live). It never writes
  to the launch folder, any work tree of the repository (main checkout and every linked worktree),
  its git dir or the shared git dir (no commits, branches or index changes), nor to the settings
  folder (denied too, as your own `allowWrite` entries merge in).
- `squad launch` creates the report empty (0600) in `~/.local/share/skad-squad/interactive`, and
  the role overwrites it in place (a heredoc). Next to it, the role cannot create, link or overwrite
  files (verified live on Linux and macOS), nor rename or remove them (not probed), so other runs'
  briefs, reports and records, install state (manifest, backups), profiles and the settings files stay
  out of reach. `squad launch` refuses (exit 2, before opening a tab) a report outside that folder, a
  report path that runs through a symlink below it, and an existing report that is not an empty
  regular file with a single link: a link or a shared file would carry the role's write elsewhere.
- Bash has no network (`git push`, `gh`, `curl` fail). On Linux it cannot open Unix sockets either
  (verified). On macOS it can create one but not connect to Herdr's or hc's (verified live); hc on Linux
  is unverified.
- It fails closed. `squad launch` refuses (exit 3, before opening a tab) without the OS sandbox;
  with a template that has `--settings`, `--add-dir`, a bypass flag, `--mcp-config`, `--plugin-dir`
  or anything but exactly one `--setting-sources user` (a second `--settings` silently replaces the
  first; repository hooks, MCP servers and plugins run outside the sandbox); when the settings path
  needs shell quoting (Herdr only; hc uses no shell) or already exists; or when its folder is a
  symlink. Claude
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
- Herdr's and hc's control sockets are Unix sockets, so a sandboxed planner or reviewer cannot run
  `herdr agent prompt` or `hc send`. `squad launch` sends it no `Coordinator ID`, so it returns its summary
  or Question in its final response and report file, and the coordinator relies on `squad wait`,
  the report file and `squad read` ([question relay](herdr.md#question-relay)). Implementers keep the ID.
- In herdr-app, never turn on recovery (`hc keep`, or `--keep`) for a role: hc would restart it with a
  resume command that may lack these settings. `squad` never does.
- The per-user temp folder (`TMPDIR`, e.g. `/tmp/claude-<uid>`) is writable and holds every Claude
  Code session's scratchpad. A role can change files there and plant symlinks that outlive it, and
  a write that creates a file by name (`>`, `cat >`, `tee`) follows such a link, even a dangling
  one, wherever it points. A role that runs at the same time or later can also swap a file you
  created there for such a link. Treat that folder as untrusted at all times: the coordinator and
  implementers keep briefs, records and reports out of it, never run scripts from it, and write
  there only by creating a new file exclusively (not with the Write or Edit tools) and filling it
  in that same step, never with a plain redirect to a fixed name, and never write to it again by
  name (`>>`, a second `>`, `tee -a`). Prefer `mktemp -u` for a name nobody can predict and
  `set -C` before `>` for the write:
  `f=$(mktemp -u "${TMPDIR:-/tmp}/ss.XXXXXX") && (set -C; cmd >"$f")`. `set -C` refuses an
  existing regular file or dangling link but still opens an existing fifo or device. The
  unpredictable name makes that unlikely, not impossible: macOS's `mktemp -u` creates the file for a
  moment, so a role watching a role-writable `TMPDIR` could see the name and plant one, and the write
  then hangs or leaks. `set -C` covers only the shell's own redirections, not `tee`; and
  filling a file that plain `mktemp` created reopens it by name. Keep the template: without one,
  macOS's `mktemp` ignores `TMPDIR` (see the macOS limit below). Create the file directly in
  `TMPDIR`, not in a subfolder such as a session's scratchpad: a role can swap that folder for
  a link to any other folder, and even an exclusive create follows it. The same applies to the other
  paths the sandbox always leaves writable (`/tmp/claude`, `~/.claude/debug`, `~/.npm/_logs`).
- Your `~/.claude/settings.json` still loads: its sandbox entries (`excludedCommands`, `allowWrite`,
  `allowedDomains`, `allowAllUnixSockets`, `allowUnixSockets`, `allowLocalBinding`,
  `enableWeakerNestedSandbox`, `httpProxyPort`, `socksProxyPort`, `allowMachLookup` and
  `enableWeakerNetworkIsolation` on macOS, and `allowNestedUserNamespaces`, which on Linux lets
  Bash drop the read-only binds behind denyWrite) and `permissions.additionalDirectories` widen or
  weaken the roles' sandbox too, and `scripts/check-setup.sh` warns about them. Managed settings
  outrank `--settings`.
- A project's tests that need `~/.cache`, another writable folder or the network fail inside
  the sandbox; the reviewer reports them as checks not run.
- On macOS some system tools ignore `TMPDIR` and use folders that the sandbox keeps read-only, so in a
  planner or reviewer they always fail: `mktemp` without a full template path, `-t` and `-d`
  included ("mkstemp failed", "mkdtemp failed" with `-d`; `-p "$TMPDIR"` works), and heredocs and
  here-strings in `/bin/sh` and `/bin/bash` 3.2 ("cannot create temp file for here document"). zsh's
  heredocs work, so on macOS the settings file also sets `CLAUDE_CODE_SHELL` to `/bin/zsh`: these two
  roles run their Bash commands in zsh whatever your shell is, and a `CLAUDE_CODE_SHELL` of your own
  does not apply to them. What your bash startup files define is missing and zsh's own (such as
  `~/.zshenv`) apply: one that resets `TMPPREFIX` breaks heredocs again. zsh also does not split
  unquoted variables. Scripts and makefiles that use
  `sh` or `bash` keep the limit, this repository's `make test` included: the reviewer reports such a
  check as not run, and the coordinator runs it with
  `squad verify --timeout <ms> <worktree> <new-file-outside-it> -- make test`. Making those folders writable would open
  them to every other program's temp files, so the sandbox does not.
- Native dispatch and Codex templates are not sandboxed (see above); `squad launch` says so for
  a codex planner or reviewer template, and in herdr-app refuses every codex template.

### Settings files

Each launch writes a settings file of its own, so two launches of one name cannot give a role the other's
sandbox. Only one of them gets the name; the other exits 4, or 1 when Herdr cannot say who has the name, and
removes only its own tab and file. The launch record (`~/.local/share/skad-squad/dispatch`) names the role's
file, and `squad close` removes that file and the record. It removes nothing outside the settings folder, of another role or through a link. Roles
launched before the names were unique have `<name>.json`, and every command still works for them.

`squad close` finds the file only through the record, so one is left over when the record is missing or of another
launch, even if the close succeeds:

- after a launch cut before it wrote the record: by `kill -9`, or by another signal once it had begun to start the role;
- after a launch in Herdr that could not write its record (it prints a warning);
- after a launch that failed when `squad` could not tell whether the role was running, or could not close its tab
  or terminal;
- after a tab or terminal closed by hand;
- in the rare case that a new launch writes its record just as `squad close` removes the old one of that name.

It blocks nothing and no later launch reads it. You may delete the files of names without a live role; `squad` does
not, as it cannot be sure.

Known limit: two named Herdr sessions with a role of the same name share one launch record
(`dispatch/<name>.json`). Each role still runs with its own settings, but the later launch replaces the record,
so `collect` in the other session refuses it or reads the wrong report. When both tabs have the same ID,
`squad close` there also removes the later role's settings file and record. Use different names. In herdr-app
each session has its own records ([hc.md](hc.md)).

## Herdr template flags

In Herdr, implementers
run Claude Code with `--dangerously-skip-permissions` so edits, tests and commits do
not stop at invisible approvals, and deny
`Agent,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`;
implementer-simple also denies `Skill` (here and in its native frontmatter) and follows
the [extracted practices](superpowers.md#extracted-practices) instead. This does not
expand scope or authorise new actions: the contract limits them to the assignment.

In Herdr, planner and reviewer use `--permission-mode dontAsk` and `--setting-sources user`, allow
`Bash,Read,Grep,Glob,WebFetch,WebSearch` and deny
`Edit,Write,NotebookEdit,Agent,Skill,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`.
Both commands end in ` --`; Herdr drops it because the brief is sent with `herdr agent prompt`.
They do not use plan mode, and their Bash runs in a [read-only sandbox](#read-only-sandbox).
Every Herdr role also starts with `--strict-mcp-config` and no `--mcp-config`, so it loads
no MCP servers or their instructions: roles never use the tracker, and the coordinator
copies the criteria into the brief.
