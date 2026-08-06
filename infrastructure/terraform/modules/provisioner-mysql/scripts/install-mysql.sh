#!/bin/bash
#
# MySQL Installation Script
# Installs MySQL as a Podman systemd service.
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

# Defaults
MYSQL_VERSION="8.4"
ROOT_PASSWORD=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --version) MYSQL_VERSION="$2"; shift 2 ;;
    --root-password) ROOT_PASSWORD="$2"; shift 2 ;;
    *) log_error "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$ROOT_PASSWORD" ]]; then
  log_error "Usage: $0 --root-password <password> [--version <version>]"
  exit 1
fi

# --- Prerequisites ---
log_info "Installing prerequisites..."
sudo dnf install -y podman firewalld 2>/dev/null || sudo yum install -y podman firewalld
sudo systemctl enable --now firewalld

# --- Firewall ---
log_info "Configuring firewall..."
sudo firewall-cmd --permanent --add-port=3306/tcp
sudo firewall-cmd --reload

# --- Directories + credential file (0600, referenced by the unit) ---
log_info "Creating directories..."
sudo mkdir -p /opt/mysql/data

log_info "Writing credential file..."
sudo install -m 600 /dev/null /opt/mysql/env
printf 'MYSQL_ROOT_PASSWORD=%s\n' "$ROOT_PASSWORD" | sudo tee /opt/mysql/env > /dev/null
sudo chmod 600 /opt/mysql/env

# --- systemd service ---
log_info "Creating systemd service..."
sudo tee /etc/systemd/system/mysqld.service > /dev/null << EOF
[Unit]
Description=MySQL Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/opt/mysql/env
ExecStartPre=-/usr/bin/podman rm -f mysqld
ExecStart=/usr/bin/podman run --name mysqld --rm \\
  --network=host \\
  -v /opt/mysql/data:/var/lib/mysql:z \\
  -e MYSQL_ROOT_PASSWORD \\
  docker.io/library/mysql:${MYSQL_VERSION}
ExecStop=/usr/bin/podman stop mysqld
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now mysqld

# --- Wait for readiness ---
log_info "Waiting for MySQL to accept connections..."
for i in $(seq 1 60); do
  if sudo podman exec mysqld mysqladmin ping --silent 2>/dev/null; then
    log_success "MySQL is up (version ${MYSQL_VERSION}, port 3306)"
    exit 0
  fi
  sleep 2
done

log_error "MySQL did not become ready in time — check: sudo journalctl -u mysqld"
exit 1
