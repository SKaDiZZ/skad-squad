# FDE Toolkit

Tools for my daily work as a Forward Deployed Engineer.

Setting up with an agent? Point it to [INSTALL.md](INSTALL.md).
Adding or changing modules? See [PLAYBOOK.md](PLAYBOOK.md).

| Tool | What it does |
|---|---|
| [Hook Me Up](tools/hook-me-up/) | Answer Claude Code and Codex CLI from native macOS notifications. |
| [agent-workflow](methodology/agent-workflow/) | Multiagent development methodology for Claude Code, Codex and Herdr Core. |

Each module's README links its usage guide video, where it has one.

## Why this toolkit

The kit's main goal, and its biggest benefit, is being environment-agnostic: it runs
in any TUI or desktop app, with no vendor lock-in for models or harness. Rather than
a plugin built for one set of tools, it defines a reusable interface for working with
agents: one methodology and one way to answer them, whatever you run them in.

- **Any TUI or desktop app.** Work from Terminal, iTerm2, Ghostty, VS Code, Cursor,
  Herdr or whatever hosts your agent session.
- **No harness lock-in.** The same agent-workflow skill and roles run in Claude Code,
  Codex and Herdr Core, and Hook Me Up answers both Claude Code and Codex CLI.
- **No model lock-in.** Each role's model is a setting, not part of the method, so
  you can switch models without changing how you work.

## Install Hook Me Up

Requires macOS 14 or later and Claude Code or Codex CLI. Codex setup is opt-in
with `--codex`; see the [Codex CLI instructions](tools/hook-me-up/README.md#codex-cli).
The installer shows the settings diff
and asks before adding hooks.

```sh
curl -fsSL https://raw.githubusercontent.com/robertodf99/fde-toolkit/main/tools/hook-me-up/install.sh | bash
```

See [Hook Me Up](tools/hook-me-up/README.md) for configuration, uninstalling and
building from source. From a checkout, `make` builds Hook Me Up; tool targets can
also be run with `make -C tools/hook-me-up <target>`.

## License

[MIT](LICENSE).
