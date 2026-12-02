#!/usr/bin/env bash
# The setup checker with stub tools and a fake HOME; never reads real configuration.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
python3 -B - "$repo" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
checker = repo / "scripts/check-setup.sh"
failures = []

def check(ok, message):
    print(("PASS " if ok else "FAIL ") + message)
    if not ok:
        failures.append(message)
    return ok

with tempfile.TemporaryDirectory(prefix="check-setup-test-") as temporary:
    base = Path(temporary)
    home = base / "home with spaces"
    home.mkdir()
    bin_dir = base / "stub bin"
    bin_dir.mkdir()
    (bin_dir / "python3").symlink_to(sys.executable)

    def stub(name, body="exit 0"):
        path = bin_dir / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    for tool in ("git", "claude", "jq"):
        stub(tool)
    # Shell builtins only: the stub PATH has no other tools.
    stub("herdr", '''case "$1" in
  --version) printf '%s\\n' "${FAKE_HERDR_VERSION-herdr 0.8.2}" ;;
  status) printf '%s\\n' '{"status":"running","compatible":true,"version":"0.8.2"}' ;;
  *) exit 2 ;;
esac''')
    superpowers = "plugins/cache/official/superpowers/5.0.0/skills/using-superpowers/SKILL.md"
    (home / ".claude" / superpowers).parent.mkdir(parents=True)
    (home / ".claude" / superpowers).write_text("stub")

    def run(**extra_env):
        env = dict(os.environ, HOME=str(home), PATH=str(bin_dir), **extra_env)
        result = subprocess.run(["/bin/bash", str(checker)], env=env, text=True, capture_output=True, timeout=60)
        assert "Traceback" not in result.stderr, result.stderr
        return result, result.stdout.splitlines()

    def failed_lines(lines):
        return [line for line in lines if line.startswith("✗")]

    without, without_lines = run()
    check(any(line.startswith("⚠ codex on PATH") for line in without_lines)
          and any(line.startswith("⚠ Superpowers files detectable for codex") for line in without_lines)
          and not any("codex" in line.lower() and "agents.md" not in line.lower() and "links" not in line.lower()
                      for line in failed_lines(without_lines)),
          "codex missing shows ⚠ and no ✗ mentions codex")
    check(any(line.startswith("✓ claude on PATH") for line in without_lines)
          and any(line.startswith("✓ Superpowers files detectable for claude") for line in without_lines),
          "claude stays a required, detected tool")

    stub("codex")
    (home / ".codex" / superpowers).parent.mkdir(parents=True)
    (home / ".codex" / superpowers).write_text("stub")
    with_codex, with_lines = run()
    check(any(line.startswith("✓ codex on PATH") for line in with_lines)
          and any(line.startswith("✓ Superpowers files detectable for codex") for line in with_lines)
          and failed_lines(with_lines) == failed_lines(without_lines),
          "codex stub and Codex Superpowers cache present show ✓; missing Codex adds no ✗")

    (bin_dir / "claude").unlink()
    without_claude, without_claude_lines = run()
    check(any(line.startswith("✗ claude on PATH") for line in without_claude_lines),
          "missing claude is still ✗")
    stub("claude")

    results = (without, with_codex, without_claude)
    check(all((result.returncode != 0) == bool(failed_lines(result.stdout.splitlines())) for result in results),
          "exit code is non-zero iff a ✗ line exists")

if failures:
    sys.exit(1)
print("test-check-setup: all checks pass")
PY
