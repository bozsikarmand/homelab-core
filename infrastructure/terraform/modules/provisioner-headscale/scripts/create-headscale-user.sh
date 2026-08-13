#!/bin/bash
# Create a Headscale user from environment variable with strict validation
set -euo pipefail

HEADSCALE_USER="${HEADSCALE_USER:-}"

if [[ -z "$HEADSCALE_USER" ]]; then
  echo "ERROR: HEADSCALE_USER environment variable is required" >&2
  exit 1
fi

if ! [[ "$HEADSCALE_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "ERROR: Invalid Headscale username: $HEADSCALE_USER" >&2
  exit 1
fi

/usr/local/bin/headscale users create "$HEADSCALE_USER" || echo "User $HEADSCALE_USER may already exist"
