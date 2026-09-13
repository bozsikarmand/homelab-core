#!/bin/bash
# F-P4-010: GitLab Runner provisioning with least privilege and verification.
# - GitLab Runner package is installed from the vendor repository with GPG
#   verification enabled and a pinned VERSION.
# - Dependencies are installed from distribution repositories, not curl|bash.
# - The runner process runs as the unprivileged deploy user.
set -euo pipefail

GITLAB_URL="${GITLAB_URL:-}"
RUNNER_TOKEN_B64="${RUNNER_TOKEN_B64:-}"
DESCRIPTION="${DESCRIPTION:-homelab-orchestrator-runner}"
TAGS="${TAGS:-homelab,podman}"
DOCKER_IMAGE="${DOCKER_IMAGE:-alpine:3.21}"
PODMAN_SOCKET="${PODMAN_SOCKET:-/run/user/1000/podman/podman.sock}"
VERSION="${VERSION:-}"

# Strict input validators
validate_non_empty() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    echo "ERROR: $desc is required" >&2
    exit 1
  fi
}

validate_regex() {
  local val="$1" regex="$2" desc="$3"
  if [[ ! "$val" =~ $regex ]]; then
    echo "ERROR: Invalid $desc: $val" >&2
    exit 1
  fi
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_description() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9 _.-]+$' "$desc"
}

validate_tags() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9_.,:-]+$' "$desc"
}

validate_image() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_path() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^/[a-zA-Z0-9_./-]+$' "$desc"
}

validate_version_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_url "$GITLAB_URL" "GitLab URL"
validate_description "$DESCRIPTION" "Runner description"
validate_tags "$TAGS" "Runner tags"
validate_image "$DOCKER_IMAGE" "Docker default image"
validate_path "$PODMAN_SOCKET" "Podman socket path"
validate_version_optional "$VERSION" "GitLab Runner version"
validate_non_empty "$VERSION" "GitLab Runner version (set VERSION to a pinned release)"
validate_non_empty "$RUNNER_TOKEN_B64" "Runner token (base64)"

# Decode secret input safely
RUNNER_TOKEN=$(printf '%s' "$RUNNER_TOKEN_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode runner token" >&2
  exit 1
}

validate_non_empty "$RUNNER_TOKEN" "Decoded runner token"

# Detect OS
if [[ -f /etc/os-release ]]; then
  source /etc/os-release
else
  echo "ERROR: Cannot detect OS"
  exit 1
fi

install_deps() {
  echo "Installing dependencies..."
  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9
    dnf install -y podman podman-compose firewalld curl jq git
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    apt-get update
    apt-get install -y podman podman-compose firewalld curl jq git
  else
    echo "ERROR: Unsupported OS: $ID"
    exit 1
  fi
}

install_gitlab_runner() {
  echo "Installing GitLab Runner ${VERSION}..."

  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    cat > /etc/yum.repos.d/runner_gitlab-runner.repo <<EOF
[runner_gitlab-runner]
name=runner_gitlab-runner
baseurl=https://packages.gitlab.com/runner/gitlab-runner/el/\$releasever/\$basearch
repo_gpgcheck=1
gpgcheck=1
enabled=1
gpgkey=https://packages.gitlab.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
EOF
    dnf install -y "gitlab-runner-${VERSION}"
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://packages.gitlab.com/gpg.key | gpg --dearmor -o /etc/apt/keyrings/runner_gitlab-runner.gpg
    echo "deb [signed-by=/etc/apt/keyrings/runner_gitlab-runner.gpg] https://packages.gitlab.com/runner/gitlab-runner/${ID}/ $(lsb_release -cs) main" > /etc/apt/sources.list.d/runner_gitlab-runner.list
    apt-get update
    apt-get install -y "gitlab-runner=${VERSION}"
  fi
}

configure_podman_socket() {
  echo "Configuring rootless Podman socket..."
  local deploy_uid
  deploy_uid=$(id -u deploy)

  loginctl enable-linger deploy

  # Ensure the podman socket is enabled and started for the deploy user
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" systemctl --user enable --now podman.socket || true

  # Verify socket exists; if the systemd user unit failed to start, retry once.
  if [[ ! -S "/run/user/${deploy_uid}/podman/podman.sock" ]]; then
    echo "WARNING: Podman socket not found, retrying systemd user start..."
    sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" systemctl --user start podman.socket || true
    sleep 2
  fi

  if [[ ! -S "/run/user/${deploy_uid}/podman/podman.sock" ]]; then
    echo "ERROR: Podman socket could not be started for deploy user" >&2
    exit 1
  fi

  # Update PODMAN_SOCKET if deploy uid is not 1000
  PODMAN_SOCKET="/run/user/${deploy_uid}/podman/podman.sock"
}

register_runner() {
  echo "Registering GitLab Runner..."

  # Ensure config directory exists
  mkdir -p /home/deploy/.gitlab-runner
  chown -R deploy:deploy /home/deploy/.gitlab-runner

  # Unregister any existing runner with same description
  su - deploy -c "gitlab-runner unregister --name '${DESCRIPTION}'" || true

  # Register new runner. The podman socket is bind-mounted into every job
  # container as /var/run/docker.sock so CI jobs using a docker:* image
  # (image builds, cosign, trivy) can talk to the host's rootless podman.
  su - deploy -c "gitlab-runner register \
    --non-interactive \
    --url '${GITLAB_URL}' \
    --token '${RUNNER_TOKEN}' \
    --executor docker \
    --docker-image '${DOCKER_IMAGE}' \
    --docker-host 'unix://${PODMAN_SOCKET}' \
    --docker-volumes '${PODMAN_SOCKET}:/var/run/docker.sock' \
    --docker-privileged false \
    --description '${DESCRIPTION}' \
    --tag-list '${TAGS}' \
    --run-untagged=true \
    --locked=false \
    --access-level not_protected \
    --config /home/deploy/.gitlab-runner/config.toml"
}

install_systemd_service() {
  echo "Installing GitLab Runner systemd service..."

  cat >/etc/systemd/system/gitlab-runner.service <<EOF
[Unit]
Description=GitLab Runner
After=syslog.target network.target

[Service]
Type=simple
User=deploy
Group=deploy
WorkingDirectory=/home/deploy
ExecStart=/usr/bin/gitlab-runner run --working-directory /home/deploy --config /home/deploy/.gitlab-runner/config.toml
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable --now gitlab-runner
}

verify_runner() {
  echo "Verifying GitLab Runner..."
  sleep 3
  if su - deploy -c "gitlab-runner verify"; then
    echo "GitLab Runner is registered and running"
  else
    echo "WARNING: Runner verification reported issues; check logs with: journalctl -u gitlab-runner"
  fi
}

main() {
  install_deps
  install_gitlab_runner
  configure_podman_socket
  register_runner
  install_systemd_service
  verify_runner
  echo "GitLab Runner deployed successfully"
}

main "$@"
