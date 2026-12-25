SHELL := /usr/bin/env bash

.DEFAULT_GOAL := help

.PHONY: help test lint security release-smoke validate release-assets

help: ## Show available targets.
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_.-]+:.*?## / {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

test: ## Run Bats tests.
	@command -v bats >/dev/null || { echo "bats is required" >&2; exit 1; }
	bats tests

lint: ## Check shell formatting and static analysis.
	@command -v shfmt >/dev/null || { echo "shfmt is required" >&2; exit 1; }
	@command -v shellcheck >/dev/null || { echo "shellcheck is required" >&2; exit 1; }
	shfmt -d -i 2 -ci -bn bootstrap.sh lib scripts tests/*.sh tests/*.bash
	shfmt -ln bats -d -i 2 -ci -bn tests/*.bats
	shellcheck -x bootstrap.sh lib/*.sh scripts/*.sh tests/*.sh tests/*.bash

security: ## Check tracked content for prohibited secret material.
	./tests/no-secrets.sh

release-smoke: ## Build and smoke-test the standalone release artifact.
	@command -v shellcheck >/dev/null || { echo "shellcheck is required" >&2; exit 1; }
	./scripts/build-release.sh
	if [[ -x /bin/bash ]]; then /bin/bash -n dist/bootstrap.sh; else bash -n dist/bootstrap.sh; fi
	shellcheck dist/bootstrap.sh
	@set -euo pipefail; \
	tmp_dir="$$(mktemp -d)"; \
	trap 'rm -rf -- "$$tmp_dir"' EXIT; \
	mkdir -p "$$tmp_dir/home" "$$tmp_dir/tmp" "$$tmp_dir/linux-bin" "$$tmp_dir/intel-bin"; \
	printf '%s\n' '#!/bin/sh' 'case "$${1:-}" in' '  -m) echo arm64 ;;' '  *) echo Linux ;;' 'esac' > "$$tmp_dir/linux-bin/uname"; \
	printf '%s\n' '#!/bin/sh' 'case "$${1:-}" in' '  -s) echo Darwin ;;' '  -m) echo x86_64 ;;' '  *) echo Darwin ;;' 'esac' > "$$tmp_dir/intel-bin/uname"; \
	chmod +x "$$tmp_dir/linux-bin/uname" "$$tmp_dir/intel-bin/uname"; \
	if out="$$(env -i HOME="$$tmp_dir/home" TMPDIR="$$tmp_dir/tmp" PATH="$$tmp_dir/linux-bin:/usr/bin:/bin" MB_NONINTERACTIVE=1 ./dist/bootstrap.sh 2>&1)"; then \
		echo "macOS platform guard failed" >&2; \
		exit 1; \
	elif [[ "$$out" != *"macOS only"* ]]; then \
		echo "macOS platform guard returned unexpected output: $$out" >&2; \
		exit 1; \
	fi; \
	if out="$$(env -i HOME="$$tmp_dir/home" TMPDIR="$$tmp_dir/tmp" PATH="$$tmp_dir/intel-bin:/usr/bin:/bin" MB_NONINTERACTIVE=1 ./dist/bootstrap.sh 2>&1)"; then \
		echo "Apple silicon platform guard failed" >&2; \
		exit 1; \
	elif [[ "$$out" != *"Apple silicon"* ]]; then \
		echo "Apple silicon platform guard returned unexpected output: $$out" >&2; \
		exit 1; \
	fi

validate: lint test security release-smoke ## Run all repository checks.

release-assets: release-smoke ## Build the standalone script and its checksum.
	cd dist && shasum -a 256 bootstrap.sh > bootstrap.sh.sha256
	(cd dist && shasum -a 256 --check bootstrap.sh.sha256)
