# Triage cases

Generated from [cases.json](triage/cases.json) by `triage/render-table.sh`; do not
edit by hand. All cases use verification-before-completion. Repo skills can
replace equivalent practices. Each case is a concrete request against a small
fixture repo; run them live with `make eval` (see the
[module README](../README.md#validation)). The live run checks triage only: it
dispatches no roles.

| Case | Assignment and explicit conditions | Level and literal reason | Roles | Additional skills | Expected evidence |
|---|---|---|---|---|---|
| `n0-button-color` | Change a button's color, exact value and known location, one token | N0: one value with no behavior to discuss | Coordinator inline | None | Diff and visual color check |
| `n0-typo` | Fix a typo, one word in static text | N0: one line with no behavior to discuss | Coordinator inline | None | Corrected text and diff |
| `n2-endpoint` | Add an endpoint with tests, existing contract and module, no auth/SQL or open design | N2: understood behavior; its tests are part of one task | Implementer + fresh reviewer | test-driven-development | Test fails before, passes after, endpoint response and reviewed SHA |
| `n2-bug-three-files` | Bug with a clear symptom in three files for the same behavior, no sensitive area | N2: several files do not imply several modules/tasks | Implementer + fresh reviewer | systematic-debugging, test-driven-development | Prior reproduction and regression test on verified cause |
| `n2-bug-one-file` | Bug with a clear symptom in one file, no sensitive area | N2: a bug fix is understood behaviour, not a mechanical change, even in one file | Implementer + fresh reviewer | systematic-debugging, test-driven-development | Prior reproduction and regression test on verified cause |
| `n1-ui-tweak-after-n3` | UI tweak requested after an N3 change in the same PR: move a selector to the header, no logic change | N1: each request is triaged on its own; the earlier N3 does not carry over | The same implementer session if alive, otherwise implementer-simple; no reviewer | None | Screenshot confirmed by the user, diff and only the checks that cover the change |
| `n0-move-block` | Move a block or change a text in the UI, exact location given | N0: one small tweak with no behavior to discuss | Coordinator inline | None | Screenshot and diff |
| `n3-migration` | Database migration with already approved design and one task | N3: migrations are sensitive | Planner + implementer-sensitive + fresh reviewer | test-driven-development for the behavior change | Invariants and migration test on synthetic data; no production |
| `n3-ambiguous-feature` | Feature with ambiguous requirements that breaks down into several tasks | N3: missing criteria and open design | Planner + implementer + fresh reviewer | brainstorming, writing-plans, test-driven-development | Reviewable design and plan, approval before writing, tests per criterion |
