#!/bin/bash
set -euo pipefail

# Read inputs from environment variables with sensible defaults

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

DOMAIN="${DOMAIN:-}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD_B64="${ADMIN_PASSWORD_B64:-}"
DB_PASSWORD_B64="${DB_PASSWORD_B64:-}"
DB_HOST="${DB_HOST:-}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-keycloak}"
DB_USERNAME="${DB_USERNAME:-keycloak}"
VERSION="${VERSION:-26.0}"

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

validate_domain() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_username() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z_][a-z0-9_-]*$' "$desc"
}

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_domain "$DOMAIN" "Domain"
validate_username "$ADMIN_USER" "Admin user"
validate_version "$VERSION" "Keycloak version"
validate_non_empty "$ADMIN_PASSWORD_B64" "Admin password (base64)"
validate_non_empty "$DB_PASSWORD_B64" "DB password (base64)"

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

# Idempotency guard
IDEMPOTENCY_MARKER="/var/lib/.homelab-keycloak-${VERSION}"
if [[ -f "$IDEMPOTENCY_MARKER" ]]; then
  echo "Keycloak ${VERSION} appears to be already installed (marker present). Skipping."
  exit 0
fi

# Decode secret inputs safely
ADMIN_PASSWORD=$(printf '%s' "$ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode admin password" >&2
  exit 1
}
DB_PASSWORD=$(printf '%s' "$DB_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode DB password" >&2
  exit 1
}

validate_non_empty "$ADMIN_PASSWORD" "Decoded admin password"
validate_non_empty "$DB_PASSWORD" "Decoded DB password"

echo "Installing Keycloak ${VERSION}..."

# Create directories — owned by deploy user for rootless Podman
mkdir -p /opt/keycloak/data/postgres
chown -R deploy:deploy /opt/keycloak
# Set SELinux context so rootless Podman can relabel with :Z
chcon -R -t container_file_t /opt/keycloak/data || true

# Use external PostgreSQL if DB_HOST is provided; otherwise local container
USE_EXTERNAL_DB=false
if [[ -n "$DB_HOST" ]]; then
  USE_EXTERNAL_DB=true
fi

# Create .env file
{
  echo "KEYCLOAK_VERSION=${VERSION}"
  echo "KC_BOOTSTRAP_ADMIN_USERNAME=${ADMIN_USER}"
  echo "KC_BOOTSTRAP_ADMIN_PASSWORD=${ADMIN_PASSWORD}"
  # Behind the Cloudflare Tunnel / Traefik the app is reached over plain
  # http:8080 internally; Keycloak must be told the public https URL or the
  # OIDC issuer and redirects come out as http://host:8080 and verification
  # fails. Keycloak 26 accepts a full URL in KC_HOSTNAME.
  echo "KC_HOSTNAME=https://${DOMAIN}"
  echo "KC_PROXY_HEADERS=xforwarded"
  echo "KC_HTTP_ENABLED=true"
  echo "KC_HEALTH_ENABLED=true"
  echo "POSTGRES_USER=${DB_USERNAME}"
  echo "POSTGRES_PASSWORD=${DB_PASSWORD}"
  echo "POSTGRES_DB=${DB_NAME}"
  if [[ -n "$DB_HOST" ]]; then
    echo "POSTGRES_HOST=${DB_HOST}"
    echo "POSTGRES_PORT=${DB_PORT}"
  fi
} > /opt/keycloak/.env
chown deploy:deploy /opt/keycloak/.env || true
chmod 600 /opt/keycloak/.env || true

# Build podman-compose.yml
if [[ "$USE_EXTERNAL_DB" == "true" ]]; then
  cat > /opt/keycloak/podman-compose.yml << 'EOF'
version: "3.8"

services:
  keycloak:
    image: quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}
    container_name: keycloak
    command: start
    environment:
      KC_DB: postgres
      # tcpKeepAlive keeps the rootless-podman NAT entries alive: without it
      # idle pooled connections are silently dropped and Keycloak fails at
      # the next use with "connection has been closed" (seen during OTP
      # enrollment saves).
      KC_DB_URL: jdbc:postgresql://${POSTGRES_HOST}:${POSTGRES_PORT}/${POSTGRES_DB}?tcpKeepAlive=true
      KC_DB_USERNAME: ${POSTGRES_USER}
      KC_DB_PASSWORD: ${POSTGRES_PASSWORD}
      KC_HOSTNAME: ${KC_HOSTNAME}
      KC_PROXY_HEADERS: ${KC_PROXY_HEADERS}
      KC_HTTP_ENABLED: ${KC_HTTP_ENABLED}
      KC_HEALTH_ENABLED: ${KC_HEALTH_ENABLED}
      KC_BOOTSTRAP_ADMIN_USERNAME: ${KC_BOOTSTRAP_ADMIN_USERNAME}
      KC_BOOTSTRAP_ADMIN_PASSWORD: ${KC_BOOTSTRAP_ADMIN_PASSWORD}
    ports:
      - "8080:8080"
      - "9000:9000"
    healthcheck:
      test: ["CMD-SHELL", "exec 3<>/dev/tcp/127.0.0.1/9000"]
      interval: 30s
      timeout: 5s
      retries: 10
    restart: unless-stopped
EOF
else
  cat > /opt/keycloak/podman-compose.yml << 'EOF'
version: "3.8"

services:
  postgres:
    image: docker.io/library/postgres:16-alpine
    container_name: keycloak-postgres
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    volumes:
      - /opt/keycloak/data/postgres:/var/lib/postgresql/data:Z
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped

  keycloak:
    image: quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}
    container_name: keycloak
    command: start
    environment:
      KC_DB: postgres
      KC_DB_URL: jdbc:postgresql://postgres:5432/${POSTGRES_DB}
      KC_DB_USERNAME: ${POSTGRES_USER}
      KC_DB_PASSWORD: ${POSTGRES_PASSWORD}
      KC_HOSTNAME: ${KC_HOSTNAME}
      KC_PROXY_HEADERS: ${KC_PROXY_HEADERS}
      KC_HTTP_ENABLED: ${KC_HTTP_ENABLED}
      KC_HEALTH_ENABLED: ${KC_HEALTH_ENABLED}
      KC_BOOTSTRAP_ADMIN_USERNAME: ${KC_BOOTSTRAP_ADMIN_USERNAME}
      KC_BOOTSTRAP_ADMIN_PASSWORD: ${KC_BOOTSTRAP_ADMIN_PASSWORD}
    ports:
      - "8080:8080"
      - "9000:9000"
    depends_on:
      postgres:
        condition: service_healthy
    healthcheck:
      test: ["CMD-SHELL", "exec 3<>/dev/tcp/127.0.0.1/9000"]
      interval: 30s
      timeout: 5s
      retries: 10
    restart: unless-stopped
EOF
fi

echo "Keycloak installation complete."
echo "Start with: cd /opt/keycloak && podman-compose --env-file .env up -d"

echo "Opening Keycloak ports in firewall..."
wait_for_dnf_lock
ensure_package firewalld
sudo systemctl enable --now firewalld 2>/dev/null || true
sudo firewall-cmd --permanent --add-port=8080/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --add-port=9000/tcp 2>/dev/null || true
sudo firewall-cmd --reload 2>/dev/null || true

ensure_podman
ensure_podman_compose

# Enable linger for the deploy user so rootless podman works without an active login session
sudo loginctl enable-linger deploy 2>/dev/null || true

# Enable auto-start after host reboot via a systemd user unit
DEPLOY_UID=$(id -u deploy)
mkdir -p /home/deploy/.config/systemd/user
chown -R deploy:deploy /home/deploy/.config
cat > /home/deploy/.config/systemd/user/keycloak-compose.service <<EOF
[Unit]
Description=Keycloak podman-compose
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=XDG_RUNTIME_DIR=/run/user/%U
WorkingDirectory=/opt/keycloak
ExecStart=/usr/bin/podman-compose --env-file /opt/keycloak/.env -f /opt/keycloak/podman-compose.yml up -d
ExecStop=/usr/bin/podman-compose --env-file /opt/keycloak/.env -f /opt/keycloak/podman-compose.yml down

[Install]
WantedBy=default.target
EOF
chown -R deploy:deploy /home/deploy/.config/systemd/user
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user daemon-reload
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user enable keycloak-compose.service

sudo touch "$IDEMPOTENCY_MARKER"
