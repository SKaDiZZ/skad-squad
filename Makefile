# Toolkit entry point: methodology checks and shared helpers.
.DEFAULT_GOAL := test
.PHONY: test guides
RECORDINGS ?= $(HOME)/Desktop

# The methodology's own tests; installer and checker tests use a fake HOME.
test:
	bash methodology/skad-squad/tests/check-roles.sh
	bash methodology/skad-squad/tests/test-install.sh
	bash methodology/skad-squad/tests/test-squad.sh
	bash methodology/skad-squad/tests/test-check-setup.sh

# Guide videos for every module with docs/guides/*.json (recordings are never committed).
GUIDE_SPECS := $(wildcard methodology/*/docs/guides/*.json)
guides:
	@if [ -z "$(strip $(GUIDE_SPECS))" ]; then \
		echo "guides: no guide specs (<module>/docs/guides/*.json); nothing to render"; \
	else \
		python3 scripts/guide-video/render.py --recordings "$(RECORDINGS)" $(GUIDE_SPECS); \
	fi
