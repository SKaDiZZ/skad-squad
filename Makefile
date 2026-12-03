# Toolkit entry point: methodology checks and shared helpers.
.DEFAULT_GOAL := test
.PHONY: test guides eval skad-squad-sandbox-live
RECORDINGS ?= $(HOME)/Desktop

# The methodology's own tests; installer and checker tests use a fake HOME. SUITES is split on spaces
# (overridden only by check-roles' own check). Quiet by default: each suite's FAIL/SKIP lines, then its
# last (summary) line once, or on failure everything but PASS lines; output is buffered per suite.
# `make test VERBOSE=1` streams everything. Stops at the first failing suite.
SUITES = $(addprefix methodology/skad-squad/tests/,check-roles.sh test-install.sh test-squad.sh \
	test-check-setup.sh test-triage-evals.sh)
VERBOSE ?=
test:
	@for s in $(SUITES); do \
		if [ -n "$(VERBOSE)" ]; then \
			echo "bash $$s"; bash "$$s" || exit $$?; \
		else \
			out=$$(bash "$$s" 2>&1); rc=$$?; \
			if [ $$rc -eq 0 ]; then \
				printf '%s\n' "$$out" | sed '$$d' | grep -E '^(FAIL|SKIP) ' || true; \
				printf '%s\n' "$$out" | tail -n 1; \
			else \
				printf '%s\n' "$$out" | grep -vE '^PASS ' || true; \
				echo "make test: $$s failed (exit $$rc)"; exit $$rc; \
			fi; \
		fi; \
	done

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
