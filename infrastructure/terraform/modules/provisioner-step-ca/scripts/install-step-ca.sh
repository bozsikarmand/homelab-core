#!/bin/bash
set -euo pipefail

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
PROVISIONER_PASSWORD=$(printf '%s' "$PROVISIONER_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode PROVISIONER_PASSWORD" >&2
  exit 1
}

STEP_PATH="/opt/step-ca"
mkdir -p "${STEP_PATH}/certs" "${STEP_PATH}/secrets" "${STEP_PATH}/db"
chown -R deploy:deploy "${STEP_PATH}"

# Install step-cli and step-ca via podman for isolation.
# Use smallstep/step-ca image and run it directly.
cat > "${STEP_PATH}/podman-compose.yml" <<EOF
version: "3.8"
services:
  step-ca:
    image: docker.io/smallstep/step-ca:latest
    container_name: step-ca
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
      - ${STEP_PATH}/certs:/home/step/.step/certs:Z
      - ${STEP_PATH}/secrets:/home/step/.step/secrets:Z
      - ${STEP_PATH}/db:/home/step/.step/db:Z
    restart: unless-stopped
EOF
chown deploy:deploy "${STEP_PATH}/podman-compose.yml"

# Pre-create the password file so step-ca can read it
printf '%s' "$CA_PASSWORD" > "${STEP_PATH}/secrets/password"
chown deploy:deploy "${STEP_PATH}/secrets/password"
chmod 600 "${STEP_PATH}/secrets/password"

sudo -u deploy /usr/bin/podman-compose -f "${STEP_PATH}/podman-compose.yml" up -d

log_info() { echo "[INFO] $*"; }

log_info "Waiting for Step-CA to become healthy..."
for i in {1..60}; do
  if curl -fsS --cacert "${STEP_PATH}/certs/root_ca.crt" "https://localhost:8443/health" >/dev/null 2>&1; then
    log_info "Step-CA is healthy"
    break
  fi
  sleep 2
  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: Step-CA did not become healthy" >&2
    exit 1
  fi
done

# Print fingerprint
FINGERPRINT=$(openssl x509 -in "${STEP_PATH}/certs/root_ca.crt" -noout -sha256 -fingerprint 2>/dev/null | sed 's/SHA256 Fingerprint=//' | tr -d ':') || true
echo "Step-CA root CA fingerprint: ${FINGERPRINT:-unknown}"
echo "Step-CA installation complete"
