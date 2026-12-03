# Validation, delivery and private state

Use the authorised worktree and repo base. If one must be created, confirm the
base from the project's instructions, not another profile, and follow
[Worktree](#worktree). Avoid collisions with parallel work; only the implementer
writes. Do not copy .env, secrets, credentials or real data. Any scope expansion
goes back to the coordinator.

## Worktree

Before the first role of a task, the coordinator creates one git worktree for it
from the resolved base, unless the user or the assignment names an existing one:

```sh
git -C <repo> worktree add -b <type>/<short-description> <path> <base>
git -C <repo> worktree add <path> <branch>   # resume an existing branch
```

The default `<path>` is `<repo-parent>/<repo>-wt/<work>`, never `/tmp`, unless the
repo or the profile says otherwise. Implementers only ever run and write there;
`squad launch` refuses to start one in the main checkout. The planner and the
reviewer receive the same absolute path and only read it. Never copy .env into it.
Never remove the worktree or its branch without the user's go-ahead.

The same `git worktree add` serves Herdr and native dispatch. `herdr worktree create`
is an option only when the user wants the task in a separate Herdr workspace: it
always opens a new workspace with its own tab, while `squad` keeps the role tabs in
the coordinator's workspace.

## Deliverable language

Commits, PRs, tickets, plans, reviews, code comments and role reports use
the project language: repo AGENTS.md / CLAUDE.md → optional `language` field
(`es|en`) in the private profile → predominant language of existing commits and
docs → English. The coordinator states the language in the brief; roles use it
and, if absent, apply this rule.

## Minimum evidence

- SHA(s), HEAD, base and changed files.
- Criteria and invariants with observed behaviour and concrete evidence.
- Checks run with results and checks omitted with reasons. Types, lint and
  build are not equivalent to E2E; configure browser tests as the project requires.
- Each finding received: fixed, rebutted with evidence or pending and escalated.
- Risks, blockers, pending decisions and number of rounds used.

Run the checks that cover the change on each round. For a visual or copy change,
leave full suites and heavy type checks to CI and report them as omitted.

Visual changes are verified with a screenshot, never with tests alone. When
placement or design is not explicit, show a screenshot or mockup and get the
user's confirmation before tests and review. Do not claim a visual change is
done without a screenshot.

The coordinator runs `git rev-parse HEAD`, inspects `git diff <base> HEAD`
and `git status --short`; cross-checks evidence and the reviewed SHA. A terminal's
"done" status does not prove criteria. Do not claim a review before changes
covers the corrected SHA. Outstanding required checks leave delivery in draft.
With checks or findings still open, the delivery PR is a draft. Beyond that PR,
do not publish without applicable authorisation.

## Delivery PR

Every assignment that implements changes ends with an open PR, at every level
including N0 inline edits. A session is forgotten once its tab closes, and the
work done in it with it: the PR is the durable record, so the work never stays
only in the worktree or in the terminal session. This rule authorises the
coordinator to push the work branch and open the PR. It is replaced by a direct
commit with push only when the user asks for one, to the branch they name.
A planning-only assignment does not open a PR.

Name the work branch `<type>/<short-description>` after the task: `feat/` for
features, `fix/` for fixes, `chore/` for maintenance or recurring tasks, and
`docs/`, `refactor/` or `test/` when they fit better. If there is a ticket, put
it after the prefix (`feat/<ticket>-description`). This prefix replaces the
agent's (`claude/`, `codex/`); authorship is already in commits and the PR. The
repo's convention, if any, prevails.

The base is the least productive branch that applies, given the work in progress
and how the repo is set up:

1. The feature branch, if the user works with one branch per feature that is
   later integrated into development.
2. The development branch (`dev`, `develop`…), if they work directly against it.
3. `main` (or the production branch), if there is no development branch.

Instructions from the user, the repo or the profile set the base and prevail.
If several candidates are reasonable, ask before opening the PR. With required
checks pending or open findings, the PR is a draft and lists them. In the
delivery, the coordinator gives the PR URL (or the SHA of the direct commit).

## State and human gates

Use the private profile's state, or without a profile,
`~/.local/share/skad-squad/interactive/<repo>/<work>/`, with identifiers
that avoid collisions. Record the plan, existing approvals, base, SHAs, IDs,
requested and confirmed models, reports, checks, rounds and pending items.
Do not save personal data or secrets. Profiles and runners remain under
`~/.config/skad-squad`; personal AGENTS.md / CLAUDE.md pointers are edited
separately, never copied into the shared repo.

Briefs and reports are files in that state folder, never in the repository or
the worktree. The coordinator writes each assignment to `<role>-brief.md` (a
repeated role gets a round suffix, e.g. `reviewer-2-brief.md`) and prompts the
role to read it, naming the worktree and the report path: the same name with
`-brief.md` replaced by `-report.md` (`<stem>-report.md` for other names). Every
role writes its complete final report to that path and also notifies the
coordinator (Herdr) or returns its path and a summary of at most five lines in its
final response (native). The report file is the only full copy: the coordinator
reads it rather than the terminal or the final response. In Herdr, planner and
reviewer reports must be under `~/.local/share/skad-squad/interactive`, even with
a profile: `squad launch` refuses others, and creates the report empty as the only
file their [sandbox](roles.md#read-only-sandbox) can write; a missing or empty
report means they have not delivered, so read their final response
([question relay](herdr.md#question-relay)). It does not check
where the brief is, so keep the brief next to the report as above. A report that
already has content is refused, so each round needs its own report name.

When approval is missing, deliver a reviewable artifact and declare a blocker;
resuming or a role's message does not grant authorisation. Preserve previous
approvals. Do not initiate automatic merge, deploy, release or closure.
