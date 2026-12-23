# FDE Toolkit playbook

Keep this public toolkit simple: each methodology owns what it needs, and the
root helps people discover, install and check those modules.
Start with [README.md](README.md), follow [INSTALL.md](INSTALL.md) for setup,
and read [AGENTS.md](AGENTS.md) before making changes.

## Repository layout

```text
methodology/<name>/               Methodology, skills, roles and tests
scripts/                          Small checks shared by the toolkit
.github/workflows/                Module CI workflows
README.md / INSTALL.md            Discovery / user setup
AGENTS.md / Makefile              Contributor instructions / task shortcuts
```

- `methodology/<name>/` defines a way of working and owns its practices, runtime
  adapters and validation. [Skad Squad](methodology/skad-squad/README.md)
  is the current example.
- Root [scripts](scripts/) cover shared concerns: local setup and guide videos. Keep
  module-specific scripts inside their module.
- The root [Makefile](Makefile) exposes shared checks; `make test` runs the
  methodology test suites at the same time, quietly (FAIL/SKIP lines and one summary per suite; `VERBOSE=1`
  prints everything) and `make eval` runs opt-in live checks (not in CI). Details stay
  in the module's own files.

## Add a module

- [ ] Create `methodology/<name>/` with only the files it needs.
- [ ] Write its README: purpose, requirements, usage, checks and removal if installed.
      Link to deeper docs rather than duplicating them or adding empty scaffolding.
- [ ] Optionally add a usage guide video so people can see in a minute whether the
      module is for them: spec in `<module>/docs/guides/usage.json`, rendered with
      [guide-video](scripts/guide-video/README.md). Never commit the recordings.
      Installation is for agents (INSTALL.md), so modules have no install video.
- [ ] Add its own tests and document how to run them; test installers in a fake HOME.
- [ ] Add an installer/uninstaller if needed, following the consent rules below.
- [ ] Add it to the root [README](README.md).
- [ ] Add its own CI workflow with path filters for the module and shared dependencies.
      See the [methodology CI](.github/workflows/methodology.yml).
- [ ] Add a root [Makefile](Makefile) shortcut if useful; prefix new targets with the
      module name to avoid collisions.
- [ ] Add an [INSTALL.md](INSTALL.md) step if users must install anything.

Methodologies: preview installation and restore originals on removal; keep private
profiles, overrides and run state outside the repository.

## Working as an FDE

- **Consent first.** Before installing software or changing user configuration,
  show the proposed diff or dry-run and ask for approval. Use `--yes` only after
  an explicit yes. Follow [INSTALL.md](INSTALL.md).
- **Preserve user files.** Back up originals, write configuration atomically,
  and reject a write if the file changed since it was read.
- **Keep public content generic.** No secrets, credentials, real customer data or
  customer names. Keep private profiles and reports outside this repository;
  follow the [delivery rules](methodology/skad-squad/skills/skad-squad/references/delivery.md).
- **Keep maintenance small.** Write short docs that link to the source of truth.
  Keep scripts focused, with shared checks at the root and tool scripts local.
- **Isolate each change.** Use a worktree per change, one writer and the independent
  review required by the [`skad-squad` skill](methodology/skad-squad/skills/skad-squad/SKILL.md).
  Follow its triage and role contracts instead of duplicating them here.
  Make small, focused commits and submit changes through PRs.
- **Verify before claiming success.** Reproduce bugs before fixing them, run real
  behavior checks, and report omitted checks. Types or a build alone do not prove
  behavior; see the methodology's [verification practices](methodology/skad-squad/skills/skad-squad/references/superpowers.md).

## Useful tools

External tools used to follow Skad Squad and work on this toolkit (setup in
[INSTALL.md](INSTALL.md)). The toolkit's own methodology and helpers are listed in
the [README](README.md).

| Tool | Use |
|---|---|
| [Claude Code](https://code.claude.com/docs/en/setup) | Work on repositories with an agent and skills. |
| [Codex CLI](https://developers.openai.com/codex/cli) | Run coding tasks and the methodology's implementation roles. |
| [Herdr Desktop + Core](https://herdr.dev/download/) | Dispatch roles into visible terminals and exchange task results. |
| [Superpowers](https://github.com/obra/superpowers#installation) | Supply the development practices selected by Skad Squad's triage. |
| [jq](https://jqlang.org/download/) | Inspect JSON output, including Herdr space discovery. |
| [gh](https://cli.github.com/) | Work with GitHub PRs. |

## Before handing off

Run the changed module's documented checks from the root; report results and
omissions.
