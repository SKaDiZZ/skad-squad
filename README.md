# FDE Toolkit

This repo intends to be an environment agnostic framework to improve the way of working with agents. For now it is just made of tools and methodologies but as the toolkit grows new entities might be defined. It follows a KISS principle, it sets the groundowork upon which anyone can add configurations that best suit their needs.

Setting up with an agent? Point it to [INSTALL.md](INSTALL.md).
Adding or changing modules? See [PLAYBOOK.md](PLAYBOOK.md).

## Methodologies

[Agent Workflow](methodology/agent-workflow/) is a common way of working with agents in
Claude Code and Codex, orchestrated through Herdr Core and proposed as a shared standard.
It is a way of working, not a tool.

## Tools

Tools are small, installable helpers that make the methodology's day-to-day work
more efficient.

- [Hook Me Up](tools/hook-me-up/): answer Claude Code and Codex CLI from native macOS
  notifications.

Each module's README links its usage guide video, where it has one.

## Why this toolkit

The kit's main goal, and its biggest benefit, is being environment-agnostic: it runs
in any TUI or desktop app, with no vendor lock-in for models or harness. Rather than
a plugin built for one set of tools, it defines a reusable interface for working with
agents: one methodology and one way to answer them, whatever you run them in.

- **Any TUI or desktop app.** Work from Terminal, iTerm2, Ghostty, VS Code, Cursor,
  Herdr or whatever hosts your agent session.
- **No harness lock-in.** The same `agent-workflow` skill and roles work with Claude Code
  and Codex, with Herdr Core for orchestration. Hook Me Up answers both CLIs.
- **No model lock-in.** Each role's model is a setting, not part of the method, so
  you can switch models without changing how you work.

## License

[MIT](LICENSE).
