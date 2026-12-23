# Native dispatch in Claude Code

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).

## When it applies

Native dispatch is the fallback when `squad status` ([path](herdr.md)) exits 3: the
coordinator is in neither a Herdr pane (`HERDR_ENV=1`) nor a herdr-app terminal
(`HC_TERMINAL_ID`), or that app's command or server does not answer. Its message gives the
reason. Only if it says both apps are present, do not fall back yet: ask the user which window
shows this session ([Before launching](herdr.md#before-launching)). Any exit code other than 0
and 3 (such as 1, the app's list command failed, or 127, `squad` is not installed) is a problem
to report, not a reason to switch dispatch.
Non-interactive runs (`claude -p`, unattended mode) are always native.
Below, Herdr includes herdr-app.
Choose the dispatch once, before the first role of a task, and record it in
private state. If Herdr fails while a Herdr role is still alive, report a blocker
instead of switching: a native implementer would be a second writer.

Before the first dispatch, tell the user:
"Herdr unavailable (<reason>): dispatching <role> as a native Claude Code sub-agent."
For planner and reviewer, add: "It is not sandboxed: its Bash is read-only by contract only."
Native sub-agents share the coordinator's process and sandbox settings, and agent frontmatter
cannot carry a sandbox, so the [read-only sandbox](sandbox.md#read-only-sandbox) applies only to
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
   `effort` from [Model and effort by task](roles.md#model-and-effort-by-task).
4. Repair rounds and delta reviews follow the [execution limits](../SKILL.md#execution-limits), each with
   a new Agent call. Use SendMessage only to answer a Question.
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
