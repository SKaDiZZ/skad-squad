# Roles and contracts

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).

Models are dispatch preferences, not promises of cost or quality.
Check the runtime catalogue and schema; record the requested and confirmed model
separately. If a required capability is missing, report a blocker.
Do not change global configuration to force it.

| Role | Native Claude | Native Codex (effort) | Herdr (CLI, model) |
|---|---|---|---|
| planner | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk |
| implementer-simple | sonnet, medium | gpt-6-luna, medium | Claude sonnet, medium |
| implementer | opus, high | gpt-6.1-sol, high | Claude opus, high |
| implementer-sensitive | opus, xhigh | gpt-6.1-sol, xhigh | Claude opus, xhigh |
| reviewer | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk |

Planner and reviewer use Opus in all Claude dispatches.
When the implementer was implementer-sensitive, the reviewer runs at xhigh (Herdr
`squad launch --effort xhigh`, native Claude `effort: "xhigh"`, Codex `reasoning_effort` `xhigh`);
otherwise at its default (high).
Public names use hyphens; Codex TOML files/names use
`implementer_simple` and `implementer_sensitive` for local compatibility.
All three formats keep the same body, checked by `tests/check-roles.sh`.

## Contracts

- Planner: inspection only; current behaviour, reproduction, assigned level
  N0–N3 and reasons, criteria, exclusions, steps, validation and blockers.
- Implementers: sole writer in the specified worktree; SHA, files, evidence per
  criterion, checks run/omitted and risks. The sensitive role includes invariants.
  Each finding received includes a disposition and evidence.
- Reviewer: fresh context; final SHA reviewed, verdict, findings with priority,
  file/line, consequence and reproduction or reasoning; unproven criteria and
  limitations. Only binding repo standards.

No role creates agents, publishes, changes the tracker or merges. The coordinator
keeps the implementer's session for later requests in the same PR, with at most
two repair rounds per request;
planner and reviewers are retired after their reports are recorded.
Triage is already complete: no worker invokes process skills that dispatch
agents or ask the user questions; return doubts and blockers in the final report.

## Sensitive areas and permissions

Read AGENTS.md / CLAUDE.md for domain areas. Authentication, SQL, migrations,
security, critical architecture, irreversible changes and deployment require
escalation. If implementer-simple discovers them, it stops writing and returns the
assignment to the coordinator; it does not decide a design independently.

Native Claude disables editing for planner/reviewer, but Bash and MCP remain
subject to the read-only contract; they do not provide technical isolation.
The contract allows one write outside the worktree for every role: its report
file in private state, written with Bash when editing tools are disabled.
Native Codex does not offer per-agent sandboxing in the API described here;
the TOML is an instruction source, not a permission guarantee. In Herdr, implementers
run Claude Code with `--dangerously-skip-permissions` so edits, tests and commits do
not stop at invisible approvals, and deny
`Agent,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`;
implementer-simple also denies `Skill` (here and in its native frontmatter) and follows
the [extracted practices](superpowers.md#extracted-practices) instead. This does not
expand scope or authorise new actions: the contract limits them to the assignment.
The first bypass launch on a machine may show Claude Code's one-time confirmation
dialog (`agent_not_ready`); ask the user before accepting it.

In Herdr, planner and reviewer use `--permission-mode dontAsk`, allow
`Bash,Read,Grep,Glob,WebFetch,WebSearch` and deny
`Edit,Write,NotebookEdit,Agent,Skill,AskUserQuestion,ExitPlanMode,Workflow,Artifact,SendMessage`.
Both commands end in ` --`; Herdr drops it because the brief is sent with `herdr agent prompt`.
They do not use plan mode. Bash remains unrestricted: read-only is a role contract,
not technical isolation.
Every Herdr role also starts with `--strict-mcp-config` and no `--mcp-config`, so it loads
no MCP servers or their instructions: roles never use the tracker, and the coordinator
copies the criteria into the brief.
Native Claude agents retain their frontmatter and their own limits.
