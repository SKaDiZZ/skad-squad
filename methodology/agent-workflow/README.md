# agent-workflow

Multi-agent methodology in English for Claude Code, Codex and Herdr Core.
The shared source is [SKILL.md](skills/agent-workflow/SKILL.md); the five roles
keep the same body in all three formats.

## How it works

Your session is the coordinator: it triages the request, then dispatches only the
roles that level needs, one at a time, waiting for each result. Models shown are the
Herdr defaults; native dispatch uses the ones in [roles.md](skills/agent-workflow/references/roles.md).

```mermaid
flowchart TD
    U(["You: request or ticket"]) --> C["<b>Coordinator</b> · your session<br/>reads the brief and repo rules, triages"]

    C -->|"N3 · sensitive, open design<br/>or several tasks"| P["<b>planner</b><br/>Claude Opus · read-only"]
    P --> A{"You approve<br/>the plan"}
    A --> I
    C -->|"N1 · N2"| I["<b>Implementer</b> · Codex<br/>simple: gpt-6-luna, high<br/>standard: gpt-6.1-sol, high<br/>sensitive: gpt-6.1-sol, xhigh"]

    I -->|"N2 · N3"| R["<b>reviewer</b><br/>Claude Opus · fresh context, read-only"]
    R -.->|"findings · same implementer,<br/>max 2 repair rounds"| I
    R -.->|"still open after 2 rounds"| E(["Escalated to you"])

    C -->|"N0 · one line or value,<br/>edited inline"| V
    I -->|"N1 · no reviewer"| V
    R -->|"approved"| V["<b>Coordinator</b> verifies<br/>SHA, diff and evidence"]
    V --> PR(["Open PR · you merge"])

    classDef you fill:#fef3c7,stroke:#b45309,color:#1f2937
    classDef coord fill:#e0e7ff,stroke:#4338ca,color:#1f2937
    classDef claude fill:#fde2d4,stroke:#c2410c,color:#1f2937
    classDef codex fill:#d1fae5,stroke:#047857,color:#1f2937
    class U,A,E,PR you
    class C,V coord
    class P,R claude
    class I codex
```

Amber: you · indigo: coordinator · orange: Claude roles · green: Codex roles.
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
The agent installs it as described in [INSTALL.md, step 2](../../INSTALL.md#2-clone-or-update).

## Quick start

Follow [INSTALL.md](../../INSTALL.md) to prepare tools, dependencies,
permissions and precedence from a terminal, and check the environment with one command.
Then, in any project, ask “use the agent-workflow methodology” or invoke
`$agent-workflow`. Installation and restoration details follow below.

## Local installation

Requires Bash and Python 3.9+, available on macOS/Linux. For Herdr, Core 0.1.22
(`hc`) and Desktop (`herdr-app`); Claude Code/Codex must support the models and flags
listed in [roles.md](skills/agent-workflow/references/roles.md).
From a stable checkout, run:

```sh
bash methodology/agent-workflow/install.sh                 # dry-run
bash methodology/agent-workflow/install.sh --yes           # apply
bash methodology/agent-workflow/install.sh --only codex    # preview Codex only
bash methodology/agent-workflow/install.sh --yes --only hc
bash methodology/agent-workflow/install.sh --uninstall  # dry-run
bash methodology/agent-workflow/install.sh --yes --uninstall
```

`--only claude|codex|hc` limits installation and removal. Without `--yes` it creates
or changes no files. With `--yes` it creates these symlinks:

- Claude: `~/.claude/skills/agent-workflow` and five `~/.claude/agents/*.md`.
- Codex: `~/.codex/skills/agent-workflow` and five TOMLs in
  `~/.config/agent-workflow/.codex/agents/` (does not change global config).
- Herdr: five `~/.config/herdr-core/templates/aw-*.md`.

Originals stay in `~/.local/share/agent-workflow/backups/`; the main manifest
is at `~/.local/share/agent-workflow/install-manifest.json`.
Repeating installation is idempotent; removal restores originals.
Legacy role backups are kept, not restored; the installer reports their paths.
Destinations no longer owned by the installer are preserved and reported. If a backup
is missing, it warns and removes the owned link; unresolved records are kept.
It never follows or deletes foreign links; on failure, it preserves originals and backups.

Keep the checkout path: deleting a worktree breaks the links. The installer
warns about worktree sources and an active plugin in Claude settings.
Use a single way to load the skill in Claude to avoid duplicates.
Do not run two installations at once.

## Claude Code plugin

From the `fde-toolkit` marketplace, install `agent-workflow@fde-toolkit`.
With the marketplace already added:

```text
/plugin install agent-workflow@fde-toolkit
```

The plugin exposes `skills/` and `agents/`; for Codex/Herdr use the local installer.
It does not automatically combine private profiles, pointers or global configuration.

## Private state and dispatch

Profiles, runners and overrides stay outside the repository in
`~/.config/agent-workflow`; reports and state in `~/.local/share/agent-workflow`.
An explicit assignment needs no profile or tracker. A tracker is
queried through MCP (e.g. Linear). Personal pointers in AGENTS.md / CLAUDE.md
are maintained separately.

The optional private profile field `language: es` or `language: en` sets the
language of deliverables (commits, PRs, tickets, plans, reviews, code comments
and role reports). Precedence: repo AGENTS.md / CLAUDE.md → profile `language`
→ predominant language of existing commits and docs → Spanish. The coordinator
states it in the brief; roles apply this rule if absent. The methodology's
language does not override this decision. Existing `language` fields need no changes.
Update private HERDR.md, profiles and runners (`WORKFLOW*.md`) that name old roles
or `aw-*` templates: `planificador` → `planner`, `implementador-simple` →
`implementer-simple`, `implementador` → `implementer`, `implementador-delicado` →
`implementer-sensitive`, `revisor` → `reviewer`. Apply these renames to template
names too. For TOML names/files, use `implementador_simple` → `implementer_simple`
and `implementador_delicado` → `implementer_sensitive`.

## Validation

```sh
bash methodology/agent-workflow/tests/check-roles.sh
bash methodology/agent-workflow/tests/test-install.sh
bash scripts/check-marketplace.sh
```

Installer tests use only a temporary HOME. The role check
verifies parity, Herdr models and flags, and generic privacy in this package
(including the [unattended contract](skills/agent-workflow/references/unattended.md))
and in the root AGENTS.md / CLAUDE.md, INSTALL.md and setup checker. If
`~/.config/agent-workflow/private-terms.txt` exists, it adds its terms (one string per
line, comments with `#`) to the local scan without printing them. It does not create that file.
The [triage test](tests/triage-cases.md) is a written walkthrough, not a trial
with independent agents or a live Herdr Desktop test.
