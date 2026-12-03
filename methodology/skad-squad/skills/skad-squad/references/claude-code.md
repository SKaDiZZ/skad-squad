# Native dispatch in Claude Code

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).

## When it applies

Native dispatch is the fallback whenever Herdr dispatch is not possible: the
coordinator is not in a Herdr pane (`HERDR_ENV` is not `1`), `herdr` is missing,
or `herdr status server --json` does not report the server running and
compatible. Non-interactive runs (`claude -p`, unattended mode) are always native.
Choose the dispatch once, before the first role of a task, and record it in
private state. If Herdr fails while a Herdr role is still alive, report a blocker
instead of switching: a native implementer would be a second writer.

Before the first dispatch, tell the user:
"Herdr unavailable (<reason>): dispatching <role> as a native Claude Code sub-agent."
For planner and reviewer, add: "It is not sandboxed: its Bash is read-only by contract only."
Native sub-agents share the coordinator's process and sandbox settings, and agent frontmatter
cannot carry a sandbox, so the [read-only sandbox](roles.md#read-only-sandbox) applies only to
Herdr dispatch.
Triage, gates, rounds and delivery stay the same as with Herdr.

## Dispatch

Check that the agents are available in `claude agents` and that the runtime
supports the requested model. The roles are the files installed under
`~/.claude/agents/`; use the filename (the role name) as `subagent_type`.

1. Resolve the base and create the task's worktree with `git worktree add` before the
   first role ([Worktree](delivery.md#worktree)); give every role its absolute path.
   Implementers write only there; planner and reviewer read it. Use it instead of
   EnterWorktree or a per-agent temporary worktree, so the coordinator stays where it is
   and all roles share one tree. Do not copy .env or inherit data from another environment.
2. Write a self-contained brief to the private state file
   ([conventions](delivery.md#state-and-human-gates)): role, absolute path, applicable
   instructions, scope, base, criteria, approved plan, validation, limits and delivery.
   The agent file already holds the role body, so the prompt is only the assignment:

   ```text
   Role assignment: <role>. Read your full assignment in the brief file <brief> before anything else.
   Worktree: <worktree>
   Report path: <report>
   ```

   Without a coordinator ID, the role writes the report file and returns only its path and
   a short summary in its final response; read the file, not the response, for the report.
3. For planner/reviewer, make a fresh Agent call with the role's `subagent_type`.
   Do not fork or use an earlier session. Every role's call passes an explicit `model` and
   `effort` from [Model and effort by task](roles.md#model-and-effort-by-task)
   (`effort: "xhigh"` for the reviewer after implementer-sensitive).
4. For each repair round (at most two), make a new Agent call for a fresh implementer with a
   compact brief: original brief path, previous report path, findings to fix and current SHA.
   Use SendMessage only to answer a Question. After a repair, a fresh delta reviewer gets the
   previous findings and `git diff <reviewed SHA> <new SHA>` at `effort: "medium"` (`"high"`
   after implementer-sensitive); if it asks for a full review with a reason, run one.
5. At N1 the coordinator reads the diff and verifies, without a reviewer. N0 is inline.
6. Archive reports and requested/confirmed models in private state.

If Agent or the model is unavailable, declare the limitation and do not present
an inline reading as independent review. Present a human gate with a reviewable
artifact only if approval is missing; preserve all existing approvals.

## Questions

Native roles cannot message the coordinator mid-turn, so they return each decision
they cannot make as `Question: <decision> Options: 1) … 2) … Recommended: …` in their
final report, as their role body instructs. Answer
from the brief and repo rules when possible; otherwise ask the user with
AskUserQuestion and the role's options. Send the answer with SendMessage to the
same agent ID. A role that returned a Question has not delivered yet.
