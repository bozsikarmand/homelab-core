#!/bin/bash
#
# Headscale UI Installation Script
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/headscale-ui-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

YELLOW='\033[1;33m'

wait_for_dnf_lock() {
    local attempts=0
    local max_attempts=60
    while [[ $attempts -lt $max_attempts ]]; do
        if ! fuser /var/lib/rpm/.rpm.lock >/dev/null 2>&1 && \
           ! fuser /var/run/dnf.pid >/dev/null 2>&1 && \
           ! pgrep -x "dnf" >/dev/null 2>&1; then
            return 0
        fi
        log_warn "DNF lock held, waiting... (${attempts}/${max_attempts})"
        sleep 5
        attempts=$((attempts + 1))
    done
    log_error "Timed out waiting for DNF lock"
    return 1
}

dnf_install_with_lock_wait() {
    local pkg="$1"
    wait_for_dnf_lock
    local attempts=0
    local max_attempts=5
    while [[ $attempts -lt $max_attempts ]]; do
        if dnf install -y "$pkg"; then
            return 0
        fi
        attempts=$((attempts + 1))
        log_warn "Failed to install ${pkg} (attempt ${attempts}/${max_attempts})"
        sleep 10
    done
    return 1
}

UI_VERSION="2024.01.13"

while [[ $# -gt 0 ]]; do
    case $1 in
        --version) UI_VERSION="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

log_info "Installing Headscale UI v$UI_VERSION"

# Install unzip if not present
if ! command -v unzip &> /dev/null; then
    log_info "Installing unzip..."
    dnf_install_with_lock_wait unzip
fi

# Create directory for UI
mkdir -p /var/www/headscale-ui

# Download UI
UI_URL="https://github.com/gurucomputing/headscale-ui/releases/download/${UI_VERSION}/headscale-ui.zip"

log_info "Downloading Headscale UI..."
cd /tmp
wget --progress=bar:force -O headscale-ui.zip "$UI_URL" || {
    log_error "Failed to download Headscale UI"
    exit 1
}

# Extract
log_info "Extracting..."
unzip -o headscale-ui.zip -d /var/www/headscale-ui/

# Set permissions
chown -R headscale:headscale /var/www/headscale-ui

# Create a simple Python HTTP server for the UI (or use Caddy/nginx)
log_info "Creating UI service..."

cat > /etc/systemd/system/headscale-ui.service << 'EOF'
[Unit]
Description=Headscale Web UI
After=network.target headscale.service

[Service]
Type=simple
User=headscale
Group=headscale
WorkingDirectory=/var/www/headscale-ui
ExecStart=/usr/bin/python3 -m http.server 8081 --bind 127.0.0.1
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable headscale-ui
systemctl start headscale-ui

sleep 2

if systemctl is-active --quiet headscale-ui; then
    log_success "Headscale UI is running on http://127.0.0.1:8081"
else
    log_error "Headscale UI failed to start"
    journalctl -u headscale-ui -n 20
    exit 1
fi

rm -f /tmp/headscale-ui.zip

log_success "Headscale UI installation complete!"
echo ""
echo "Access UI via SSH tunnel:"
echo "  ssh -L 8081:localhost:8081 deploy@<headscale-ip>"
echo "  Then open: http://localhost:8081/web"
echo ""
