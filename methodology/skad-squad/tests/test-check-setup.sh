#!/usr/bin/env bash
# The setup checker with stub tools and a fake HOME; never reads real configuration.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
python3 -B - "$repo" <<'PY'
import json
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

    for tool in ("git", "claude", "jq", "socat"):
        stub(tool)
    # The OS sandbox for planner and reviewer: Linux with a working bubblewrap unless overridden.
    stub("uname", 'printf "%s\\n" "${FAKE_UNAME-Linux}"')
    stub("bwrap", 'exit "${FAKE_BWRAP_RC-0}"')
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

    def version_lines(lines):
        return [line for line in lines if line[2:].startswith("Herdr ") and "server" not in line]

    versions = {version: run(FAKE_HERDR_VERSION=version) for version in ("herdr 0.8.2", "herdr 0.9.5", "herdr 0.10.0", "garbage")}
    check(version_lines(versions["herdr 0.8.2"][1]) == ["✓ Herdr 0.8.2 (protocol tested with 0.8.x and 0.9.x)"]
          and version_lines(versions["herdr 0.9.5"][1]) == ["✓ Herdr 0.9.5 (protocol tested with 0.8.x and 0.9.x)"],
          "herdr 0.8.2 and 0.9.5 show ✓")
    newer, newer_lines = versions["herdr 0.10.0"]
    check(len(version_lines(newer_lines)) == 1 and version_lines(newer_lines)[0].startswith("⚠ Herdr 0.10.0 is outside the tested 0.8.x and 0.9.x range")
          and failed_lines(newer_lines) == failed_lines(with_lines) and newer.returncode == with_codex.returncode,
          "herdr 0.10.0 shows ⚠ without ✗ and the exit code is unaffected")
    garbage_lines = version_lines(versions["garbage"][1])
    check(len(garbage_lines) == 1 and garbage_lines[0].startswith("⚠ Herdr version unknown"),
          "unparsable herdr version shows ⚠ unknown")
    (bin_dir / "herdr").rename(base / "herdr-parked")
    no_herdr, no_herdr_lines = run()
    check(not version_lines(no_herdr_lines) and any(line.startswith("✗ herdr on PATH") for line in no_herdr_lines),
          "herdr missing → no version line (and herdr on PATH stays ✗)")
    (base / "herdr-parked").rename(bin_dir / "herdr")

    # Sandbox for planner and reviewer: bubblewrap and socat on Linux, sandbox-exec on macOS.
    def sandbox_lines(lines):
        return [line for line in lines if "sandbox" in line.lower() or "bubblewrap" in line.lower()]
    sandbox_ready = sandbox_lines(with_lines)
    check(any(line.startswith("✓ bubblewrap and socat") for line in sandbox_ready)
          and any(line.startswith("✓ bubblewrap can create a sandbox") for line in sandbox_ready)
          and not any(line.startswith(("✗", "⚠")) for line in sandbox_ready),
          "Linux with bubblewrap and socat that can create a sandbox shows ✓")
    sandbox_results = []
    for tool in ("bwrap", "socat"):
        (bin_dir / tool).rename(base / f"{tool}-parked")
        result, lines = run()
        sandbox_results.append(result)
        check(any(line.startswith("✗ bubblewrap and socat") for line in lines) and result.returncode != 0
              and (tool != "bwrap" or not any("can create a sandbox" in line for line in lines)),
              f"Linux without {tool} → ✗ bubblewrap and socat, exit non-zero")
        (base / f"{tool}-parked").rename(bin_dir / tool)
    blocked, blocked_lines = run(FAKE_BWRAP_RC="1")
    sandbox_results.append(blocked)
    check(any(line.startswith("✗ bubblewrap can create a sandbox") and "user namespaces" in line for line in blocked_lines)
          and blocked.returncode != 0,
          "bubblewrap that cannot create a sandbox (blocked user namespaces) → ✗")
    stub("sandbox-exec")
    macos, macos_lines = run(FAKE_UNAME="Darwin")
    (bin_dir / "sandbox-exec").unlink()
    macos_missing, macos_missing_lines = run(FAKE_UNAME="Darwin")
    other, other_lines = run(FAKE_UNAME="FreeBSD")
    sandbox_results += [macos, macos_missing, other]
    check(any(line.startswith("✓ sandbox-exec") for line in macos_lines)
          and not any("bubblewrap" in line for line in macos_lines)
          and failed_lines(macos_lines) == failed_lines(with_lines)
          and any(line.startswith("✗ sandbox-exec") for line in macos_missing_lines),
          "macOS: sandbox-exec ✓ when present, ✗ when missing; bubblewrap is not required")
    check(any(line.startswith("✗") and "FreeBSD" in line and "sandbox" in line.lower() for line in other_lines),
          "an OS without Claude Code's sandbox → ✗ naming it")
    settings = home / ".claude" / "settings.json"
    # Every user key that widens the roles' sandbox, as Claude Code 2.1.335 names them.
    widening_keys = ("sandbox.excludedCommands", "sandbox.filesystem.allowWrite", "sandbox.network.allowedDomains",
                     "sandbox.network.allowAllUnixSockets", "sandbox.network.allowUnixSockets",
                     "sandbox.network.allowLocalBinding", "sandbox.enableWeakerNestedSandbox",
                     "sandbox.network.httpProxyPort", "sandbox.network.socksProxyPort", "permissions.additionalDirectories",
                     # Lets Bash drop the read-only binds behind denyWrite (Linux), or weakens macOS isolation.
                     "sandbox.allowNestedUserNamespaces", "sandbox.enableWeakerNetworkIsolation",
                     "sandbox.network.allowMachLookup")
    settings.write_text(json.dumps({"sandbox": {"excludedCommands": ["docker *"], "filesystem": {"allowWrite": ["/srv"]},
                                                "enableWeakerNestedSandbox": True, "allowNestedUserNamespaces": True,
                                                "enableWeakerNetworkIsolation": True,
                                                "network": {"allowedDomains": ["example.com"], "allowAllUnixSockets": True,
                                                            "allowUnixSockets": ["/var/run/docker.sock"],
                                                            "allowLocalBinding": True, "httpProxyPort": 8080,
                                                            "socksProxyPort": 1080, "allowMachLookup": ["com.example.*"]}},
                                    "permissions": {"additionalDirectories": ["/srv"]}}))
    widened, widened_lines = run()
    settings.write_text("{not json")
    broken, broken_lines = run()
    settings.unlink()
    sandbox_results += [widened, broken]
    check(any(line.startswith("⚠") and all(key in line for key in widening_keys) for line in widened_lines)
          and failed_lines(widened_lines) == failed_lines(with_lines) and widened.returncode == with_codex.returncode
          and not any(line.startswith("⚠") and "settings.json" in line for line in with_lines),
          "user settings that widen every sandbox (all thirteen keys) → ⚠ naming each key, exit code unaffected")
    single = {}
    for key in widening_keys:
        value = {"enableWeakerNestedSandbox": True, "allowAllUnixSockets": True, "allowLocalBinding": True,
                 "httpProxyPort": 8080, "socksProxyPort": 1080, "allowNestedUserNamespaces": True,
                 "enableWeakerNetworkIsolation": True}.get(key.rsplit(".", 1)[1], ["/srv"])
        nested = value
        for part in reversed(key.split(".")):
            nested = {part: nested}
        settings.write_text(json.dumps(nested))
        result, lines = run()
        single[key] = any(line.startswith("⚠") and key in line for line in lines)
    settings.unlink()
    check(all(single.values()), "each widening key alone → ⚠: " + ", ".join(k for k, ok in single.items() if not ok))

    results = (without, with_codex, without_claude, no_herdr, *(result for result, _ in versions.values()), *sandbox_results)
    check(all((result.returncode != 0) == bool(failed_lines(result.stdout.splitlines())) for result in results),
          "exit code is non-zero iff a ✗ line exists")

if failures:
    sys.exit(1)
print("test-check-setup: all checks pass")
PY
