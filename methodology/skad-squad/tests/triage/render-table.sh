#!/usr/bin/env bash
# Prints triage-cases.md from cases.json. Regenerate with:
#   bash methodology/skad-squad/tests/triage/render-table.sh > methodology/skad-squad/tests/triage-cases.md
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cat <<'MD'
# Triage cases

Generated from [cases.json](triage/cases.json) by `triage/render-table.sh`; do not
edit by hand. All cases use verification-before-completion. Repo skills can
replace equivalent practices. Each case is a concrete request against a small
fixture repo; run them live with `make eval` (see the
[module README](../README.md#validation)). The live run checks triage only: it
dispatches no roles.

| Case | Assignment and explicit conditions | Level and literal reason | Roles | Additional skills | Expected evidence |
|---|---|---|---|---|---|
MD
jq -r '.cases[] | "| `\(.id)` | \(.assignment) | \(.level): \(.reason) | \(.roles_text) | \(.skills_text) | \(.evidence) |"' \
  "$here/cases.json"
