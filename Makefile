# Reviewer and CI entry points. None of these targets contacts Proxmox,
# OpenBao or any other real infrastructure; `validate` downloads providers
# from the OpenTofu registry.

TOFU    ?= tofu
PYTHON  ?= python3
NODE    ?= node
MODULES := infrastructure/terraform/modules

.PHONY: help all test lint validate

help:
	@echo "make test      unit tests for installer scripts and repo conventions (python3, bash, jq, node)"
	@echo "make lint      tofu fmt, provider/image pinning, remote-exec safety, provisioner lint, shellcheck/tflint if installed"
	@echo "make validate  tofu init -backend=false + tofu validate for every module (needs OpenTofu, network for providers)"
	@echo "make all       lint + validate + test"

all: lint validate test

test:
	$(PYTHON) -m unittest discover -s tests

lint:
	$(TOFU) fmt -check -recursive $(MODULES)
	$(NODE) scripts/verify-provider-pinning.mjs
	$(NODE) scripts/verify-cloud-image-checksums.mjs
	$(NODE) scripts/verify-remote-exec-safety.mjs
	$(NODE) scripts/verify-backend-template.mjs
	$(PYTHON) scripts/lint-provisioners.py --deploy-only
	@if command -v shellcheck >/dev/null 2>&1; then \
	  find infrastructure scripts -name '*.sh' -print0 | xargs -0 shellcheck -S error; \
	else echo "shellcheck not installed; skipping (bash -n runs in make test)"; fi
	@if command -v tflint >/dev/null 2>&1; then \
	  tflint --chdir=$(MODULES) --recursive --config=$(CURDIR)/.tflint.hcl; \
	else echo "tflint not installed; skipping"; fi

validate:
	TOFU=$(TOFU) bash scripts/validate-terraform.sh
