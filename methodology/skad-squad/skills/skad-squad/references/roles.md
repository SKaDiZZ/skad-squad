# Roles and contracts

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).

Models are dispatch preferences, not promises of cost or quality.
Check the runtime catalogue and schema; record the requested and confirmed model
separately. If a required capability is missing, report a blocker.
Do not change global configuration to force it.

| Role | Native Claude | Native Codex (effort) | Herdr (CLI, model) |
|---|---|---|---|
| planner | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk, sandboxed |
| implementer-simple | opus, medium | gpt-6-luna, medium | Claude opus, medium |
| implementer | opus, high | gpt-6.1-sol, high | Claude opus, high |
| implementer-sensitive | opus, high | gpt-6.1-sol, high | Claude opus, high |
| reviewer | opus, high | gpt-6.1-sol, high | Claude opus, high, dontAsk, sandboxed |

These are the template and frontmatter defaults; the coordinator picks each dispatch's
model and effort from [Model and effort by task](#model-and-effort-by-task).

## Model and effort by task

Spend in proportion to the consequence of the change. Pick each dispatch's role, model and
effort from this table:

| Situation | Role, model/effort |
|---|---|
| Docs/text-only change, even in a sensitive area | N2 at most: implementer sonnet/high (or implementer-simple opus/medium at N1); reviewer opus/medium |
| N2 behaviour change | implementer opus/medium; reviewer opus/high |
| N3, not sensitive | planner opus/medium if design approved, else high; implementer opus/high; reviewer opus/high |
| N3, sensitive code | planner opus/high; implementer-sensitive opus/high; reviewer opus/high |

Sensitive areas still escalate code changes; only pure docs/text drops a level.

Per runtime: Herdr `squad launch --level` (claude templates only; add `--effort medium` for a planner
with an approved design), native Claude Agent `model` and `effort`, and native Codex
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

No role creates agents, publishes, changes the tracker or merges. One writer at a time, repair rounds
and delta reviews: [execution limits](../SKILL.md#execution-limits). Planner and reviewers are retired
after their reports are recorded.
Triage is already complete: no worker invokes process skills that dispatch
agents or ask the user questions; return doubts and blockers in the final report.

## Sensitive areas and permissions

Read AGENTS.md / CLAUDE.md for domain areas. Authentication, SQL, migrations,
security, critical architecture, irreversible changes and deployment require
escalation. If implementer-simple finds them, it stops writing and returns the assignment.

Native Claude planner and reviewer are not sandboxed: they deny editing tools, but their
Bash and MCP rest on the read-only contract, because native sub-agents share the
coordinator's process and sandbox settings and agent frontmatter cannot carry a sandbox.
Herdr is the enforced path ([read-only sandbox](sandbox.md#read-only-sandbox)).
The contract allows one write outside the worktree for every role: its report
file in private state, written with Bash when editing tools are disabled.
Native Codex sub-agents inherit the parent's sandbox and approval settings, which an agent
file cannot replace; the TOML is an instruction source, not a permission guarantee.

In Herdr, implementers run without permission prompts; this does not expand scope or authorise new
actions. Roles load no MCP servers and never use the tracker, so copy the criteria into the brief.
Exact flags: [template flags](sandbox.md#herdr-template-flags).
The first bypass launch on a machine may show Claude Code's one-time confirmation
dialog (`agent_not_ready`); ask the user before accepting it.

## Temp files

Sandboxed roles can write the temp folder (`TMPDIR`) and swap files there for links, so treat it as
untrusted at all times ([why](sandbox.md#read-only-sandbox)). Keep briefs, records and reports out of it
and never run scripts from it. Write there only by creating a new file exclusively, directly in `TMPDIR`,
and filling it in that same step: `f=$(mktemp -u "${TMPDIR:-/tmp}/ss.XXXXXX") && (set -C; cmd >"$f")`.
Never use the Write or Edit tools, a fixed name or a subfolder, and never write to the file again by
name. Same for `/tmp/claude`, `~/.claude/debug` and `~/.npm/_logs`.
