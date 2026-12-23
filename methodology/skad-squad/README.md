# Skad Squad

Skad Squad is a common way of working with agents in Claude Code and Codex,
orchestrated through Herdr and proposed as a shared standard.
It is a methodology, not a tool. The shared source is the
[`skad-squad` skill](skills/skad-squad/SKILL.md), written in English;
the five roles keep the same body in all three formats.

## How it works

Your session is the coordinator: it triages the request, then dispatches only the
roles that level needs, one at a time, waiting for each result. Inside a Herdr pane
roles run as background Herdr tabs and, as a preview, in herdr-app as its terminals;
outside both, or when that app's server is down, the coordinator says so and
dispatches the same roles as native sub-agents
([Claude Code](skills/skad-squad/references/claude-code.md)), with the same triage,
gates and delivery. Models shown are the Herdr defaults; native dispatch uses the
ones in [roles.md](skills/skad-squad/references/roles.md).

```mermaid
flowchart TD
    U(["You: request or ticket"]) --> C["<b>Coordinator</b> · your session<br/>reads the brief and repo rules, triages"]

    C -->|"N3 · sensitive, open design<br/>or several tasks"| P["<b>planner</b><br/>Claude Opus · read-only"]
    P --> A{"You approve<br/>the plan"}
    A --> I
    C -->|"N1 · N2"| I["<b>Implementer</b> · Claude<br/>simple: opus, medium<br/>standard: opus, high<br/>sensitive: opus, high"]

    I -->|"N2 · N3"| R["<b>reviewer</b><br/>Claude Opus · fresh context, read-only"]
    R -.->|"findings · fresh implementer per round,<br/>max 2 repair rounds"| I
    R -.->|"still open after 2 rounds"| E(["Escalated to you"])

    C -->|"N0 · one line or value,<br/>edited inline"| V
    I -->|"N1 · no reviewer"| V
    R -->|"approved"| V["<b>Coordinator</b> verifies<br/>SHA, diff and evidence"]
    V --> PR(["Open PR · you merge"])

    classDef you fill:#fef3c7,stroke:#b45309,color:#1f2937
    classDef coord fill:#e0e7ff,stroke:#4338ca,color:#1f2937
    classDef claude fill:#fde2d4,stroke:#c2410c,color:#1f2937
    class U,A,E,PR you
    class C,V coord
    class P,I,R claude
```

Amber: you · indigo: coordinator · orange: Claude roles.
Triage picks the implementer: simple for N1, standard for N2–N3, sensitive for N3
work in sensitive areas (auth, data, migrations, security, deployment).
Only one implementer writes; roles never publish, merge or change the tracker.

| Level | Flow |
|---|---|
| N0 | Coordinator inline |
| N1 | Implementer-simple; the coordinator reviews and verifies |
| N2 | Implementer and independent reviewer |
| N3 | Planner, implementer or implementer-sensitive and reviewer |

N0–N2 do not invoke brainstorming or writing-plans. N3 activates them only
for open design or more than one task, respectively. Superpowers must be
installed for the selected practices; this package does not vendor or copy it.
The agent installs it as described in [INSTALL.md, step 2](../../INSTALL.md).

## Quick start

Follow [INSTALL.md](../../INSTALL.md) to set up the methodology, tools, dependencies,
permissions and precedence from a terminal, and check the environment with one command.
Then, in any project, ask “use the Skad Squad methodology” or invoke
`$skad-squad`. Installation and restoration details follow below.

## Local installation

Requires Bash and Python 3.9+, available on macOS/Linux. For Herdr, the `herdr`
terminal workspace manager 0.8.x or 0.9.x; Claude Code/Codex must support the models and flags
listed in [roles.md](skills/skad-squad/references/roles.md). Herdr planner and reviewer
run Bash in Claude Code's [read-only sandbox](skills/skad-squad/references/sandbox.md#read-only-sandbox),
which needs bubblewrap and socat on Linux ([INSTALL.md, step 1](../../INSTALL.md)).
From a stable checkout, run:

```sh
bash methodology/skad-squad/install.sh                 # dry-run
bash methodology/skad-squad/install.sh --yes           # apply
bash methodology/skad-squad/install.sh --only codex    # preview Codex only
bash methodology/skad-squad/install.sh --yes --only herdr
bash methodology/skad-squad/install.sh --uninstall  # dry-run
bash methodology/skad-squad/install.sh --yes --uninstall
```

`--only claude|codex|herdr` limits installation and removal. Without `--yes` it creates
or changes no files. With `--yes` it creates these symlinks:

- Claude: `~/.claude/skills/skad-squad` and five `~/.claude/agents/*.md`.
- Codex: `~/.codex/skills/skad-squad` and five TOMLs in
  `~/.config/skad-squad/.codex/agents/` (does not change global config).
- Herdr: five `~/.config/skad-squad/templates/ss-*.md`.

Originals stay in `~/.local/share/skad-squad/backups/`; the main manifest
is at `~/.local/share/skad-squad/install-manifest.json`.
Repeating installation is idempotent; removal restores originals.
Legacy role backups are kept, not restored; the installer reports their paths.
Destinations no longer owned by the installer are preserved and reported. If a backup
is missing, it warns and removes the owned link; unresolved records are kept. Known
limitation: a kept record, such as an old `aw-*` template destination, is reported
again on every run (with `MIGRATE` and a warning) until you move the foreign file away
or put the missing backup back at the reported path and run the installer again.
It never follows or deletes foreign links; on failure, it preserves originals and backups.

Keep the checkout path: deleting a worktree breaks the links. The installer
warns about worktree sources. Do not run two installations at once.

## Private state and dispatch

Profiles, runners and overrides stay outside the repository in
`~/.config/skad-squad`; reports and state in `~/.local/share/skad-squad`.
An explicit assignment needs no profile or tracker. A tracker is
queried through MCP (e.g. Linear). Personal pointers in AGENTS.md / CLAUDE.md
are maintained separately.

The optional private profile field `language: es` or `language: en` sets the
language of deliverables (commits, PRs, tickets, plans, reviews, code comments
and role reports). Precedence: repo AGENTS.md / CLAUDE.md → profile `language`
→ predominant language of existing commits and docs → English. The coordinator
states it in the brief; roles apply this rule if absent. The methodology's
language does not override this decision. Existing `language` fields need no changes.
Earlier installs linked the Herdr templates as
`~/.config/herdr-core/templates/aw-<role>.md`; the installer migrates the links it
owns to `~/.config/skad-squad/templates/ss-<role>.md` (`MIGRATE` lines in the
dry-run), restores any original it had backed up and preserves other files.
Update private HERDR.md, profiles and runners (`WORKFLOW*.md`) that name old roles
or templates: `aw-<role>` → `ss-<role>`, `~/.config/herdr-core/templates` →
`~/.config/skad-squad/templates`, `planificador` → `planner`, `implementador-simple` →
`implementer-simple`, `implementador` → `implementer`, `implementador-delicado` →
`implementer-sensitive`, `revisor` → `reviewer`. Apply these renames to template
names too. For TOML names/files, use `implementador_simple` → `implementer_simple`
and `implementador_delicado` → `implementer_sensitive`.

## Validation

```sh
bash methodology/skad-squad/tests/check-roles.sh
bash methodology/skad-squad/tests/test-install.sh
bash methodology/skad-squad/tests/test-squad.sh
bash methodology/skad-squad/tests/test-check-setup.sh
bash methodology/skad-squad/tests/test-triage-evals.sh
SKAD_SQUAD_LIVE_SANDBOX=1 bash methodology/skad-squad/tests/test-sandbox-live.sh  # opt-in, see below
```

Installer tests use only a temporary HOME. The `squad` helper test runs the
[Herdr dispatch helper](skills/skad-squad/scripts/squad) against a fake `herdr` that
records every call, from bash and zsh; it never talks to a real Herdr. Its parts run at the
same time; `test-squad.sh verify` runs one alone, and an unknown name lists them. The setup
checker test runs `scripts/check-setup.sh` with stub tools in a fake HOME (Codex is
optional: ⚠, never ✗). The role check
verifies parity, Herdr models and flags, and generic privacy in this package
(including the [unattended contract](skills/skad-squad/references/unattended.md))
and in the root AGENTS.md / CLAUDE.md, INSTALL.md and setup checker. If
`~/.config/skad-squad/private-terms.txt` exists, it adds its terms (one string per
line, comments with `#`) to the local scan without printing them. It does not create that file.
The triage eval test checks, offline, the cases file and that the
[triage cases](tests/triage-cases.md) table is generated from it, the grader on
canned `claude` streams, and the runner against a fake `claude` in a fake HOME.

`make eval` (or `make eval CASES="n0-typo n2-endpoint"`) runs each triage case live
through a headless `claude -p` in a temp copy of a small fixture repo holding this
checkout's skill, and fails a case on a wrong level, roles or required skill, or on a
forbidden skill stated or called. It needs a logged-in `claude` and an installed
Superpowers, and costs about $0.05–0.08 per case with the default Sonnet (about $0.5
per full run), capped per run by `SKAD_EVAL_BUDGET_USD` (0.50). There is no
wall-clock limit: Ctrl-C stops a hung run and removes its temp fixture. Other settings:
`SKAD_EVAL_MODEL`, `SKAD_EVAL_REPEAT`, `SKAD_EVAL_SUPERPOWERS_DIR` and
`SKAD_EVAL_OUT_DIR`; streams and `summary.tsv` are kept under
`~/.local/share/skad-squad/triage-evals/`. It loads only project settings (no user
skills, settings or CLAUDE.md), so it is repeatable but not identical to a real
coordinator session. It writes no memory, transcripts, skills or settings under
`~/.claude`; `claude` itself still updates its own state there (for example
`~/.claude.json` and its backups, plugin caches, and an empty `session-env/<session>`
folder per run). It checks stated triage, not
later actions, dispatches no roles, and is opt-in: not in `make test` or CI. Results
depend on the model; it was tested with claude 2.1.335.

The opt-in sandbox test (`make skad-squad-sandbox-live`) generates the planner's sandbox
settings with `squad launch` and a fake `herdr`, then runs a real, logged-in Claude Code with
Haiku (at most $0.30) to check from outside that writes to the worktree, the main checkout, a
sibling worktree (all three in the sandbox's writable temp folder, with a positive control, so only
denyWrite protects them), install state and the settings file, files or symlinks next to the
report, commits, network and a `dangerouslyDisableSandbox` retry are blocked while git reads, temp
files, this repo's `make test` (on Linux only: on macOS it checks the
[limits](skills/skad-squad/references/sandbox.md#read-only-sandbox) that stop it there) and a heredoc
overwriting the report work, that the work trees gain only Claude Code's own empty
`.claude/.cc-writes/`, and that Claude Code refuses to start without the sandbox. It never
changes `~/.claude` settings, prints SKIP without the opt-in, and is not part of `make test` or CI.
