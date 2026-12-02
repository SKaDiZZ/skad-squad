# Set up FDE Toolkit

Tell your agent: **“Follow https://github.com/robertodf99/fde-toolkit/blob/main/INSTALL.md”.**

Set up Skad Squad, the shared methodology for working with agents, and Hook Me Up,
a small tool that makes daily work more efficient with macOS notifications you can answer.

**Agent rules:** ask before installing software or changing user configuration;
show proposed changes first. Never read, paste or use credentials, buy a plan,
or change global settings silently. Let the user handle sign-in. Stop and report
failed steps; preserve existing files and approvals. Every command block is
self-contained. If using another stable checkout path, replace `~/fde-toolkit`
in every command below; never use `/tmp` or a worktree for methodology symlinks.

1. **Check the two bootstrap tools:** `git --version && python3 --version`
   (Python 3.9+). If missing, ask before installing [Git](https://git-scm.com/downloads/)
   or [Python](https://www.python.org/downloads/).

2. **Clone or update.** For an existing folder, check origin and local changes
   before pulling; stop if it is another repo, a worktree or has changes:

   ```sh
   if [ -e "$HOME/fde-toolkit" ]; then
     [ -d "$HOME/fde-toolkit/.git" ] || { printf 'Not a regular clone\n'; exit 1; }
     origin=$(git -C "$HOME/fde-toolkit" remote get-url origin) || exit 1
     case "$origin" in
       https://github.com/robertodf99/fde-toolkit|https://github.com/robertodf99/fde-toolkit.git) ;;
       *) printf 'Different origin; stop and report\n'; exit 1 ;;
     esac
     changes=$(git -C "$HOME/fde-toolkit" status --short) || exit 1
     [ -z "$changes" ] || { printf 'Local changes; stop and report\n'; exit 1; }
     git -C "$HOME/fde-toolkit" pull --ff-only
   else
     git clone https://github.com/robertodf99/fde-toolkit "$HOME/fde-toolkit"
   fi
   ```

   Run `bash "$HOME/fde-toolkit/scripts/check-setup.sh"` for the full inventory
   (✗ is expected before setup). Ask before installing missing components from
   [Claude Code](https://code.claude.com/docs/en/setup),
   [Codex CLI](https://developers.openai.com/codex/cli), [Herdr Desktop + Core](https://herdr.dev/download/)
   or [jq](https://jqlang.org/download/). After explicit permission, install
   [Superpowers](https://github.com/obra/superpowers#installation) for each available
   runtime with its CLI:

   ```sh
   if command -v claude >/dev/null 2>&1; then
     claude_plugins=$(claude plugin list --json) || exit 1
     claude_plugin_state=$(printf '%s\n' "$claude_plugins" | python3 -c '
   import json, sys

   plugins = json.load(sys.stdin)
   if not isinstance(plugins, list):
       raise SystemExit("Unexpected Claude plugin list format")
   matches = [p for p in plugins if isinstance(p, dict) and p.get("id") == "superpowers@claude-plugins-official"]
   if len(matches) > 1:
       raise SystemExit("Duplicate Claude Superpowers plugin entries")
   if not matches:
       print("absent")
   elif matches[0].get("enabled") is True:
       print("enabled")
   else:
       print("disabled")
   ') || exit 1
     case "$claude_plugin_state" in
       enabled) printf 'Superpowers is already enabled for Claude\n' ;;
       disabled) claude plugin enable superpowers@claude-plugins-official || exit 1 ;;
       absent) claude plugin install superpowers@claude-plugins-official || exit 1 ;;
       *) printf 'Unknown Claude Superpowers state: %s\n' "$claude_plugin_state" >&2; exit 1 ;;
     esac
   else
     printf 'Skipping Claude Superpowers: claude is not on PATH\n'
   fi
   if command -v codex >/dev/null 2>&1; then
     if codex plugin list 2>/dev/null | grep -Eiq 'superpowers.*enabled'; then
       printf 'Superpowers is already enabled for Codex\n'
     else
       codex plugin add superpowers@openai-curated-remote || exit 1
     fi
   else
     printf 'Skipping Codex Superpowers: codex is not on PATH\n'
   fi
   ```

   If a command fails, use that runtime's interactive plugin menu as a fallback.
   [gh](https://cli.github.com/) is optional. Hook Me Up needs macOS 14+
   (`sw_vers -productVersion`); on Linux skip it.

3. **Hook Me Up, after permission to install the app.** Preview the hooks without
   `/dev/tty` prompts, clearing any inherited auto-yes flag:

   ```sh
   env -u HOOK_ME_UP_YES HOOK_ME_UP_NO_TTY=1 bash "$HOME/fde-toolkit/tools/hook-me-up/install.sh"
   ```

   This installs the app, login agent and editor extension but leaves hook settings
   alone. Show the diff for `~/.claude/settings.json`; **only after explicit yes**:
   `HOOK_ME_UP_YES=1 bash "$HOME/fde-toolkit/tools/hook-me-up/install.sh"`.
   Allow notifications, choose **Alerts**, restart Claude Code sessions, then run
   `"$HOME/Applications/Hook Me Up.app/Contents/MacOS/hook-me-up-setup" doctor`.
   [First-run details](tools/hook-me-up/README.md#first-run).

4. **Skad Squad methodology:** run `bash "$HOME/fde-toolkit/methodology/skad-squad/install.sh"`
   and show its dry-run plan. After approval, repeat with `--yes`.
   It links skills, roles and Herdr templates, backing up originals under
   `~/.local/share/skad-squad/backups/`. For partial setups use
   `--only claude|codex|herdr`; the checker reports omitted components.
   The optional private profile field `language: es` or `language: en` controls
   deliverables: repo AGENTS.md / CLAUDE.md → profile `language` → predominant
   language of existing commits and docs → English. The coordinator states it in
   the brief; roles apply the rule if absent. This covers commits, PRs, tickets,
   plans, reviews, code comments and role reports, independently of the methodology's
   language. Existing `language` fields need no changes. The Herdr templates moved
   from `~/.config/herdr-core/templates/aw-<role>.md` to
   `~/.config/skad-squad/templates/ss-<role>.md`: the installer migrates the links it
   owns (`MIGRATE` lines in the dry-run), restores any original it had backed up and
   preserves other files. Update private HERDR.md, profiles and runners
   (`WORKFLOW*.md`) that name old roles or templates: `aw-<role>` → `ss-<role>`,
   `~/.config/herdr-core/templates` → `~/.config/skad-squad/templates`, and
   `planificador` → `planner`, `implementador-simple` → `implementer-simple`,
   `implementador` → `implementer`, `implementador-delicado` → `implementer-sensitive`,
   `revisor` → `reviewer`. Apply these renames to template names too. For TOML
   names/files, use `implementador_simple` → `implementer_simple` and
   `implementador_delicado` → `implementer_sensitive`.
   [Installation details](methodology/skad-squad/README.md#local-installation).

5. **Personal precedence, only with permission.** This prevents Superpowers
   routing before the methodology loads. Replace the old Spanish line with the
   English line below; add it only if neither exists. This preserves other content
   and avoids duplicates:

   ```sh
   python3 - <<'PYTHON'
   from pathlib import Path

   legacy_line = 'Para trabajo de desarrollo usa la skill skad-squad; su triaje decide qué skills de Superpowers aplican.'
   line = 'For development work use the skad-squad skill; its triage decides which Superpowers skills apply.'
   for name in (".claude/CLAUDE.md", ".codex/AGENTS.md"):
       path = Path.home() / name
       lines = path.read_text().splitlines() if path.exists() else []
       lines = [entry for entry in lines if entry != legacy_line]
       if line not in lines:
           lines.append(line)
       path.parent.mkdir(parents=True, exist_ok=True)
       path.write_text("\n".join(lines) + "\n")
   PYTHON
   ```

6. **Herdr:** run `herdr` in a terminal and start the coordinator (Claude Code or
   Codex) inside a Herdr pane opened in the target project, so `HERDR_ENV=1`. Roles open as
   background tabs in that workspace. Details: [Herdr protocol](methodology/skad-squad/skills/skad-squad/references/herdr.md).

7. **Verify:** `bash "$HOME/fde-toolkit/scripts/check-setup.sh"` (offline, read-only).
   Fix each ✗ (⚠ marks optional parts, such as Codex); confirm `claude plugin list`
   and, if you use Codex, `codex plugin list` show Superpowers enabled. For a smoke test, prepare a disposable project's **own Herdr space
   using step 6**, then ask:
   “use the Skad Squad methodology to fix these two specific typos
   in known files, level N1”. Confirm N1 and a Codex tab in that space.
   A single-value change may be N0 and stay inline.

8. **Update/remove:** repeat step 2, then steps 3–4, including dry-run and consent.
   To remove Hook Me Up, after permission, preview hook removal without prompts:
   `env -u HOOK_ME_UP_YES HOOK_ME_UP_NO_TTY=1 bash "$HOME/fde-toolkit/tools/hook-me-up/uninstall.sh"`.
   After explicit yes, run `HOOK_ME_UP_YES=1 bash "$HOME/fde-toolkit/tools/hook-me-up/uninstall.sh"`.
   Preview methodology removal with `bash "$HOME/fde-toolkit/methodology/skad-squad/install.sh" --uninstall`;
   after approval repeat with `--yes`. Legacy role backups are kept, not restored;
   the installer reports their paths. Uninstall restores other originals; destinations
   no longer owned are preserved and reported. Missing backups are reported;
   owned links are still removed and unresolved entries stay in the manifest.
   Keep the checkout until its links are removed. [Details](methodology/skad-squad/README.md#local-installation).
