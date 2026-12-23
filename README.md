# Skad Squad

A multi-agent development methodology for Claude Code, with roles that run in
background tabs of the [Herdr](https://herdr.dev) terminal workspace manager.

Your Claude Code session is the coordinator. It triages each request into a level
(N0–N3), then dispatches only the roles that level needs, one at a time:

| Role | Model | Job |
|---|---|---|
| planner | Claude Opus | Read-only (sandboxed Bash in Herdr): current behaviour, criteria, plan |
| implementer-simple | Claude Opus, medium effort | Mechanical, low-risk changes |
| implementer | Claude Opus, high effort | Normal features and bug fixes |
| implementer-sensitive | Claude Opus, high effort | Auth, data, migrations, security, deployment |
| reviewer | Claude Opus | Read-only (sandboxed Bash in Herdr), fresh-context review of the final diff |

Only one implementer writes code; reviews always run in fresh context; nothing merges,
deploys or touches your tracker without you.

## Quick start

Requirements: Linux or WSL2 (with bubblewrap and socat) or macOS, Git, Python 3.9+, `jq`, [Claude Code](https://code.claude.com/docs/en/setup),
the [Superpowers](https://github.com/obra/superpowers#installation) plugin and
[Herdr](https://herdr.dev) 0.8+ (or herdr-app, [as a preview](#herdr-app-preview)).

```sh
git clone https://github.com/SKaDiZZ/skad-squad ~/skad-squad
bash ~/skad-squad/methodology/skad-squad/install.sh         # dry run: shows the links it will create
bash ~/skad-squad/methodology/skad-squad/install.sh --yes   # apply (backs up anything it replaces)
bash ~/skad-squad/scripts/check-setup.sh                    # verify
```

Optionally add this line to `~/.claude/CLAUDE.md` so the methodology routes before Superpowers:

```
For development work use the skad-squad skill, unless the first message assigns a role; its triage decides which Superpowers skills apply.
```

Then run `herdr`, open a pane in your project, start `claude` and ask, for example:

> Use the Skad Squad methodology to fix the typo in README.md, level N1.

Roles appear as background tabs named `<task>-<role>` in the same Herdr workspace.
Implementers report back to your coordinator pane; sandboxed planners and reviewers send
nothing and write only their report file, which the coordinator collects with `squad wait`
and `squad read`. Outside Herdr and herdr-app (or when their server is down) the
coordinator says so and dispatches the same roles as
[native Claude Code sub-agents](methodology/skad-squad/skills/skad-squad/references/claude-code.md).
Full details: [methodology README](methodology/skad-squad/),
[Herdr protocol](methodology/skad-squad/skills/skad-squad/references/herdr.md) and
[INSTALL.md](INSTALL.md). To remove everything: `install.sh --uninstall --yes`.

### herdr-app (preview)

Roles can also run in the Herdr desktop app, through its `hc` command: start `claude` in a herdr-app
terminal instead of a Herdr pane and ask in the same way. This is a preview, checked live on macOS only
(hc 0.1.23); Linux and WSL2 still need live checks, so use Herdr there. Differences, problems and the open
checks: [hc.md](methodology/skad-squad/skills/skad-squad/references/hc.md).

## What's different from upstream

This is a fork of [robertodf99/fde-toolkit](https://github.com/robertodf99/fde-toolkit)
(where the methodology is called Agent Workflow):

- **Herdr TUI first.** Dispatch uses the `herdr` 0.8/0.9 CLI (`tab create`, `agent start`,
  `agent prompt`, `agent wait`, `agent read`). Upstream uses `hc` and herdr-app, which this fork
  offers only [as a preview](#herdr-app-preview), through the same `squad` helper.
- **Claude-only roles.** Implementers run Claude Code instead of Codex; Codex-native
  dispatch files are kept but optional.
- **Renamed** to Skad Squad (skill `skad-squad`, config in `~/.config/skad-squad`).
- **Hook Me Up removed**; this fork is methodology-only.

## License

[MIT](LICENSE). Original work © 2026 Roberto Delgado; modifications by SKaDiZZ.
