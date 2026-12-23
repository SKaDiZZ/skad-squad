# Toolkit entry point: methodology checks and shared helpers.
.DEFAULT_GOAL := test
.PHONY: test guides eval skad-squad-sandbox-live
RECORDINGS ?= $(HOME)/Desktop

# The methodology's own tests; installer and checker tests use a fake HOME. SUITES is split on spaces
# (overridden only by check-roles' own check). The suites are independent, so they run at the same time;
# results print in SUITES order once all have ended. Quiet by default: each suite's FAIL/SKIP lines, then
# its last (summary) line once, or on failure everything but PASS lines. `make test VERBOSE=1` prints
# everything. Every suite runs even when another fails; any failure makes the target fail.
SUITES = $(addprefix methodology/skad-squad/tests/,check-roles.sh test-install.sh test-squad.sh \
	test-check-setup.sh test-triage-evals.sh)
VERBOSE ?=
test:
	@logs=$$(mktemp -d) || exit 1; trap 'rm -rf "$$logs"' EXIT; trap 'exit 130' INT TERM; \
	n=0; for s in $(SUITES); do \
		n=$$((n + 1)); \
		{ rc=0; bash "$$s" >"$$logs/$$n.out" 2>&1 || rc=$$?; echo "$$rc" >"$$logs/$$n.rc"; } & \
	done; wait; \
	failed=0; n=0; for s in $(SUITES); do \
		n=$$((n + 1)); out=$$logs/$$n.out; rc=$$(cat "$$logs/$$n.rc" 2>/dev/null || echo 1); \
		if [ -n "$(VERBOSE)" ]; then \
			echo "bash $$s"; cat "$$out"; \
		elif [ "$$rc" -eq 0 ]; then \
			sed '$$d' "$$out" | grep -E '^(FAIL|SKIP) ' || true; \
			tail -n 1 "$$out"; \
		else \
			grep -vE '^PASS ' "$$out" || true; \
		fi; \
		if [ "$$rc" -ne 0 ]; then echo "make test: $$s failed (exit $$rc)"; failed=1; fi; \
	done; exit $$failed

# Opt-in live triage evals: needs a logged-in claude and Superpowers; costs money; not in CI.
# Pick cases with CASES="n0-typo n2-endpoint".
eval:
	bash methodology/skad-squad/tests/run-triage-evals.sh $(CASES)

# Opt-in: the planner/reviewer sandbox with a real, logged-in Claude Code (Haiku, at most $0.30).
skad-squad-sandbox-live:
	SKAD_SQUAD_LIVE_SANDBOX=1 bash methodology/skad-squad/tests/test-sandbox-live.sh

# Guide videos for every module with docs/guides/*.json (recordings are never committed).
GUIDE_SPECS := $(wildcard methodology/*/docs/guides/*.json)
guides:
	@if [ -z "$(strip $(GUIDE_SPECS))" ]; then \
		echo "guides: no guide specs (<module>/docs/guides/*.json); nothing to render"; \
	else \
		python3 scripts/guide-video/render.py --recordings "$(RECORDINGS)" $(GUIDE_SPECS); \
	fi
