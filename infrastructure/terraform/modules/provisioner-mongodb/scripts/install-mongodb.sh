#!/bin/bash
#
# MongoDB Installation Script
# Installs MongoDB as a Podman systemd service.
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

# Read inputs from environment variables with sensible defaults
MONGODB_VERSION="${MONGODB_VERSION:-8.0}"
ROOT_PASSWORD_B64="${ROOT_PASSWORD_B64:-}"

# Validate non-secret inputs
validate_version() {
  local val="$1"
  if [[ -z "$val" || ! "$val" =~ ^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$ ]]; then
    log_error "Invalid MongoDB version: $val"
    exit 1
  fi
}

validate_version "$MONGODB_VERSION"

# Idempotency guard
IDEMPOTENCY_MARKER="/var/lib/.homelab-mongodb-${MONGODB_VERSION}"
if [[ -f "$IDEMPOTENCY_MARKER" ]]; then
  log_info "MongoDB ${MONGODB_VERSION} appears to be already installed (marker present). Skipping."
  exit 0
fi

# Decode secret input safely
if [[ -z "$ROOT_PASSWORD_B64" ]]; then
  log_error "ROOT_PASSWORD_B64 environment variable is required"
  exit 1
fi

ROOT_PASSWORD=$(printf '%s' "$ROOT_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  log_error "Failed to decode ROOT_PASSWORD_B64"
  exit 1
}

if [[ -z "$ROOT_PASSWORD" ]]; then
  log_error "Decoded root password is empty"
  exit 1
fi

# --- Prerequisites ---
log_info "Installing prerequisites..."
sudo dnf install -y podman firewalld 2>/dev/null || sudo yum install -y podman firewalld
sudo systemctl enable --now firewalld

# --- Firewall ---
log_info "Configuring firewall..."
sudo firewall-cmd --permanent --add-port=27017/tcp
sudo firewall-cmd --reload

# --- Directories + credential file (0600, referenced by the unit) ---
log_info "Creating directories..."
sudo mkdir -p /opt/mongodb/data

log_info "Writing credential file..."
sudo install -m 600 /dev/null /opt/mongodb/env
printf 'MONGO_INITDB_ROOT_USERNAME=admin\nMONGO_INITDB_ROOT_PASSWORD=%s\n' "$ROOT_PASSWORD" | sudo tee /opt/mongodb/env > /dev/null
sudo chmod 600 /opt/mongodb/env

# --- systemd service ---
log_info "Creating systemd service..."
sudo tee /etc/systemd/system/mongod.service > /dev/null << EOF
[Unit]
Description=MongoDB Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/opt/mongodb/env
ExecStartPre=-/usr/bin/podman rm -f mongod
ExecStart=/usr/bin/podman run --name mongod --rm \\
  --network=host \\
  -v /opt/mongodb/data:/data/db:z \\
  -e MONGO_INITDB_ROOT_USERNAME \\
  -e MONGO_INITDB_ROOT_PASSWORD \\
  docker.io/library/mongo:${MONGODB_VERSION}
ExecStop=/usr/bin/podman stop mongod
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now mongod

# --- Wait for readiness ---
log_info "Waiting for MongoDB to accept connections..."
for _ in $(seq 1 60); do
  if sudo podman exec mongod mongosh --quiet --eval 'db.runCommand({ ping: 1 })' 2>/dev/null | grep -q 'ok: 1'; then
    log_success "MongoDB is up (version ${MONGODB_VERSION}, port 27017)"
    sudo touch "$IDEMPOTENCY_MARKER"
    exit 0
  fi
  sleep 2
done

log_error "MongoDB did not become ready in time — check: sudo journalctl -u mongod"
exit 1
