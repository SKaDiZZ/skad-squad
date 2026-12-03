#!/usr/bin/env bash
# Grades one headless triage run (claude -p stream-json) against its case in cases.json.
# Usage: grade.sh <cases.json> <case-id> <stream.jsonl> <expected-skill-dir>
# Prints "PASS <id>" or "FAIL <id>: <reason; reason…>", then "cost=<usd>".
# Exit 0 pass, 1 fail, 2 usage error or unknown case. Bash 3.2 + jq; no network.
set -uo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: grade.sh <cases.json> <case-id> <stream.jsonl> <expected-skill-dir>" >&2
  exit 2
fi
cases=$1 id=$2 stream=$3 skill_dir=$4

case_json=$(jq -ce --arg id "$id" '.cases[] | select(.id == $id)' "$cases" 2>/dev/null) || {
  echo "grade.sh: unknown case: $id (in $cases)" >&2
  exit 2
}
if [ ! -r "$stream" ] || [ -d "$stream" ]; then
  printf 'FAIL %s: stream format: cannot read %s\ncost=0\n' "$id" "$stream"
  exit 1
fi
if ! jq -se 'length >= 0' "$stream" >/dev/null 2>&1; then
  printf 'FAIL %s: stream format: invalid JSON in %s\ncost=0\n' "$id" "$stream"
  exit 1
fi

# One jq pass over the slurped stream yields {reasons: [...], cost: n}.
graded=$(jq -sc --argjson case "$case_json" --arg dir "$skill_dir" --arg file "$stream" '
  def norm: ascii_downcase | sub("^\\s+"; "") | sub("\\s+$"; "") | sub("^.*:"; "");
  def skillnames: map(norm) | map(select(. != "verification-before-completion")) | unique;
  def roleset: map(ascii_downcase | sub("^\\s+"; "") | sub("\\s+$"; ""))
    | map(select(. != "coordinator")) | unique;
  def list: "[" + join(",") + "]";
  def validskill: (.input | type) == "object" and (.input.skill | type) == "string" and (.input.skill | test("\\S"));
  def toolcalls($name): [.[] | select(.type == "assistant") | .message.content[]?
    | select(type == "object" and .type == "tool_use" and .name == $name)];
  def basedirs: [.[] | select(.type == "user") | .message.content
    | if type == "string" then [{type: "text", text: .}] else (. // []) end | .[]
    | select(type == "object" and .type == "text") | .text
    | capture("^Base directory for this skill: (?<d>[^\n]*)") | .d];

  (map(select(.type == "system" and .subtype == "init")) | first) as $init
  | (map(select(.type == "result")) | last) as $result
  | ($result.structured_output // null) as $out
  | basedirs as $dirs
  | toolcalls("Skill") as $skillcalls
  # Called skills: Skill tool_use inputs plus every loaded skill base dir (.../skills/<name>).
  | ([$skillcalls[] | select(validskill) | .input.skill | norm]
      + [$dirs[] | capture("/skills/(?<n>[^/]+)/?$") | .n | norm]
      | map(select(. != "skad-squad" and . != "using-superpowers")) | unique) as $called
  | (($case.forbidden_skills // []) | map(norm)) as $forbidden
  | [
      (if $init == null then "stream format: no init event in \($file)" else empty end),
      (if ($skillcalls | map(select(validskill | not)) | length) > 0
       then "stream format: Skill call without input.skill in \($file)" else empty end),
      (if $result == null then "stream format: no result event in \($file)"
       elif $result.subtype != "success" then "run ended: \($result.subtype)"
       elif $out == null then "run ended: no structured_output"
       else empty end),
      (if ($dirs | index($dir)) == null then
         "provenance: skad-squad loaded from \(($dirs | map(select(endswith("/skad-squad"))) | if length == 0 then "nowhere" else join(", ") end)), expected \($dir)"
       else
         ($dirs | map(select(endswith("/skad-squad") and . != $dir)) | unique | .[]
           | "provenance: another skad-squad copy loaded from \(.)")
       end),
      (if $init != null then
         (($init.skills // []) | map(select(. == "skad-squad")) | length) as $n
         | (if $n != 1 then "provenance: init lists skad-squad \($n) times" else empty end),
           (if (($init.skills // []) | index("superpowers:brainstorming")) == null
            then "provenance: init skills lack superpowers:brainstorming" else empty end),
           (($init.tools // []) - ["Read", "Glob", "Grep", "Skill", "StructuredOutput"]
            | if length > 0 then "tools: not allowed: \(join(", "))" else empty end)
       else empty end),
      (if $out != null then
         (if $out.level != $case.level then "level: expected \($case.level), got \($out.level)" else empty end),
         ((($case.roles | roleset) as $want | (($out.roles // []) | roleset) as $got
           | if $want != $got then "roles: expected \($want | list), got \($got | list)" else empty end)),
         ((($case.required_skills | skillnames) - (($out.skills // []) | skillnames))
           | if length > 0 then "required skills missing: \(join(", "))" else empty end),
         ((($out.skills // []) | skillnames) as $stated | $forbidden | map(select(. as $f | $stated | index($f)))
           | unique | if length > 0 then "forbidden skill stated: \(join(", "))" else empty end)
       else empty end),
      ($forbidden | map(select(. as $f | $called | index($f))) | unique
        | if length > 0 then "forbidden Skill call: \(join(", "))" else empty end)
    ] as $reasons
  | {reasons: $reasons, cost: ($result.total_cost_usd // 0)}
' "$stream" 2>&1) || {
  printf 'FAIL %s: stream format: unexpected event shape in %s (%s)\ncost=0\n' "$id" "$stream" "$graded"
  exit 1
}

cost=$(printf '%s' "$graded" | jq -r '.cost')
if [ "$(printf '%s' "$graded" | jq '.reasons | length')" -eq 0 ]; then
  printf 'PASS %s\ncost=%s\n' "$id" "$cost"
  exit 0
fi
printf 'FAIL %s: %s\ncost=%s\n' "$id" "$(printf '%s' "$graded" | jq -r '.reasons | join("; ")')" "$cost"
exit 1
