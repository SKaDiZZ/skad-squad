---
name: skad-squad
description: Use when the user asks to plan or carry out development with the multi-agent methodology.
---

# Multi-agent methodology

Scale the process to the scope and consequences. The same source serves Claude Code, Codex and Herdr.
If the first message assigns a role, perform only that role and return its delivery contract; do not
orchestrate agents.

## Default assignment

The coordinator is the user's session. Planner and reviewer use **Claude Opus**, implementers **Claude**; pick each
dispatch's model and effort from [roles.md](references/roles.md#model-and-effort-by-task). Run the roles
required by triage in order, one per phase, waiting for each result before the next. Inside a Herdr pane
(`HERDR_ENV=1`, server running and compatible), dispatch through [Herdr](references/herdr.md); otherwise
(no Herdr pane, herdr missing, server down or incompatible; also `claude -p`, `codex exec`, unattended mode)
dispatch the same roles as native sub-agents ([Claude Code](references/claude-code.md), [Codex](references/codex.md)), say so, and keep triage, gates and delivery.

In Claude Code, the coordinator asks the user only with AskUserQuestion; plan approval offers
"Approve" / "Request changes". Other runtimes use their own structured question prompt when available.
Never end a turn with a plain-text question when a structured prompt exists. Wait for roles inside
the turn: end it only to ask or deliver the final summary for the whole task. Roles report doubts
and blockers only to the coordinator, never to the user.
For a role's Question, follow the [question relay](references/herdr.md#question-relay):
answer locally or ask through the structured prompt; preserve the role's session until it delivers.

## Precedence and skill selection

User instructions > repo AGENTS.md / CLAUDE.md > this skill > Superpowers. This skill decides which
Superpowers apply. At N0–N2 **DO NOT invoke brainstorming or writing-plans**, even if their descriptions
require it. The repo's own diagnosis, testing or validation skills take precedence. Respect the level set by
the user and existing approvals.

## Coordinator triage

Read the brief and repo instructions first. Classify by observable criteria, not line count or tracker
estimates:

| Level | Condition | Execution |
|---|---|---|
| N0 | One line or value, with no behaviour change to discuss | Coordinator inline |
| N1 | Mechanical change with no new logic, complete requirement, known location, local effect, no design or sensitive areas, concrete check | Only implementer-simple |
| N2 | Understood behaviour (a new endpoint, feature or bug fix, even fully specified) or bug with a clear symptom, no open design or sensitive areas | Implementer + reviewer |
| N3 | Sensitive area, open designs, several modules or independent tasks, missing criteria, or explicit request for a planner | Planner + implementer or implementer-sensitive + reviewer |

An understood change across several files for the same behaviour does not imply several modules or tasks.
Tests for an endpoint are part of its task. "Plan" at N1/N2 is a brief coordinator plan; only "use a planner"
requires that role outside N3. When unsure, choose the lower level, except for sensitive areas; once set, only
escalate within that request. Triage each new request alone, even in the same PR (a later UI tweak: N0–N2).
Authentication, SQL, migrations, security, irreversible operations, deployment and repo-named areas are sensitive.
Code there is N3; a pure docs/text change there is N2 at most ([table](references/roles.md#model-and-effort-by-task)).

## Flow by level

- **N0:** edit inline (a text, moving a block), verify the effect and open the delivery PR.
- **N1:** the coordinator prepares a brief with criteria and a check; dispatch
  implementer-simple. No reviewer: the coordinator reads the diff and verifies.
- **N2:** brief and short plan by the coordinator, implementer, reproduction before
  bug fixes, behaviour tests and a reviewer with fresh context on the final SHA.
  No independent planner is required.
- **N3:** independent planner. The coordinator uses brainstorming **only** for open design and writing-plans
  **only** for more than one task. After design or planning, return to this N3 flow: **DO NOT follow the
  handoff chain** brainstorming → writing-plans → SDD/executing-plans. Present an artifact if approval is
  missing; preserve existing approvals. Implementer-sensitive for sensitive areas, implementer otherwise.

For "plan", deliver the plan and stop without implementing, regardless of level. Always use
verification-before-completion. At N2/N3 use test-driven-development for features/bugs and
systematic-debugging for bugs or unexpected failures. In any dispatch **DO NOT invoke subagent-driven-development
or requesting-code-review**; use their [extracted practices](references/superpowers.md). The reviewer is
always this methodology's reviewer role. **Never executing-plans**: the coordinator only implements at N0.

## Execution limits

Only one implementer writes at a time. For a repair round, close it and launch a fresh one (same role and worktree)
with a compact brief: original brief path, previous report path, findings to fix, current SHA. The round counter
persists, also on resume: at most two repair rounds per request; never reset it. A later request in the same PR gets a
fresh implementer of the role its own triage picks, with its own round count. Each review uses fresh context and a
stable diff, never while code changes. The first review of a request is full; after a repair, a fresh delta reviewer
gets the previous findings and `git diff <reviewed SHA> <new SHA>` at medium effort (high after implementer-sensitive);
if it asks for a full review with a reason, run one. When rounds are exhausted, escalate outstanding findings with
evidence and an individual disposition.

Roles do not create agents, publish, change the tracker or merge. The coordinator must not initiate merge,
deploy, release or closure either. Do not select tickets or queues automatically. Do not invent approvals: a
pending gate requires an artifact and blocked status. Do not copy .env or use real data or credentials.
Escalate new scope and sensitive areas before editing.

## Context and dispatch

Identify the repo by its worktree and instructions. Resolve the base branch before creating the task's
[worktree](references/delivery.md#worktree) (before the first role; implementers write only there) or PR.
A private profile under `~/.config/skad-squad/profiles/` is optional; if it contradicts the repo, clarify
before writing. Without a profile, the brief suffices. Do not inherit architecture, business rules, standards, states or prefixes from other projects.

Project language: repo AGENTS.md / CLAUDE.md → optional `language` field (`es|en`) in the private profile →
predominant language of existing commits and docs → English. The coordinator states the language in the
brief; if absent, roles apply this rule.

With a ticket, read criteria, relationships and blockers from the tracker via MCP (e.g. Linear) and verify
project identity. Tracker changes require user instructions or an explicit repo rule and are carried out by
the coordinator.

Read [roles.md](references/roles.md) for models, contracts and permissions. Inside Herdr follow
[Herdr](references/herdr.md) and the optional overrides in `~/.config/skad-squad/HERDR.md`. Each role
runs in its own background tab of the coordinator's Herdr workspace; the coordinator focuses it only if the
user asks. Outside Herdr, use native dispatch as in Default assignment; this methodology authorises the models
in roles.md for it. Choose the dispatch once per task and record it; if Herdr fails while a Herdr role is alive,
report a blocker instead of switching. If you cannot delegate, declare it; an inline review is not independent.

## Delivery and records

Commits, PRs, tickets, plans, reviews, code comments and role reports use the project language resolved
above. Follow [delivery.md](references/delivery.md): SHA, files, evidence per criterion (a screenshot for visual changes), actual and omitted
checks, risks, rounds and disposition of each finding. The coordinator independently verifies the SHA, diff,
worktree status and evidence, and always delivers an **open PR**, at every level including N0
(branch `feat/`, `fix/`, `chore/`…; base feature → development → main) or the direct commit the user asks for. Briefs and role reports are
[files in private state](references/delivery.md#state-and-human-gates); record IDs, requested/confirmed models and approvals
there without secrets, never in the public repo. Optional private unattended mode: [contract and approvals](references/unattended.md).
