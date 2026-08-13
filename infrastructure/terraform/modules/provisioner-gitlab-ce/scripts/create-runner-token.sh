#!/bin/bash
set -euo pipefail

# Creates a new GitLab Runner authentication token via the GitLab Rails console.
# The token is printed to stdout so the orchestrator postDeploy hook can save it.

CONTAINER_NAME="gitlab-ce"
RUNNER_DESCRIPTION="${1:-homelab-orchestrator-runner}"
MAX_ATTEMPTS=30
WAIT_SECONDS=10

if ! podman ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
  echo "ERROR: GitLab CE container '${CONTAINER_NAME}' is not running" >&2
  exit 1
fi

# Wait for GitLab Rails to be ready
for attempt in $(seq 1 $MAX_ATTEMPTS); do
  if podman exec "${CONTAINER_NAME}" gitlab-rails runner -e production "puts 'ready'" >/dev/null 2>&1; then
    break
  fi
  echo "Waiting for GitLab Rails to be ready (attempt $attempt/$MAX_ATTEMPTS)..." >&2
  sleep $WAIT_SECONDS
done

# Create a new runner and print its authentication token.
# runner_type: instance_type = shared runner for all projects.
TOKEN=""
for attempt in $(seq 1 $MAX_ATTEMPTS); do
  TOKEN=$(podman exec "${CONTAINER_NAME}" gitlab-rails runner -e production "
    runner = Ci::Runner.create!(
      runner_type: 'instance_type',
      description: '${RUNNER_DESCRIPTION}',
      active: true,
      run_untagged: true,
      locked: false,
      access_level: 'not_protected'
    )
    puts runner.token
  " 2>/dev/null | tail -n 1)

  if [[ -n "$TOKEN" ]]; then
    break
  fi
  echo "Failed to create runner token (attempt $attempt/$MAX_ATTEMPTS), retrying..." >&2
  sleep $WAIT_SECONDS
done

if [[ -z "$TOKEN" ]]; then
  echo "ERROR: Failed to create runner token after $MAX_ATTEMPTS attempts" >&2
  exit 1
fi

echo "$TOKEN"
