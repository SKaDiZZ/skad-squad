# Toolkit entry point. Tool-specific build settings live with each tool.
.DEFAULT_GOAL := build
HOOK_ME_UP_TARGETS := build test app vsix dist signing-check selftest format lint logo install-dry-run install uninstall test-install plugin-check editor-extension-check clean
.PHONY: $(HOOK_ME_UP_TARGETS) marketplace-check guides
RECORDINGS ?= $(HOME)/Desktop

$(HOOK_ME_UP_TARGETS):
	$(MAKE) -C tools/hook-me-up $@

marketplace-check:
	./scripts/check-marketplace.sh

# Guide videos for every module with docs/guides/*.json (recordings are never committed).
guides:
	python3 scripts/guide-video/render.py --recordings "$(RECORDINGS)" $(wildcard tools/*/docs/guides/*.json methodology/*/docs/guides/*.json)
