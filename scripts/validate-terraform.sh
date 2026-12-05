#!/bin/bash
set -euo pipefail

# Local validation script for Terraform/OpenTofu modules.
# Mirrors the validate stage from .gitlab-ci.yml so developers can run
# checks before pushing.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MODULES_DIR="${REPO_ROOT}/infrastructure/terraform/modules"

# Validate every module directory so the list cannot drift out of sync with
# the repository (the old hardcoded list kept referencing deleted modules).
MODULES=()
while IFS= read -r dir; do
  MODULES+=("$(basename "$dir")")
done < <(find "${MODULES_DIR}" -mindepth 1 -maxdepth 1 -type d | sort)

# OpenTofu binary; override with TOFU=/path/to/tofu.
TOFU="${TOFU:-tofu}"
if ! command -v "${TOFU}" >/dev/null 2>&1; then
  echo "ERROR: '${TOFU}' not found. Install OpenTofu (https://opentofu.org/docs/intro/install/)."
  exit 1
fi

FAILURES=0

echo "==> Running tofu fmt -check"
if ! "${TOFU}" fmt -check -recursive "${MODULES_DIR}"; then
  echo "ERROR: terraform formatting check failed. Run 'tofu fmt -recursive ${MODULES_DIR}' to fix."
  FAILURES=$((FAILURES + 1))
else
  echo "    formatting OK"
fi

echo ""
echo "==> Running tofu validate per module"
for module in "${MODULES[@]}"; do
  module_path="${MODULES_DIR}/${module}"
  if [[ ! -d "${module_path}" ]]; then
    echo "WARNING: ${module_path} does not exist; skipping"
    continue
  fi
  echo "    validating ${module}"
  if ! (
    cd "${module_path}"
    # -lockfile=readonly: verify providers against the committed lock files
    # without rewriting them (newer tofu releases add extra hashes).
    "${TOFU}" init -backend=false -input=false -lockfile=readonly >/dev/null 2>&1
    "${TOFU}" validate -no-color
  ); then
    echo "ERROR: validation failed for ${module}"
    FAILURES=$((FAILURES + 1))
  fi
done

echo ""
if [[ ${FAILURES} -gt 0 ]]; then
  echo "==> Validation completed with ${FAILURES} failure(s)"
  exit 1
fi

echo "==> All validation checks passed"
