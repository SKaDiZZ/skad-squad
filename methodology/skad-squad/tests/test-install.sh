#!/usr/bin/env bash
# Fake HOME only; never installs into real configuration.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
python3 -B - "$root" <<'PY'
import json
import os
import re
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap

root = Path(sys.argv[1])
count = 0
with tempfile.TemporaryDirectory(prefix="ss-test-") as temporary:
    home = Path(temporary) / "home with spaces"
    home.mkdir()
    env = dict(os.environ, HOME=str(home))
    def run(*args, ok=True, extra_env=None):
        global count
        result = subprocess.run(["bash", str(root / "install.sh"), *args],
                                env=dict(env, **(extra_env or {})), text=True, capture_output=True)
        assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
        assert "Traceback" not in result.stderr, result.stderr
        count += 1
        return result.stdout + result.stderr
    def snapshot():
        return sorted(str(p.relative_to(home)) for p in home.rglob("*"))
    state = home / ".local/share/skad-squad/install-manifest.json"
    skill = home / ".claude/skills/skad-squad"
    codex = home / ".codex/skills/skad-squad"
    agent = home / ".claude/agents/implementer.md"
    assert "DRY-RUN" in run() and snapshot() == []
    skill.mkdir(parents=True)
    (skill / "original.txt").write_text("original")
    agent.parent.mkdir(parents=True)
    agent.symlink_to("missing-original")
    before = snapshot()
    run("--only", "claude")
    assert snapshot() == before
    run("--yes", "--only", "claude")
    assert len(json.loads(state.read_text())["entries"]) == 6 and not codex.exists()
    assert skill.resolve() == root / "skills/skad-squad"
    assert not list((state.parent / "backups").rglob("manifest.json")), "There must be only one main manifest"
    before, manifest = snapshot(), state.read_text()
    run("--yes", "--only", "claude")
    assert snapshot() == before and state.read_text() == manifest
    run("--yes")
    assert len(json.loads(state.read_text())["entries"]) == 17
    # Launch installed templates with the tab fallback's literal single-space argv split.
    launcher_bin = Path(temporary) / "launcher-bin"
    launcher_bin.mkdir()
    for cli in ("claude", "codex"):
        stub = launcher_bin / cli
        stub.write_text(f"#!{sys.executable}\n" + "import json, sys\nprint(json.dumps(sys.argv[1:]))\n")
        stub.chmod(0o755)
    launch_env = dict(env, PATH=str(launcher_bin) + os.pathsep + os.defpath)
    templates = sorted((home / ".config/skad-squad/templates").glob("ss-*.md"))
    assert len(templates) == 5
    for template in templates:
        command = template.read_text().split("command: ", 1)[1].splitlines()[0]
        argv = command.split(" ")
        brief = "Synthetic assignment with spaces"
        result = subprocess.run([*argv, brief], env=launch_env, text=True, capture_output=True)
        assert result.returncode == 0, (template.name, result.stdout, result.stderr)
        received_args = json.loads(result.stdout)
        assert received_args == [*argv[1:], brief], (template.name, received_args)
    before, manifest = snapshot(), state.read_text()
    run("--uninstall")
    assert snapshot() == before and state.read_text() == manifest
    # A link replaced by the user is never followed or deleted.
    foreign = home / "foreign-file"
    foreign.write_text("preserve")
    codex.unlink()
    codex.symlink_to(foreign)
    replaced = agent  # Must also preserve the original backup for this destination.
    replaced.unlink()
    replaced.write_text("user file")
    assert "--uninstall" not in run("--yes", "--only", "codex", ok=False)
    output = run("--yes", "--uninstall")
    assert "WARNING:" in output and "foreign destination" in output
    assert codex.is_symlink() and codex.resolve() == foreign.resolve() and foreign.read_text() == "preserve"
    assert replaced.read_text() == "user file"
    assert (skill / "original.txt").read_text() == "original", "The rest must be uninstalled"
    assert set(json.loads(state.read_text())["entries"]) == {str(codex), str(replaced)}
    for path in (codex, replaced):  # The fixture reverts foreign changes.
        path.unlink()
        path.symlink_to(json.loads(manifest)["entries"][str(path)]["target"])
    run("--yes", "--uninstall")
    assert (skill / "original.txt").read_text() == "original"
    assert agent.is_symlink() and os.readlink(agent) == "missing-original"
    assert json.loads(state.read_text())["entries"] == {}
    # Missing backup: warn, remove the owned link and process other destinations.
    run("--yes", "--only", "claude")
    backup = Path(json.loads(state.read_text())["entries"][str(skill)]["backup"])
    parked = backup.with_name("parked-original")
    backup.rename(parked)
    before, manifest = snapshot(), state.read_text()
    assert "missing backup" in run("--uninstall")
    assert snapshot() == before and state.read_text() == manifest
    output = run("--yes", "--uninstall")
    assert "WARNING:" in output and "missing backup" in output
    assert not os.path.lexists(skill), "The owned link must be removed"
    assert set(json.loads(state.read_text())["entries"]) == {str(skill)}
    assert agent.is_symlink() and os.readlink(agent) == "missing-original"
    parked.rename(backup)
    run("--yes", "--uninstall")
    assert (skill / "original.txt").read_text() == "original"
    assert json.loads(state.read_text())["entries"] == {}
    # Failures before and after moving the original: the single manifest is enough.
    injection = Path(temporary) / "inject"
    injection.mkdir()
    (injection / "sitecustomize.py").write_text('''import errno
import os
from pathlib import Path
rename, symlink = Path.rename, Path.symlink_to
def fail_rename(self, target):
    if str(self) == os.environ["AW_TEST_PATH"] and os.environ["AW_TEST_FAIL"] == "move":
        raise OSError(errno.EXDEV, "simulated EXDEV")
    return rename(self, target)
def fail_symlink(self, target, **kwargs):
    if str(self) == os.environ["AW_TEST_PATH"]:
        raise OSError(errno.EIO, "simulated link failure")
    return symlink(self, target, **kwargs)
Path.rename, Path.symlink_to = fail_rename, fail_symlink
''')
    for failure in ("move", "link"):
        output = run("--yes", "--only", "claude", ok=False, extra_env={
            "PYTHONPATH": str(injection), "AW_TEST_PATH": str(skill), "AW_TEST_FAIL": failure})
        assert "ERROR:" in output and (failure != "move" or "EXDEV" in output)
        entry = json.loads(state.read_text())["entries"][str(skill)]
        original = skill if failure == "move" else Path(entry["backup"])
        assert (original / "original.txt").read_text() == "original"
        run("--yes", "--uninstall")
        assert (skill / "original.txt").read_text() == "original"
        assert json.loads(state.read_text())["entries"] == {}
    # Upgrade from legacy role names using the installer's ownership manifest.
    legacy_roles = ("planificador", "implementador-simple", "implementador",
                    "implementador-delicado", "revisor")
    english_roles = ("planner", "implementer-simple", "implementer",
                     "implementer-sensitive", "reviewer")
    def role_paths(roles, herdr):
        return [(runtime, home / destination / (prefix + role.replace("-", separator) + suffix))
                for runtime, destination, prefix, separator, suffix in (
                    ("claude", ".claude/agents", "", "-", ".md"),
                    ("codex", ".config/skad-squad/.codex/agents", "", "_", ".toml"),
                    (*herdr, "-", ".md"))
                for role in roles]
    # Legacy role names were only ever installed with the old hc runtime and herdr-core paths.
    legacy_paths = role_paths(legacy_roles, ("hc", ".config/herdr-core/templates", "aw-"))
    new_paths = role_paths(english_roles, ("herdr", ".config/skad-squad/templates", "ss-"))
    legacy_backups = {}
    def seed_legacy(source_base=root, include_skills=False):
        records = {}
        for runtime, path in legacy_paths:
            path.parent.mkdir(parents=True, exist_ok=True)
            folder = {"claude": "agents", "codex": "codex/agents", "hc": "hc/templates"}[runtime]
            target = str(source_base / folder / path.name)
            path.symlink_to(target)  # Broken after the source role was renamed.
            backup = state.parent / "backups/legacy-roles" / runtime / path.name
            backup.parent.mkdir(parents=True, exist_ok=True)
            backup.write_text("old role")
            legacy_backups[path] = backup
            records[str(path)] = {"runtime": runtime, "target": target, "backup": str(backup)}
        if include_skills:
            for runtime, path in (("claude", skill), ("codex", codex)):
                backup = state.parent / "backups/legacy-skills" / runtime
                if os.path.lexists(path):
                    backup.parent.mkdir(parents=True, exist_ok=True)
                    path.rename(backup)
                else:
                    backup = None
                path.parent.mkdir(parents=True, exist_ok=True)
                target = str(source_base / "skills/skad-squad")
                path.symlink_to(target)
                records[str(path)] = {"runtime": runtime, "target": target,
                                      "backup": str(backup) if backup else None}
        state.write_text(json.dumps({"version": 1, "entries": records}))
    agent.unlink()  # Remove the original fixture restored by earlier checks.
    seed_legacy()
    before, manifest = snapshot(), state.read_text()
    run()
    assert snapshot() == before and state.read_text() == manifest
    output = run("--yes", "--only", "claude")
    assert all(not os.path.lexists(p) for r, p in legacy_paths if r == "claude"), "Legacy backups must not be restored"
    assert all(legacy_backups[p].read_text() == "old role" and str(legacy_backups[p]) in output
               for r, p in legacy_paths if r == "claude")
    assert all(p.is_symlink() for r, p in legacy_paths if r != "claude")
    assert all(p.is_symlink() for r, p in new_paths if r == "claude")
    output = run("--yes")
    assert all(not os.path.lexists(p) for _, p in legacy_paths)
    assert all(backup.read_text() == "old role" for backup in legacy_backups.values())
    assert all(str(legacy_backups[p]) in output for r, p in legacy_paths if r != "claude")
    assert all(p.is_symlink() and p.exists() for _, p in new_paths)
    assert len(json.loads(state.read_text())["entries"]) == 17
    run("--yes", "--uninstall")
    assert all(not os.path.lexists(p) for _, p in legacy_paths + new_paths)
    assert json.loads(state.read_text())["entries"] == {}
    # Direct removal preserves and reports all legacy backups without restoring them.
    seed_legacy()
    output = run("--yes", "--uninstall")
    assert all(not os.path.lexists(p) for _, p in legacy_paths)
    assert all(backup.read_text() == "old role" and str(backup) in output
               for backup in legacy_backups.values())
    assert json.loads(state.read_text())["entries"] == {}
    # Previous English installs also used legacy role names, with targets in the English subtree.
    for uninstall in (False, True):
        seed_legacy(root / "en", include_skills=True)
        before, manifest = snapshot(), state.read_text()
        original_entries = json.loads(manifest)["entries"]
        run(*(["--uninstall"] if uninstall else []))
        assert snapshot() == before and state.read_text() == manifest
        output = run("--yes", *(["--uninstall"] if uninstall else []))
        assert all(not os.path.lexists(p) for _, p in legacy_paths)
        assert all(backup.read_text() == "old role" and str(backup) in output
                   for backup in legacy_backups.values())
        if not uninstall:
            entries = json.loads(state.read_text())["entries"]
            assert len(entries) == 17
            assert all(p.is_symlink() and p.exists() for _, p in new_paths)
            for path in (skill, codex):
                assert path.resolve() == root / "skills/skad-squad"
                assert entries[str(path)]["backup"] == original_entries[str(path)]["backup"]
            run("--yes", "--uninstall")
        assert all(not os.path.lexists(p) for _, p in legacy_paths + new_paths)
        assert (skill / "original.txt").read_text() == "original"
        assert json.loads(state.read_text())["entries"] == {}
    # Missing legacy backups do not leave owned links or stale manifest records.
    seed_legacy()
    missing_backup = legacy_backups[legacy_paths[0][1]]
    missing_backup.unlink()
    output = run("--yes", "--uninstall")
    assert "missing legacy backup" in output and str(missing_backup) in output
    assert all(not os.path.lexists(p) for _, p in legacy_paths)
    assert json.loads(state.read_text())["entries"] == {}
    # A crash before moving a legacy original must leave the file and drop only its pending record.
    for uninstall in (False, True):
        seed_legacy()
        intact = legacy_paths[0][1]
        intact.unlink()
        intact.write_text("unmoved original")
        legacy_backups[intact].unlink()
        records = json.loads(state.read_text())
        records["entries"][str(intact)]["pending"] = True
        state.write_text(json.dumps(records))
        before, manifest = snapshot(), state.read_text()
        args = ["--uninstall"] if uninstall else []
        output = run(*args)
        assert f"RECOVER {intact}" in output, output
        assert snapshot() == before and state.read_text() == manifest
        run("--yes", *args)
        assert intact.read_text() == "unmoved original" and not intact.is_symlink()
        assert str(intact) not in json.loads(state.read_text())["entries"]
        assert not legacy_backups[intact].exists()
        if not uninstall:
            run("--yes", "--uninstall")
            assert intact.read_text() == "unmoved original"
        assert json.loads(state.read_text())["entries"] == {}
        intact.unlink()  # Reset only the test fixture for the next case.
    # Migration preserves foreign files/links, untracked links and saved originals.
    seed_legacy()
    tracked_file, tracked_link, untracked = [p for _, p in legacy_paths[:3]]
    tracked_file.unlink()
    tracked_file.write_text("user file")
    tracked_link.unlink()
    tracked_link.symlink_to(foreign)
    records = json.loads(state.read_text())
    records["entries"][str(tracked_file)]["pending"] = True  # An existing backup prevents intact-original recovery.
    del records["entries"][str(untracked)]
    removed = legacy_paths[3][1]
    original_backup = legacy_backups[removed]
    original_backup.write_text("saved original")
    state.write_text(json.dumps(records))
    output = run("--yes")
    assert tracked_file.read_text() == "user file"
    assert tracked_link.is_symlink() and tracked_link.resolve() == foreign.resolve()
    assert untracked.is_symlink()
    assert not os.path.lexists(removed)
    assert original_backup.read_text() == "saved original" and str(original_backup) in output
    assert set(json.loads(state.read_text())["entries"]) == {
        str(tracked_file), str(tracked_link),
        *(str(p) for _, p in new_paths), str(skill), str(codex)}
    run("--yes", "--uninstall")
    assert all(not os.path.lexists(p) for _, p in new_paths)
    assert tracked_file.read_text() == "user file" and untracked.is_symlink()
    assert tracked_link.resolve() == foreign.resolve() and foreign.read_text() == "preserve"
    assert not os.path.lexists(removed) and original_backup.read_text() == "saved original"
    # Migration from hc/herdr-core to herdr/skad-squad: owned links move, saved originals
    # return, foreign and untracked files stay.
    for path in (tracked_file, tracked_link, untracked):
        path.unlink()  # Reset the earlier fixture and the records it left on purpose.
    state.write_text(json.dumps({"version": 1, "entries": {}}))
    run("--yes", "--only", "claude")
    run("--yes", "--only", "codex")
    old_templates = home / ".config/herdr-core/templates"
    new_templates = home / ".config/skad-squad/templates"
    old_paths = {role: old_templates / f"aw-{role}.md" for role in english_roles}
    new_links = [new_templates / f"ss-{role}.md" for role in english_roles]
    custom = old_templates / "aw-custom.md"
    hc_backups = state.parent / "backups/hc-migration"
    def seed_hc():
        records = json.loads(state.read_text())
        hc_backups.mkdir(parents=True, exist_ok=True)
        for role, path in old_paths.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            if os.path.lexists(path):
                path.unlink()
            target = str(root / "hc/templates" / path.name)  # Broken after the rename, still owned.
            path.symlink_to(target)
            record = {"runtime": "hc", "target": target, "backup": None}
            backup = hc_backups / path.name
            if role == "planner":
                backup.write_text("user template")
                record["backup"] = str(backup)
            elif role == "implementer-sensitive":
                record["backup"] = str(backup)  # Its backup is missing.
            elif role == "reviewer":
                del record["backup"]  # A plain owned link with a minimal record.
            records["entries"][str(path)] = record
        old_paths["implementer"].unlink()
        old_paths["implementer"].write_text("user file")  # Replaced by the user, still tracked.
        custom.write_text("untracked custom template")
        state.write_text(json.dumps(records))
    seed_hc()
    before, manifest = snapshot(), state.read_text()
    output = run()
    assert snapshot() == before and state.read_text() == manifest
    assert all(f"MIGRATE {path} -> {new_templates}" in output for path in old_paths.values()), output
    output = run("--yes", "--only", "claude")
    assert snapshot() == before and state.read_text() == manifest and "MIGRATE" not in output
    output = run("--yes", "--only", "herdr")
    entries = json.loads(state.read_text())["entries"]
    assert not old_paths["planner"].is_symlink() and old_paths["planner"].read_text() == "user template"
    assert not any(os.path.lexists(old_paths[role]) for role in ("implementer-simple", "implementer-sensitive", "reviewer"))
    assert old_paths["implementer"].read_text() == "user file"
    assert f"WARNING: foreign destination, preserved with its record: {old_paths['implementer']}" in output
    assert "WARNING: missing backup" in output and str(old_paths["implementer-sensitive"]) in output
    assert custom.read_text() == "untracked custom template" and old_templates.is_dir()
    assert all(link.is_symlink() and link.resolve() == root / "herdr/templates" / link.name for link in new_links)
    assert all(entries[str(link)]["runtime"] == "herdr" for link in new_links)
    assert {path for path, entry in entries.items() if entry["runtime"] == "hc"} == {
        str(old_paths["implementer"]), str(old_paths["implementer-sensitive"])}
    assert len(entries) == 17 + 2
    before, manifest = snapshot(), state.read_text()
    for args in (("--yes", "--only", "herdr"), ("--yes",)):
        run(*args)
        assert snapshot() == before and state.read_text() == manifest, args
    output = run("--yes", "--uninstall")
    assert not any(os.path.lexists(link) for link in new_links)
    assert old_paths["implementer"].read_text() == "user file" and "foreign destination" in output
    assert old_paths["planner"].read_text() == "user template" and custom.read_text() == "untracked custom template"
    assert set(json.loads(state.read_text())["entries"]) == {
        str(old_paths["implementer"]), str(old_paths["implementer-sensitive"])}
    # A direct uninstall of an hc-only manifest restores originals the same way.
    for path in old_paths.values():
        path.unlink(missing_ok=True)
    state.write_text(json.dumps({"version": 1, "entries": {}}))
    seed_hc()
    output = run("--yes", "--uninstall")
    assert "MIGRATE" not in output
    assert not old_paths["planner"].is_symlink() and old_paths["planner"].read_text() == "user template"
    assert not any(os.path.lexists(old_paths[role]) for role in ("implementer-simple", "implementer-sensitive", "reviewer"))
    assert old_paths["implementer"].read_text() == "user file" and custom.read_text() == "untracked custom template"
    assert set(json.loads(state.read_text())["entries"]) == {
        str(old_paths["implementer"]), str(old_paths["implementer-sensitive"])}
    # The old runtime name is rejected without changing anything; a clean install still has 17 links.
    before, manifest = snapshot(), state.read_text()
    assert "invalid choice" in run("--yes", "--only", "hc", ok=False)
    assert snapshot() == before and state.read_text() == manifest
    for path in (*old_paths.values(), custom):
        path.unlink(missing_ok=True)
    state.write_text(json.dumps({"version": 1, "entries": {}}))
    run("--yes")
    assert len(json.loads(state.read_text())["entries"]) == 17
    assert all(link.is_symlink() for link in new_links) and not any(old_templates.iterdir())
    run("--yes", "--uninstall")
    assert json.loads(state.read_text())["entries"] == {}
    # Run the documented migration and real checker without any external tools.
    install_doc = (root.parent.parent / "INSTALL.md").read_text()
    step = install_doc.split("4. **Personal precedence", 1)[1].split("5. **Herdr", 1)[0]
    migration = textwrap.dedent(re.search(r"```sh\n(.*?)```", step, re.S)[1])
    # Earlier recommended lines: Spanish, then English without the role exception (it loaded the skill in roles).
    legacy_lines = ("Para trabajo de desarrollo usa la skill skad-squad; su triaje decide qué skills de Superpowers aplican.",
                    "For development work use the skad-squad skill; its triage decides which Superpowers skills apply.")
    line = ("For development work use the skad-squad skill, unless the first message assigns a role; "
            "its triage decides which Superpowers skills apply.")
    isolated_bin = home / "test-bin"
    isolated_bin.mkdir()
    (isolated_bin / "python3").symlink_to(sys.executable)
    setup_env = dict(env, PATH=str(isolated_bin))
    precedence_files = [home / name for name in (".claude/CLAUDE.md", ".codex/AGENTS.md")]
    checker = root.parent.parent / "scripts/check-setup.sh"
    fixtures = [*legacy_lines, *(legacy + "\n" + line for legacy in legacy_lines), "\n".join(legacy_lines), line, ""]
    for fixture in fixtures:
        for path in precedence_files:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("Other instructions\n" + fixture + "\n")
        for codex_marks in ("✗⚠", "✗✗"):  # CLAUDE.md, AGENTS.md: without codex on PATH, then with it.
            codex_stub = isolated_bin / "codex"
            codex_stub.unlink(missing_ok=True)
            if codex_marks == "✗✗":
                codex_stub.write_text("#!/bin/sh\n")
                codex_stub.chmod(0o755)
            result = subprocess.run(["/bin/bash", str(checker)], env=setup_env, text=True, capture_output=True)
            reports = [entry for entry in result.stdout.splitlines() if "Precedence in ~/" in entry]
            assert len(reports) == 2, (result.stdout, result.stderr)
            marks = "".join(entry[0] for entry in reports)
            if any(legacy in fixture.splitlines() for legacy in legacy_lines):
                assert marks == codex_marks and all("outdated" in entry.lower() and "replace" in entry.lower()
                                                    for entry in reports), reports
            elif line in fixture:
                assert marks == "✓✓", reports
            else:
                assert marks == codex_marks and all("add" in entry.lower() for entry in reports), reports
        for _ in range(2):  # Migration is idempotent and preserves other instructions.
            result = subprocess.run(["/bin/bash", "-c", migration], env=env, text=True, capture_output=True)
            assert result.returncode == 0, (result.stdout, result.stderr)
            assert all(path.read_text().splitlines().count(line) == 1
                       and not set(legacy_lines) & set(path.read_text().splitlines())
                       and "Other instructions" in path.read_text().splitlines()
                       for path in precedence_files), "Precedence migration must replace the old line"
        result = subprocess.run(["/bin/bash", str(checker)], env=setup_env, text=True, capture_output=True)
        assert all("✓ Precedence in ~/" + str(path.relative_to(home)) in result.stdout
                   for path in precedence_files), (result.stdout, result.stderr)
    # The worktree warning compares resolved git paths: a module in a subfolder of a main checkout
    # must not warn (git prints the common dir relative there), a linked worktree must.
    worktree_warning = "WARNING: source in worktree"
    before_worktree_checks = snapshot()
    git_env = {k: v for k, v in env.items() if not k.startswith("GIT_")}
    def git(*args, cwd):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t",
                        "-c", "init.defaultBranch=main", *args],
                       cwd=cwd, env=git_env, check=True, capture_output=True)
    def dry_run(module):
        result = subprocess.run(["bash", str(module / "install.sh")], env=git_env, text=True, capture_output=True)
        assert result.returncode == 0 and "DRY-RUN" in result.stdout, (result.stdout, result.stderr)
        return result.stdout
    repo = Path(temporary) / "repo"
    module = repo / "methodology/skad-squad"
    shutil.copytree(root, module, ignore=shutil.ignore_patterns("tests"))
    git("init", "-q", cwd=repo)
    git("add", "-A", cwd=repo)
    git("commit", "-qm", "init", cwd=repo)
    assert worktree_warning not in dry_run(module), "A main checkout must not warn about a worktree"
    linked = Path(temporary) / "linked"
    git("worktree", "add", "-q", str(linked), cwd=repo)
    assert worktree_warning in dry_run(linked / "methodology/skad-squad"), "A linked worktree must warn"
    assert snapshot() == before_worktree_checks, "Dry runs must not write into HOME"
    state.write_text('{"version": 1, "entries": {"invalid": {"target": 123}}}')
    assert "manifest" in run("--yes", ok=False)
print(f"test-install: {count} invocations verified in fake HOME")
print("test-install: all five installed Herdr templates launch with their single-space argv")
print("test-install: hc/herdr-core links migrate to herdr/skad-squad, preserving foreign files")
print(f"test-setup: {len(fixtures)} precedence cases verified with the real checker and repeated documented migration")
PY
