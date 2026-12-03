# Native dispatch in Codex

Dispatch and precedence: [SKILL.md](../SKILL.md#default-assignment).
It applies under the same conditions as [Claude Code](claude-code.md#when-it-applies)
(outside a usable Herdr pane, or `codex exec` and unattended runs): choose it once per
task, record it in private state and tell the user. Explicitly read the TOML from
`codex/agents/` in this source (installed under `~/.config/skad-squad/.codex/agents/`).
Naming the role does not load it.

1. Check the spawn schema, catalogue and supported models/efforts.
2. Resolve the base and create the task's worktree with `git worktree add` before the
   first role ([Worktree](delivery.md#worktree)). Implementers write only there; planner
   and reviewer read the same absolute path. Do not copy .env.
3. Write a self-contained brief to the private state file
   ([conventions](delivery.md#state-and-human-gates)): role, absolute worktree,
   AGENTS.md, base, criteria, approved plan, limits and delivery format.
4. Read `developer_instructions`, `model` and `model_reasoning_effort` from the TOML. The
   message is the body followed by the assignment:

   ```text
   <developer_instructions>

   Role assignment: <role>. Read your full assignment in the brief file <brief> before anything else.
   Worktree: <worktree>
   Report path: <report>
   ```

5. Use `spawn_agent` with `fork_turns="none"`, `model` from roles.md and `reasoning_effort`
   from [Model and effort by task](roles.md#model-and-effort-by-task) (the TOML's
   `model_reasoning_effort` is the default); pass `xhigh` for the reviewer after
   implementer-sensitive. This methodology authorises those overrides. Do not assume support for
   `agent_type`. Sub-agents inherit the parent turn's sandbox and approval settings, which an agent
   file cannot replace, so read-only is a contract, not isolation.
6. Record the ID and effective model confirmation if available. The catalogue
   or request does not prove which model ran inference. Read the role's report file.
7. For each repair round (at most two), `spawn_agent` a fresh implementer with a compact brief:
   original brief path, previous report path, findings to fix and current SHA; use followup only
   to answer a Question. Always use a fresh reviewer with clean context, base and final SHA. After
   a repair, a delta reviewer at `reasoning_effort` `medium` (`high` after implementer-sensitive)
   gets the previous findings and `git diff <reviewed SHA> <new SHA>`; if it asks for a full
   review with a reason, run one.
8. Apply N0 inline and N1 without a reviewer; do not dispatch roles the level does not require.

Roles return each decision they cannot make as a
`Question: <decision> Options: 1) … 2) … Recommended: …` in their final report. Answer
from the brief and repo rules when possible; otherwise ask the user with the runtime's
structured prompt and the role's options, and send the answer with followup to the same
agent. A role that returned a Question has not delivered yet.

Do not edit global configuration. If a capability is missing, report a blocker.
Never replace independent review with the implementer's self-assessment.
