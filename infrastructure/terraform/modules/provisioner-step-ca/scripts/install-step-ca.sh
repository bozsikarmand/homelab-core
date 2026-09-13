#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

CA_PASSWORD_B64="${CA_PASSWORD_B64:-}"
PROVISIONER_PASSWORD_B64="${PROVISIONER_PASSWORD_B64:-}"
DOMAIN="${DOMAIN:-$(printf '%s' 'bG9jYWw=' | base64 -d)}"

if [[ -z "$CA_PASSWORD_B64" || -z "$PROVISIONER_PASSWORD_B64" ]]; then
  echo "ERROR: CA_PASSWORD and PROVISIONER_PASSWORD are required" >&2
  exit 1
fi

CA_PASSWORD=$(printf '%s' "$CA_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode CA_PASSWORD" >&2
  exit 1
}
: "$CA_PASSWORD" # decode-validated above; referenced to document intent
PROVISIONER_PASSWORD=$(printf '%s' "$PROVISIONER_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode PROVISIONER_PASSWORD" >&2
  exit 1
}

wait_for_dnf_lock() {
  local attempts=0
  local max_attempts=60
  while [[ $attempts -lt $max_attempts ]]; do
    if ! fuser /var/lib/rpm/.rpm.lock >/dev/null 2>&1 && \
       ! fuser /var/run/dnf.pid >/dev/null 2>&1 && \
       ! pgrep -x "dnf" >/dev/null 2>&1; then
      return 0
    fi
    echo "Waiting for DNF lock... (${attempts}/${max_attempts})"
    sleep 5
    attempts=$((attempts + 1))
  done
  echo "ERROR: Timed out waiting for DNF lock" >&2
  return 1
}

ensure_package() {
  local pkg="$1"
  if ! rpm -q "$pkg" >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf install -y "$pkg"
  fi
}

ensure_podman() {
  if ! command -v podman >/dev/null 2>&1; then
    ensure_package podman
  fi
}

ensure_podman_compose() {
  if ! command -v podman-compose >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf config-manager --enable ol9_developer_EPEL 2>/dev/null || sudo dnf install -y oracle-epel-release-el9
    sudo dnf install -y podman-compose
  fi
}

STEP_PATH="/opt/step-ca"
mkdir -p "${STEP_PATH}/certs" "${STEP_PATH}/secrets" "${STEP_PATH}/db" "${STEP_PATH}/config"
chown -R deploy:deploy "${STEP_PATH}"

# Install step-cli and step-ca via podman for isolation.
# Use smallstep/step-ca image and run it directly.
cat > "${STEP_PATH}/podman-compose.yml" <<EOF
version: "3.8"
services:
  step-ca:
    image: docker.io/smallstep/step-ca:0.30.2
    container_name: step-ca
    userns_mode: keep-id
    environment:
      - DOCKER_STEPCA_INIT_NAME=Homelab-Root-CA
      - DOCKER_STEPCA_INIT_DNS_NAMES=step-ca.${DOMAIN},localhost
      - DOCKER_STEPCA_INIT_PROVISIONER_NAME=admin
      - DOCKER_STEPCA_INIT_PASSWORD=${PROVISIONER_PASSWORD}
      - DOCKER_STEPCA_INIT_ACME=true
    ports:
      - "8443:8443"
      - "9000:9000"
    volumes:
      - ${STEP_PATH}/certs:/home/step/certs:Z
      - ${STEP_PATH}/secrets:/home/step/secrets:Z
      - ${STEP_PATH}/db:/home/step/db:Z
      - ${STEP_PATH}/config:/home/step/config:Z
    restart: unless-stopped
EOF

ensure_podman
ensure_podman_compose


# Rootless podman needs linger enabled and XDG_RUNTIME_DIR for sudo -u deploy
sudo loginctl enable-linger deploy 2>/dev/null || true
DEPLOY_UID=$(id -u deploy)
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman-compose -f "${STEP_PATH}/podman-compose.yml" up -d

log_info() { echo "[INFO] $*"; }

log_info "Waiting for Step-CA to become healthy..."
for i in {1..120}; do
  if curl -fsS --cacert "${STEP_PATH}/certs/root_ca.crt" "https://localhost:9000/health" >/dev/null 2>&1; then
    log_info "Step-CA is healthy"
    break
  fi
  sleep 2
  if [[ "$i" -eq 120 ]]; then
    echo "ERROR: Step-CA did not become healthy" >&2
    exit 1
  fi
done

# Enable auto-start after host reboot via a systemd user unit
mkdir -p /home/deploy/.config/systemd/user
cat > /home/deploy/.config/systemd/user/step-ca-compose.service <<EOF
[Unit]
Description=Step-CA podman-compose
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=XDG_RUNTIME_DIR=/run/user/%U
ExecStart=/usr/bin/podman-compose -f ${STEP_PATH}/podman-compose.yml up -d
ExecStop=/usr/bin/podman-compose -f ${STEP_PATH}/podman-compose.yml down

[Install]
WantedBy=default.target
EOF
chown -R deploy:deploy /home/deploy/.config/systemd/user
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user daemon-reload
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user enable step-ca-compose.service

# Print fingerprint
FINGERPRINT=$(openssl x509 -in "${STEP_PATH}/certs/root_ca.crt" -noout -sha256 -fingerprint 2>/dev/null | sed 's/SHA256 Fingerprint=//' | tr -d ':') || true
echo "Step-CA root CA fingerprint: ${FINGERPRINT:-unknown}"
echo "Step-CA installation complete"
