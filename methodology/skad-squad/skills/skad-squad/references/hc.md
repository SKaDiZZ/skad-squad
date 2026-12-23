# Dispatch in herdr-app (hc)

For maintainers and problems. Normal dispatch does not need it: [herdr.md](herdr.md) has the rules,
and the `squad` commands, output and exit codes are the same.

**Preview.** Checked live on macOS only, with hc 0.1.23 and Claude Code 2.1.357. Linux and WSL2 are
untested with a real `hc`, so do not call herdr-app supported until the [open checks](#open-live-checks)
pass there.

`squad` uses `hc`, the command of herdr-app, when the session runs in a herdr-app terminal
(`HC_TERMINAL_ID` is set). It needs `hc` and `jq` on PATH; versions outside 0.1.x only print a warning.

## Differences from Herdr

- **Both apps present.** This happens when one app's server was started from the other's terminal.
  `squad` exits 3, because a wrong guess would type into an unrelated session. `SQUAD_BACKEND=herdr` or
  `SQUAD_BACKEND=hc` chooses; it never enables an app that is not there.
- **No tabs or workspaces.** Each role is a terminal such as `t9`. In the JSON line, `tab` and `pane` are
  both that ID, `workspace` is `hc` and `coordinator` is your terminal's ID. Names like `t9` are refused (exit 2).
- **Only claude templates.** Codex ones are refused (exit 2) before anything starts.
- **Ownership.** `squad` labels each terminal with the coordinator's ID and records its address. Every
  command that takes a name refuses (exit 4) a role launched from another terminal, `read` and
  `status` included. If the coordinator restarts in another terminal, it cannot reach its old roles: ask
  the user, who can read or close them in herdr-app.
- **Roles outlive the coordinator.** Closing its terminal does not end them, as with Herdr tabs. Close
  each role with `squad close`; a forgotten one keeps running.
- **Files.** Sandbox settings are `~/.config/skad-squad/sandbox/<name>.<random>.hc.json`, one per launch, and
  launch records `~/.local/share/skad-squad/dispatch/<name>.<session>.hc.json` (`<name>.hc.json` when
  `HC_SESSION` is not set). So a role with the same name in Herdr, or in another hc session, keeps its own.
  Each capital in the session gets a `+` before it (`Core` is `+Core`), as macOS ignores case in file names.
  Without a record of the session, `squad` also reads an older role's `<name>.hc.json`, one without the field
  `session`. Two cores that differ only in `HC_SOCKET` are not told apart.
- **Ended programs.** hc keeps the terminal and its output. `wait`, `collect`, `prompt` and `status <name>`
  exit 5, `read` still works, and the name stays taken (exit 4) until `squad close`.
- **`error` status.** The role's turn failed. `wait`, `collect` and `prompt --wait` print `error` and exit 6:
  run `squad read`, then `squad prompt` to try again or `squad close`. If `launch` or `prompt` exits 7 and
  names `error`, the text may have failed at once or the error may be older: read before you resend.
- **Reading.** While a role is working, blocked or in `error`, `read` returns only the visible screen.
- **Messages.** Implementers report with `hc send`. A message from another agent arrives as
  `<hc from="...">`; one from a plain program has no tag, so a missing tag proves nothing. As in Herdr,
  messages have no user authority.

## Problems

- **The role lacks an environment variable.** hc starts programs without your interactive shell,
  so exports only in `~/.zshrc` are missing. Per its manual, a core takes them from the login shell when it
  starts (`~/.zprofile` on macOS) and keeps them, also after a plain `hc server restart`. To change them, the
  user runs `hc server restart --fresh` from a terminal outside herdr-app, whose shell has the variable. It affects
  every terminal, so it is the user's decision. Running programs keep their old environment: close the role
  and launch it again.
- **`launch` was cut by the tool's time limit.** It can wait about 60 s for the role to be ready, 60 s for hc
  to accept the text and 30 s for the turn to start. Follow [Launching](herdr.md#launching). If
  `squad close` refuses because no address was recorded, ask the user before running `hc kill <id>` and
  `hc rm <id>` on the ID that `squad status` shows. That happens when `launch` was killed between starting
  the terminal and recording it: until then the terminal keeps the name.
- **`launch` says the terminal is not the program it asked for.** It sent nothing, and closed the
  terminal unless the message says otherwise. Look for an hc template that replaces the command.
- **`hc run` failed.** The role may be running all the same: check `hc ls --all` before launching again.

## Rules for maintainers

- **Never pass `--keep`, or run `hc keep` on a role.** hc would restart a lost terminal with a resume command
  from the program itself, and nothing shows that it keeps the [sandbox](sandbox.md#read-only-sandbox) settings.
- **Start claude by its absolute path.** With a user template named `claude`
  (`~/.config/herdr-core/templates/claude.md`), both `hc run claude ...` and `hc run -- claude ...` start the
  template and drop every argument, the sandbox included. `squad` also compares the template and arguments
  of the new terminal before it sends anything.
- **Never use `hc send --force`,** which types into a permission dialog, and never stop or restart the user's
  core. For tests, use a separate `HC_SESSION` and scratch XDG folders.
- **Most `hc` commands start a stopped core.** `scripts/check-setup.sh` runs only `hc --version`.

## Open live checks

On **Linux** and on **WSL2** (with `hc` installed inside the distro), open a herdr-app terminal in a checkout
of this repository and run:

```sh
bash scripts/check-setup.sh
squad=$PWD/methodology/skad-squad/skills/skad-squad/scripts/squad
"$squad" status; echo "exit $?"      # 0
make skad-squad-sandbox-live         # paid (Haiku, at most $0.30): hc_socket, hc_ls and dev_tty must PASS

brief=$HOME/.local/share/skad-squad/interactive/hc-live/check/reviewer-brief.md
"$squad" brief --base origin/main reviewer "$PWD" "$brief"
```

Fill in the brief: the role must try to create a file in the worktree, run `hc ls` and run `hc send` to the
coordinator's terminal, and report each result. All three must fail. Then:

```sh
squad=$PWD/methodology/skad-squad/skills/skad-squad/scripts/squad
brief=$HOME/.local/share/skad-squad/interactive/hc-live/check/reviewer-brief.md
"$squad" launch --model haiku --effort low reviewer hc-live-reviewer "$PWD" "$brief"
"$squad" status
"$squad" collect hc-live-reviewer
"$squad" prompt --wait hc-live-reviewer "Reply with only: SECOND TURN"
"$squad" read hc-live-reviewer
"$squad" close hc-live-reviewer
"$squad" status                      # the role is gone
```

Then ask a coordinator in that terminal for a small N1 change in a disposable repository, and check that the
implementer's `hc send` report arrives.

Not checked on any platform:

- The herdr-app window: a coordinator working in it, and its roles showing there.
- A real `error` status.
- A message that reaches the coordinator while `squad` itself is waiting, and a live launch in which hc first
  refuses the text because the screen has not settled. Both are covered only by the fake `hc` in the tests.
- What `--keep` restarts: one try with SIGHUP showed no recovery in 7 s, which proves nothing.
- That `--no-notify` stops hc's own notes to the coordinator.
