#!/usr/bin/env bash
# Local symlinks; dry-run by default. Requires Python 3.9+.
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
exec python3 -B - "$root" "$@" <<'PY'
import argparse
from datetime import datetime, timezone
import errno
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

parser = argparse.ArgumentParser(description="Install skad-squad; dry-run by default.")
parser.add_argument("--yes", action="store_true", help="apply the plan")
parser.add_argument("--uninstall", action="store_true", help="remove owned links and restore originals")
parser.add_argument("--only", choices=("claude", "codex", "herdr"), help="limit the runtime")
root = Path(sys.argv[1]).resolve()
args = parser.parse_args(sys.argv[2:])
home = Path.home()
state_dir = home / ".local/share/skad-squad"
state_path = state_dir / "install-manifest.json"

def exists(path):
    return os.path.lexists(path)

def runtime_of(entry):
    # Installs before the rename recorded the Herdr templates under the runtime "hc".
    return "herdr" if entry["runtime"] == "hc" else entry["runtime"]

def owned(path, entry):
    return entry is not None and path.is_symlink() and os.readlink(path) == entry["target"]

def save():
    state_dir.mkdir(parents=True, exist_ok=True)
    temporary = state_path.with_suffix(".tmp")
    temporary.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n")
    temporary.replace(state_path)

try:
    state = json.loads(state_path.read_text()) if state_path.exists() else {"version": 1, "entries": {}}
    if not isinstance(state, dict) or type(state.get("version")) is not int or state["version"] != 1 or not isinstance(state.get("entries"), dict):
        raise ValueError("unsupported version or type")
    for entry in state["entries"].values():
        if (not isinstance(entry, dict) or not isinstance(entry.get("runtime"), str)
                or not isinstance(entry.get("target"), str)
                or not isinstance(entry.get("backup"), (str, type(None)))
                or not isinstance(entry.get("pending", False), bool)):
            raise ValueError("invalid entry types")
except (OSError, ValueError) as error:
    sys.exit(f"ERROR: unreadable manifest: {error}")
entries = state["entries"]
selected = (args.only,) if args.only else ("claude", "codex", "herdr")
mappings = []
for runtime in selected:
    if runtime in ("claude", "codex"):
        mappings.append((runtime, root / "skills/skad-squad", home / f".{runtime}/skills/skad-squad"))
    folder, destination, pattern = {
        "claude": ("agents", ".claude/agents", "*.md"),
        "codex": ("codex/agents", ".config/skad-squad/.codex/agents", "*.toml"),
        "herdr": ("herdr/templates", ".config/skad-squad/templates", "ss-*.md"),
    }[runtime]
    mappings.extend((runtime, source, home / destination / source.name) for source in sorted((root / folder).glob(pattern)))

# Legacy role names are removed only through the existing ownership manifest; they were
# installed with the old "hc" runtime and herdr-core paths, as old manifests record them.
legacy_roles = ("planificador", "implementador-simple", "implementador",
                "implementador-delicado", "revisor")
legacy_paths = {
    str(home / destination / (prefix + role.replace("-", separator) + suffix)): runtime
    for runtime, destination, prefix, separator, suffix in (
        ("claude", ".claude/agents", "", "-", ".md"),
        ("codex", ".config/skad-squad/.codex/agents", "", "_", ".toml"),
        ("hc", ".config/herdr-core/templates", "aw-", "-", ".md"))
    for role in legacy_roles
}

try:
    git = subprocess.run(["git", "-C", str(root), "rev-parse", "--git-common-dir", "--git-dir"], capture_output=True, text=True)
    # git prints these relative to root or absolute depending on the folder; compare resolved paths.
    if git.returncode == 0 and len({(root / line).resolve() for line in git.stdout.splitlines()}) == 2:
        print("WARNING: source in worktree; keep this path while using its links.")
except FileNotFoundError:
    pass
print("APPLY" if args.yes else "DRY-RUN: nothing is written (use --yes).")
backup_dir = state_dir / "backups" / (datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S") + "-" + uuid.uuid4().hex[:8])
actions, errors = [], []
for destination, entry in entries.items():
    if runtime_of(entry) not in selected:
        continue
    legacy = legacy_paths.get(destination) == entry["runtime"]
    # Templates linked as herdr-core/templates/aw-<role>.md move to skad-squad/templates/ss-<role>.md:
    # the old link is uninstalled (original restored) and the new one is linked below.
    moved = entry["runtime"] == "hc" and not legacy
    if args.uninstall or legacy or moved:
        path = Path(destination)
        backup = Path(entry["backup"]) if entry.get("backup") else None
        if moved and not args.uninstall:
            print(f"MIGRATE {path} -> {home / '.config/skad-squad/templates'}")
        intact = entry.get("pending") and backup and not exists(backup) and exists(path) and not owned(path, entry)
        if exists(path) and not owned(path, entry) and not intact:
            print(f"WARNING: foreign destination, preserved with its record: {path}")
            continue
        if legacy and not intact:
            print(f"REMOVE {path}; do not restore legacy backups")
            if backup:
                print(f"KEEP legacy backup at {backup}" if exists(backup) else f"WARNING: missing legacy backup: {backup}")
        elif backup and not exists(backup) and not intact:
            print(f"WARNING: missing backup: {backup}; only the owned link is removed and the record is kept for {path}")
        else:
            print(f"RECOVER {path}" if intact else f"REMOVE {path}; RESTORE its original if present")
        actions.append((path, dict(entry), None))
if not args.uninstall:
    for runtime, source, path in mappings:
        entry = entries.get(str(path))
        if not source.exists():
            errors.append(f"missing source: {source}")
        elif entry and exists(path) and not owned(path, entry):
            errors.append(f"foreign destination, preserved: {path}; review the conflict before installing")
        elif owned(path, entry) and entry["target"] == str(source) and not entry.get("pending"):
            print(f"UNCHANGED {path}")
        else:
            entry = dict(entry) if entry else {"runtime": runtime, "target": str(source),
                    "backup": str(backup_dir / "files" / path.relative_to(home)) if exists(path) else None}
            print(f"LINK {path} -> {source}")
            actions.append((path, entry, source))
if errors:
    sys.exit("ERROR: " + "\nERROR: ".join(errors))
if not args.yes or not actions:
    sys.exit(0)

try:
    for path, entry, source in actions:
        previous = entries.get(str(path))
        backup = Path(entry["backup"]) if entry.get("backup") else None
        legacy = legacy_paths.get(str(path)) == entry["runtime"]
        if source is None and entry.get("pending") and backup and not exists(backup) and exists(path) and not owned(path, entry):
            del entries[str(path)]  # Original intact after a failed move or a restoration.
            save()
            continue
        if source is None and not legacy and backup and not exists(backup):
            if owned(path, entry):
                path.unlink()  # Missing backup: remove only the owned link; keep the record.
            save()
            continue
        entry["pending"] = True
        entries[str(path)] = entry
        save()  # Always BEFORE moving the original or removing the link.
        if exists(path):
            if owned(path, previous):
                path.unlink()
            elif previous:
                raise FileExistsError(f"foreign destination, preserved: {path}")
            else:
                backup.parent.mkdir(parents=True, exist_ok=True)
                path.rename(backup)  # Move the symlink itself, never its target.
        path.parent.mkdir(parents=True, exist_ok=True)
        if source is None:
            if backup and not legacy:
                backup.rename(path)
            del entries[str(path)]
        else:
            entry["target"] = str(source)
            save()
            path.symlink_to(source, target_is_directory=source.is_dir())
            entry.pop("pending", None)
        save()
except OSError as error:
    reason = f"EXDEV (different volumes): {error}" if error.errno == errno.EXDEV else str(error)
    sys.exit(f"ERROR: {reason}. Original and backup are preserved; use --uninstall to recover.")
print(f"Manifest: {state_path}")
PY
