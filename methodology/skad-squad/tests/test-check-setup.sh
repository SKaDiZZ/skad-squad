#!/usr/bin/env bash
# The setup checker with stub tools and a fake HOME; never reads real configuration.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
python3 -B - "$repo" <<'PY'
import json
import os
from pathlib import Path
import shutil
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

    # Fake /proc: plain Linux unless a test writes a WSL kernel release.
    def fake_proc(name, release):
        root = base / "proc" / name
        (root / "sys/kernel").mkdir(parents=True)
        (root / "sys/kernel/osrelease").write_text(release + "\n")
        (root / "version").write_text("Linux version " + release + " (gcc) #1 SMP\n")
        return str(root)
    plain_proc = fake_proc("linux", "6.8.0-45-generic")

    def run(script=checker, user_home=home, command=None, **extra_env):
        env = dict(os.environ, HOME=str(user_home), PATH=str(bin_dir), SKAD_SQUAD_PROC=plain_proc)
        env.update(extra_env)
        result = subprocess.run(command or ["/bin/bash", str(script)], env=env, text=True, capture_output=True, timeout=60)
        assert "Traceback" not in result.stderr, result.stderr
        return result, result.stdout.splitlines()

    def failed_lines(lines):
        return [line for line in lines if line.startswith("✗")]

    without, without_lines = run()
    check(any(line.startswith("⚠ codex on PATH") for line in without_lines)
          and any(line.startswith("⚠ Superpowers files detectable for codex") for line in without_lines)
          and not any("codex" in line.lower() and "links" not in line.lower()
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
          and [line for line in failed_lines(with_lines) if not line.startswith("✗ Precedence in ~/.codex/AGENTS.md")]
          == failed_lines(without_lines),
          "codex stub and Codex Superpowers cache present show ✓; only the Codex precedence line depends on codex")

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

    # herdr-app: with its hc command on PATH, Herdr is optional. Only `hc --version` may run, because other
    # commands can start a stopped core; the stub records every call.
    hc_log = base / "hc-calls"
    def hc_lines(lines):
        return [line for line in lines if line[2:].startswith("hc ")]
    def herdr_missing(lines):
        return [line for line in lines if line[2:].startswith(("herdr on PATH", "Herdr server"))]
    check(not hc_lines(with_lines) and not hc_lines(no_herdr_lines) and not any("herdr-app" in line for line in no_herdr_lines)
          and [line[0] for line in herdr_missing(no_herdr_lines)] == ["✗", "✗"],
          "without hc no line mentions it, and a missing herdr is ✗ (command and server)")
    stub("hc", 'printf "%s\\n" "$*" >>"$HC_LOG"\n[ "$1" = --version ] || exit 1\nprintf "%s\\n" "${FAKE_HC_VERSION-hc 0.1.23}"')
    def run_hc(**extra_env):
        return run(HC_LOG=str(hc_log), **extra_env)
    both, both_lines = run_hc()
    check(hc_lines(both_lines) == ["✓ hc 0.1.23 (herdr-app, preview; protocol tested with 0.1.x)"]
          and [line for line in both_lines if line not in hc_lines(both_lines)] == with_lines
          and both.returncode == with_codex.returncode,
          "hc 0.1.23 beside a running herdr adds one ✓ line and changes nothing else")
    hc_versions = {version: run_hc(FAKE_HC_VERSION=version) for version in ("hc 0.2.0", "garbage")}
    check(all(len(hc_lines(lines)) == 1 and hc_lines(lines)[0].startswith(start) and failed_lines(lines) == failed_lines(with_lines)
              for (_, lines), start in zip(hc_versions.values(), ("⚠ hc 0.2.0 is outside the tested 0.1.x range", "⚠ hc version unknown"))),
          "another or unreadable hc version shows ⚠ without ✗")
    (bin_dir / "herdr").rename(base / "herdr-parked")
    hc_only, hc_only_lines = run_hc()
    stub("herdr", "exit 1")
    hc_stopped, hc_stopped_lines = run_hc()
    (bin_dir / "hc").unlink()
    stopped, stopped_lines = run()
    # Only herdr-app's hc counts: it must succeed and print `hc <version>`.
    wrong_hc = {}
    for kind, body in (("another program", "echo 'othertool_cli 0.1.7'"), ("a name that ends in hc", "echo 'xhc 0.1.23'"),
                       ("no version", "echo hc"), ("a failing command", "echo 'hc 0.1.23'; exit 2"),
                       ("undecodable output", "printf 'hc 0.1.23 \\377\\376\\n'")):
        stub("hc", body)
        wrong_hc[kind] = run()
    (bin_dir / "hc").unlink()
    (base / "herdr-parked").rename(bin_dir / "herdr")
    check([line[0] for line in herdr_missing(hc_only_lines)] == ["⚠", "⚠"]
          and all("Optional" in line for line in herdr_missing(hc_only_lines))
          and failed_lines(hc_only_lines) == failed_lines(with_lines),
          "hc without herdr → ⚠ optional for the command and the server, no ✗")
    check([line[0] for line in herdr_missing(hc_stopped_lines)] == ["✓", "⚠"]
          and failed_lines(hc_stopped_lines) == failed_lines(with_lines)
          and [line[0] for line in herdr_missing(stopped_lines)] == ["✓", "✗"],
          "a stopped Herdr server is ⚠ with hc and ✗ without it")
    for kind, (result, lines) in wrong_hc.items():
        check([line for line in lines if line not in hc_lines(lines)] == stopped_lines
              and [line[0] for line in hc_lines(lines)] == ["⚠"] and result.returncode == stopped.returncode == 1,
              f"hc on PATH ({kind}) counts as absent: one ⚠, and a stopped Herdr server stays ✗")
    check(set(hc_log.read_text().splitlines()) == {"--version"}, "the checker runs only `hc --version`")
    hc_results = [both, hc_only, hc_stopped, stopped, *(result for result, _ in wrong_hc.values()), *(result for result, _ in hc_versions.values())]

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
    # WSL: WSL2 runs the Linux sandbox; WSL1 cannot; a checkout on a Windows drive only warns.
    def wsl_lines(lines):
        return [line for line in lines if "WSL" in line or "/mnt/" in line]
    check(not wsl_lines(with_lines), "plain Linux shows no WSL line")
    wsl2, wsl2_lines = run(SKAD_SQUAD_PROC=fake_proc("wsl2", "5.15.153.1-microsoft-standard-WSL2"))
    check(any(line.startswith("✓") and "WSL2" in line for line in wsl2_lines)
          and any(line.startswith("✓ bubblewrap can create a sandbox") for line in wsl2_lines)
          and failed_lines(wsl2_lines) == failed_lines(with_lines) and wsl2.returncode == with_codex.returncode,
          "WSL2 → ✓ naming WSL2 and the Linux sandbox checks still apply")
    wsl2_blocked, wsl2_blocked_lines = run(SKAD_SQUAD_PROC=fake_proc("wsl2-blocked", "5.15.153.1-microsoft-standard-WSL2"),
                                           FAKE_BWRAP_RC="1")
    check(any(line.startswith("✗ bubblewrap can create a sandbox") for line in wsl2_blocked_lines)
          and wsl2_blocked.returncode != 0,
          "WSL2 with a bubblewrap that cannot create a sandbox → ✗ as on Linux")
    wsl1_proc = fake_proc("wsl1", "4.4.0-19041-Microsoft")
    wsl1, wsl1_lines = run(SKAD_SQUAD_PROC=wsl1_proc)
    check(any(line.startswith("✗ ") and "WSL1 cannot run the sandbox for planner and reviewer" in line
              and "wsl --set-version <distro> 2" in line for line in wsl1_lines)
          and wsl1.returncode != 0 and not any("WSL2" in line and line.startswith("✓") for line in wsl1_lines),
          "WSL1 → ✗ asking to upgrade to WSL2, exit non-zero")
    # The installed checkout under a Windows drive (a dangling link resolves to the path as written).
    windows_checkout = "/mnt/c/src/skad-squad"
    codex_link = home / ".codex/skills/skad-squad"
    codex_link.parent.mkdir(parents=True, exist_ok=True)
    codex_link.symlink_to(windows_checkout + "/methodology/skad-squad/skills/skad-squad")
    mnt_wsl, mnt_wsl_lines = run(SKAD_SQUAD_PROC=fake_proc("wsl2-mnt", "5.15.153.1-microsoft-standard-WSL2"))
    mnt_linux, mnt_linux_lines = run()
    codex_link.unlink()
    check(any(line.startswith("⚠") and windows_checkout in line and "Linux filesystem" in line for line in mnt_wsl_lines)
          and failed_lines(mnt_wsl_lines) == failed_lines(wsl2_lines) and mnt_wsl.returncode == wsl2.returncode,
          "WSL checkout under /mnt/c → ⚠ to keep it in the Linux filesystem, exit code unaffected")
    check(not any(line.startswith("⚠") and "/mnt/" in line for line in mnt_linux_lines),
          "plain Linux with a checkout under /mnt/c shows no WSL warning")
    # Without a script file ($0 is "bash" when piped, or any name with bash -c), no path is derived from $0.
    phantom = windows_checkout + "/scripts/check-setup.sh"
    wsl2_proc = fake_proc("wsl2-phantom", "5.15.153.1-microsoft-standard-WSL2")
    no_file, no_file_lines = run(command=["/bin/bash", "-c", checker.read_text(), phantom], SKAD_SQUAD_PROC=wsl2_proc)
    check(not any("/mnt/" in line for line in no_file_lines)
          and failed_lines(no_file_lines) == failed_lines(wsl2_lines) and no_file.returncode == wsl2.returncode,
          "WSL with $0 not an existing file (bash -c, stdin) → no checkout warning derived from $0")
    piped = subprocess.run(["/bin/bash"], input=checker.read_text(), env=dict(os.environ, HOME=str(home), PATH=str(bin_dir),
                           SKAD_SQUAD_PROC=wsl2_proc), text=True, capture_output=True, timeout=60, cwd=str(base))
    check("Traceback" not in piped.stderr and failed_lines(piped.stdout.splitlines()) == failed_lines(wsl2_lines)
          and not any("Windows drive" in line for line in piped.stdout.splitlines()),
          "checker fed on stdin runs and adds no Windows-drive warning")
    sandbox_results += [wsl2, wsl2_blocked, wsl1, mnt_wsl, mnt_linux, no_file, piped]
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

    # Precedence lines in an otherwise ready setup, so the exit code depends on them alone. The checker rejects
    # checkouts in temporary folders, so this copy only drops that list.
    ready_home = base / "ready home"
    checkout = base / "checkout"
    (checkout / ".git").mkdir(parents=True)
    shutil.copytree(repo / "methodology/skad-squad", checkout / "methodology/skad-squad", ignore=shutil.ignore_patterns("tests"))
    package = checkout / "methodology/skad-squad"
    links = [(package / "skills/skad-squad", ready_home / runtime / "skills/skad-squad") for runtime in (".claude", ".codex")]
    for source, destination in (("agents", ".claude/agents"), ("codex/agents", ".config/skad-squad/.codex/agents"),
                                ("herdr/templates", ".config/skad-squad/templates")):
        links += [(path, ready_home / destination / path.name) for path in (package / source).iterdir()]
    for source, link in links:
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to(source)
    for runtime in (".claude", ".codex"):
        (ready_home / runtime / superpowers).parent.mkdir(parents=True)
        (ready_home / runtime / superpowers).write_text("stub")
    source_text = checker.read_text()
    temporary_list = [line for line in source_text.splitlines() if line.startswith("temporary = (")]
    assert len(temporary_list) == 1, temporary_list
    ready_checker = base / "check-setup-any-folder.sh"
    ready_checker.write_text(source_text.replace(temporary_list[0], "temporary = ()"))
    legacy = "For development work use the skad-squad skill; its triage decides which Superpowers skills apply."
    current = ("For development work use the skad-squad skill, unless the first message assigns a role; "
               "its triage decides which Superpowers skills apply.")
    contents = {"no file": None, "missing": "Other instructions\n", "outdated": legacy + "\n", "current": current + "\n"}
    precedence_results = []
    for codex in (False, True):
        if codex:
            stub("codex")
        else:
            (bin_dir / "codex").unlink()
        for changed, other_file in ((".codex/AGENTS.md", ".claude/CLAUDE.md"), (".claude/CLAUDE.md", ".codex/AGENTS.md")):
            (ready_home / other_file).write_text(contents["current"])
            for state, content in contents.items():
                (ready_home / changed).unlink(missing_ok=True)
                if content is not None:
                    (ready_home / changed).write_text(content)
                result, lines = run(ready_checker, ready_home)
                precedence_results.append(result)
                optional = changed == ".codex/AGENTS.md" and not codex
                mark = "✓" if state == "current" else "⚠" if optional else "✗"
                entry = next(line for line in lines if "Precedence in ~/" + changed in line)
                check(entry.startswith(mark) and "✓ Precedence in ~/" + other_file in lines
                      and ("Optional: only for Codex dispatch; " in entry) == (mark == "⚠")
                      and ("Outdated line: replace it" in entry) == (state == "outdated")
                      and failed_lines(lines) == ([entry] if mark == "✗" else [])
                      and result.returncode == (1 if mark == "✗" else 0),
                      f"{'with' if codex else 'without'} codex, {changed} {state} → {mark}, exit {1 if mark == '✗' else 0}")

    results = (without, with_codex, without_claude, no_herdr, *(result for result, _ in versions.values()), *sandbox_results,
               *precedence_results, *hc_results)
    check(all((result.returncode != 0) == bool(failed_lines(result.stdout.splitlines())) for result in results),
          "exit code is non-zero iff a ✗ line exists")

if failures:
    sys.exit(1)
print("test-check-setup: all checks pass")
PY
