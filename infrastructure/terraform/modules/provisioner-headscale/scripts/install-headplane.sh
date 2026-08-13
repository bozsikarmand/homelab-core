#!/bin/bash
#
# Headplane Installation Script
# Modern web UI for Headscale
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/headplane-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

HEADPLANE_VERSION="${HEADPLANE_VERSION:-0.6.1}"
HEADSCALE_URL="${HEADSCALE_URL:-http://localhost:8080}"

# Strict input validators
validate_non_empty() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    log_error "$desc is required"
    exit 1
  fi
}

validate_regex() {
  local val="$1" regex="$2" desc="$3"
  if [[ ! "$val" =~ $regex ]]; then
    log_error "Invalid $desc: $val"
    exit 1
  fi
}

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_version "$HEADPLANE_VERSION" "Headplane version"
validate_url "$HEADSCALE_URL" "Headscale URL"

log_info "Installing Headplane v$HEADPLANE_VERSION"

# Check if podman is available, otherwise use docker
if command -v podman &> /dev/null; then
    CONTAINER_CMD="podman"
    log_info "Using Podman"
elif command -v docker &> /dev/null; then
    CONTAINER_CMD="docker"
    log_info "Using Docker"
else
    log_info "Installing Podman..."
    dnf install -y podman
    CONTAINER_CMD="podman"
fi

# Get full path to container command
CONTAINER_PATH=$(which ${CONTAINER_CMD})
log_info "Container command path: ${CONTAINER_PATH}"

# Create headplane config directory
mkdir -p /etc/headplane

# Generate cookie secret - must be exactly 32 characters
COOKIE_SECRET=$(openssl rand -hex 16)

# Create headplane configuration file for v0.6.x
log_info "Creating Headplane configuration..."
cat > /etc/headplane/config.yaml << EOF
# Headplane Configuration v0.6.x
# https://github.com/tale/headplane

server:
  host: 127.0.0.1
  port: 3000
  cookie_secret: "${COOKIE_SECRET}"
  cookie_secure: false

headscale:
  url: ${HEADSCALE_URL}
  config_strict: false
  config_path: /etc/headscale/config.yaml

integration:
  type: socket
  socket_path: /var/run/headscale/headscale.sock

EOF

chmod 600 /etc/headplane/config.yaml
chown root:root /etc/headplane/config.yaml

# Create systemd service for Headplane
log_info "Creating systemd service..."
cat > /etc/systemd/system/headplane.service << EOF
[Unit]
Description=Headplane - Web UI for Headscale
After=network-online.target headscale.service
Wants=network-online.target
Requires=headscale.service

[Service]
Type=simple
Restart=always
RestartSec=5

ExecStartPre=-${CONTAINER_PATH} stop headplane
ExecStartPre=-${CONTAINER_PATH} rm headplane
ExecStart=${CONTAINER_PATH} run --rm --name headplane \\
    --network host \\
    -v /etc/headplane/config.yaml:/etc/headplane/config.yaml:ro,Z \\
    -v /etc/headscale:/etc/headscale:ro,Z \\
    -v /var/run/headscale:/var/run/headscale:Z \\
    ghcr.io/tale/headplane:${HEADPLANE_VERSION}

ExecStop=${CONTAINER_PATH} stop headplane

[Install]
WantedBy=multi-user.target
EOF

# Pull the image
log_info "Pulling Headplane image..."
${CONTAINER_CMD} pull ghcr.io/tale/headplane:${HEADPLANE_VERSION}

# SELinux adjustments for container
if command -v setsebool &> /dev/null; then
    log_info "Configuring SELinux for container..."
    setsebool -P container_manage_cgroup on 2>/dev/null || true
fi

# Set SELinux context for socket access
if command -v chcon &> /dev/null; then
    chcon -t container_file_t /var/run/headscale 2>/dev/null || true
    chcon -t container_file_t /var/run/headscale/headscale.sock 2>/dev/null || true
fi

# Enable and start Headplane
systemctl daemon-reload
systemctl enable headplane
systemctl start headplane

# Wait for startup
sleep 5

if systemctl is-active --quiet headplane; then
    log_success "Headplane is running on http://127.0.0.1:3000"
else
    log_error "Headplane failed to start"
    journalctl -u headplane -n 30
    ${CONTAINER_CMD} logs headplane 2>/dev/null || true
    exit 1
fi

log_success "Headplane v$HEADPLANE_VERSION installation complete!"
echo ""
echo "Access Headplane via SSH tunnel:"
echo "  ssh -L 3000:localhost:3000 deploy@<headscale-ip>"
echo "  Then open: http://localhost:3000"
echo ""
