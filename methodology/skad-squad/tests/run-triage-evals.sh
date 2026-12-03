#!/usr/bin/env bash
# Opt-in live triage evals: runs each case of triage/cases.json through a headless
# `claude -p` in a temp copy of triage/fixture holding this checkout's skad-squad skill,
# then grades the stream with triage/grade.sh. Needs a logged-in claude and Superpowers;
# costs money; not in CI. Usage: run-triage-evals.sh [case-id …]
# Env: SKAD_EVAL_MODEL (sonnet), SKAD_EVAL_BUDGET_USD (0.50 per run), SKAD_EVAL_REPEAT (1),
#      SKAD_EVAL_SUPERPOWERS_DIR, SKAD_EVAL_OUT_DIR. Exit 0 all pass, 1 any fail, 2 setup error.
# Bash 3.2 compatible: no associative arrays, mapfile or ${x,,}; ids never contain spaces.
set -euo pipefail
set -f

here=$(cd "$(dirname "$0")" && pwd)
module=$(cd "$here/.." && pwd)
triage=$here/triage
cases=$triage/cases.json

die() {
  echo "run-triage-evals: $*" >&2
  exit 2
}

for tool in claude jq git; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found on PATH"
done
jq -e '.cases | type == "array" and length > 0 and all(.[]; (.id | type == "string") and (.request | type == "string"))' \
  "$cases" >/dev/null 2>&1 || die "invalid cases file: $cases"

model=${SKAD_EVAL_MODEL:-sonnet}
budget=${SKAD_EVAL_BUDGET_USD:-0.50}
repeat=${SKAD_EVAL_REPEAT:-1}
case "$repeat" in
  '' | *[!0-9]* | 0*) die "SKAD_EVAL_REPEAT must be a positive integer, got '$repeat'" ;;
esac

# Superpowers stays invokable through --plugin-dir; the installed list is only read.
superpowers=${SKAD_EVAL_SUPERPOWERS_DIR:-}
if [ -z "$superpowers" ] && [ -r "$HOME/.claude/plugins/installed_plugins.json" ]; then
  superpowers=$(jq -r '[.plugins // {} | to_entries[] | select(.key | startswith("superpowers@"))
    | .value[0].installPath // empty] | first // empty' "$HOME/.claude/plugins/installed_plugins.json" 2>/dev/null || true)
fi
if [ -z "$superpowers" ] || [ ! -f "$superpowers/skills/brainstorming/SKILL.md" ]; then
  die "Superpowers not found${superpowers:+ at $superpowers}; install it or set SKAD_EVAL_SUPERPOWERS_DIR to its plugin dir"
fi

all_ids=$(jq -r '.cases[].id' "$cases")
if [ "$#" -gt 0 ]; then
  for id in "$@"; do
    printf '%s\n' "$all_ids" | grep -qxF -- "$id" || die "unknown case: $id"
  done
  ids="$*"
else
  ids=$(printf '%s ' $all_ids)
fi

out=${SKAD_EVAL_OUT_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/skad-squad/triage-evals/$(date -u +%Y%m%dT%H%M%SZ)}
mkdir -p "$out"
out=$(cd "$out" && pwd -P)
printf 'id\trepeat\tverdict\tlevel\tmodel\tcost\n' >"$out/summary.tsv"

header=$(cat "$triage/prompt.txt")
schema=$(jq -c . "$triage/output-schema.json")
work=
trap 'if [ -n "$work" ]; then rm -rf "$work"; fi' EXIT

# A fresh fixture repo per run, with a copy (not a symlink) of the working-copy skill.
make_fixture() {
  work=$(mktemp -d "${TMPDIR:-/tmp}/skad-triage-eval.XXXXXX")
  work=$(cd "$work" && pwd -P)
  cp -R "$triage/fixture/." "$work/"
  mkdir -p "$work/.claude/skills"
  cp -R "$module/skills/skad-squad" "$work/.claude/skills/"
  (
    cd "$work"
    git -c init.defaultBranch=main init -q
    git add -A
    git -c user.name=skad-eval -c user.email=skad-eval -c commit.gpgsign=false \
      -c core.hooksPath=/dev/null commit -q -m "Triage eval fixture"
  )
}

failed=0
for id in $ids; do
  request=$(jq -r --arg id "$id" '.cases[] | select(.id == $id) | .request' "$cases")
  context=$(jq -r --arg id "$id" '.cases[] | select(.id == $id) | .context // empty' "$cases")
  prompt=$header
  if [ -n "$context" ]; then
    prompt="$prompt

Context: $context"
  fi
  prompt="$prompt

Request: $request"

  passed=0
  r=1
  while [ "$r" -le "$repeat" ]; do
    make_fixture
    stream=$out/$id.$r.jsonl
    # No --bare: it disables the OAuth login. Project sources only: the user's skills,
    # settings and CLAUDE.md stay out, so the fixture's skill copy is the one that loads.
    (
      cd "$work"
      claude -p "$prompt" --model "$model" --max-budget-usd "$budget" \
        --output-format stream-json --verbose --no-session-persistence \
        --setting-sources project --settings '{"autoMemoryEnabled":false}' \
        --plugin-dir "$superpowers" --strict-mcp-config --tools Read,Glob,Grep,Skill \
        --json-schema "$schema" </dev/null >"$stream" 2>"$out/$id.$r.err"
    ) || true
    status=0
    graded=$(bash "$triage/grade.sh" "$cases" "$id" "$stream" "$work/.claude/skills/skad-squad") || status=$?
    [ "$status" -le 1 ] || die "grader error on $stream: $graded"
    verdict=$(printf '%s\n' "$graded" | sed -n 1p)
    cost=$(printf '%s\n' "$graded" | sed -n 's/^cost=//p')
    level=$(jq -rs '[.[] | select(.type == "result") | .structured_output.level // empty] | last // "-"' "$stream" 2>/dev/null || echo -)
    run_model=$(jq -rs '[.[] | select(.type == "system" and .subtype == "init") | .model // empty] | first // "-"' "$stream" 2>/dev/null || echo -)
    if [ "$repeat" -gt 1 ]; then
      echo "  [$r/$repeat] $verdict"
    else
      echo "  $verdict"
    fi
    if [ "$status" -eq 0 ]; then
      passed=$((passed + 1))
      word=PASS
    else
      word=FAIL
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$r" "$word" "$level" "$run_model" "${cost:-0}" >>"$out/summary.tsv"
    rm -rf "$work"
    work=
    r=$((r + 1))
  done
  if [ "$passed" -eq "$repeat" ]; then
    echo "PASS $id ($passed/$repeat)"
  else
    echo "FAIL $id ($passed/$repeat)"
    failed=1
  fi
done

total=$(awk -F '\t' 'NR > 1 { sum += $6 } END { printf "%.4f", sum }' "$out/summary.tsv")
echo "Out: $out · total cost \$$total (model $model)"
exit "$failed"
