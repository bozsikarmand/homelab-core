#!/bin/bash
#
# Redis Installation Script
# Installs Redis as a Podman systemd service (AOF persistence enabled).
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
REDIS_VERSION="7-alpine"
REDIS_PASSWORD=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --version) REDIS_VERSION="$2"; shift 2 ;;
    --password) REDIS_PASSWORD="$2"; shift 2 ;;
    *) log_error "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$REDIS_PASSWORD" ]]; then
  log_error "Usage: $0 --password <password> [--version <version>]"
  exit 1
fi

# --- Prerequisites ---
log_info "Installing prerequisites..."
sudo dnf install -y podman firewalld 2>/dev/null || sudo yum install -y podman firewalld
sudo systemctl enable --now firewalld

# --- Firewall ---
log_info "Configuring firewall..."
sudo firewall-cmd --permanent --add-port=6379/tcp
sudo firewall-cmd --reload

# --- Directories + config (0600 — contains the password) ---
log_info "Creating directories..."
sudo mkdir -p /opt/redis/data /opt/redis/config

log_info "Writing redis.conf..."
sudo tee /opt/redis/config/redis.conf > /dev/null << EOF
bind 0.0.0.0
protected-mode yes
port 6379
requirepass ${REDIS_PASSWORD}
appendonly yes
dir /data
EOF
sudo chmod 600 /opt/redis/config/redis.conf

# --- systemd service ---
log_info "Creating systemd service..."
sudo tee /etc/systemd/system/redis.service > /dev/null << EOF
[Unit]
Description=Redis Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f redis
ExecStart=/usr/bin/podman run --name redis --rm \\
  --network=host \\
  -v /opt/redis/config:/etc/redis:z \\
  -v /opt/redis/data:/data:z \\
  docker.io/library/redis:${REDIS_VERSION} \\
  redis-server /etc/redis/redis.conf
ExecStop=/usr/bin/podman stop redis
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now redis

# --- Wait for readiness ---
log_info "Waiting for Redis to answer PING..."
for i in $(seq 1 30); do
  if sudo podman exec redis redis-cli -a "$REDIS_PASSWORD" --no-auth-warning PING 2>/dev/null | grep -q PONG; then
    log_success "Redis is up (version ${REDIS_VERSION}, port 6379)"
    exit 0
  fi
  sleep 2
done

log_error "Redis did not become ready in time — check: sudo journalctl -u redis"
exit 1
