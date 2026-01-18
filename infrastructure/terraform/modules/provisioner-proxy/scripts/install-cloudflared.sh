#!/bin/bash
#
# Cloudflare Tunnel (cloudflared) Installation Script
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/cloudflared-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

TUNNEL_TOKEN=""
TOKEN_FILE=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --tunnel-token) TUNNEL_TOKEN="$2"; shift 2 ;;
        --token-file) TOKEN_FILE="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [[ -n "$TOKEN_FILE" ]] && [[ -f "$TOKEN_FILE" ]]; then
    TUNNEL_TOKEN=$(cat "$TOKEN_FILE")
    shred -u "$TOKEN_FILE" 2>/dev/null || rm -f "$TOKEN_FILE"
    log_info "Token loaded from file (file securely deleted)"
fi

if [[ -z "$TUNNEL_TOKEN" ]]; then
    log_error "Cloudflare Tunnel token is required (--tunnel-token or --token-file)"
    exit 1
fi

log_info "Installing Cloudflare Tunnel (cloudflared)..."

log_info "Adding Cloudflare repository..."
cat > /etc/yum.repos.d/cloudflare-cloudflared.repo << 'EOF'
[cloudflare-cloudflared]
name=cloudflared (stable)
baseurl=https://pkg.cloudflare.com/cloudflared/rpm
enabled=1
type=rpm
gpgcheck=1
gpgkey=https://pkg.cloudflare.com/cloudflare-main.gpg
EOF

log_info "Installing cloudflared..."
dnf install -y cloudflared || {
    log_error "Failed to install cloudflared from repository"
    ARCH=$(uname -m)
    case $ARCH in
        x86_64) CLOUDFLARED_ARCH="amd64" ;;
        aarch64) CLOUDFLARED_ARCH="arm64" ;;
        *) log_error "Unsupported architecture: $ARCH"; exit 1 ;;
    esac
    log_info "Trying fallback: direct download..."
    CLOUDFLARED_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CLOUDFLARED_ARCH}.rpm"
    wget --progress=bar:force -O /tmp/cloudflared.rpm "$CLOUDFLARED_URL"
    dnf install -y /tmp/cloudflared.rpm
}

if ! command -v cloudflared &> /dev/null; then
    log_error "cloudflared installation failed"
    exit 1
fi

CLOUDFLARED_VERSION=$(cloudflared --version 2>&1 | head -1)
log_info "Installed: $CLOUDFLARED_VERSION"

log_info "Configuring Cloudflare Tunnel service..."
cloudflared service install "$TUNNEL_TOKEN"

systemctl enable cloudflared
systemctl start cloudflared

log_info "Waiting for tunnel connection..."
sleep 5

for i in {1..12}; do
    if systemctl is-active --quiet cloudflared; then
        if journalctl -u cloudflared --since "1 minute ago" | grep -q "Registered tunnel connection"; then
            log_success "Cloudflare Tunnel connected!"
            break
        fi
    fi
    sleep 5
done

if systemctl is-active --quiet cloudflared; then
    log_success "cloudflared service is running"
    log_info "Recent tunnel logs:"
    journalctl -u cloudflared --since "2 minutes ago" --no-pager | tail -10
else
    log_error "cloudflared service failed to start"
    journalctl -u cloudflared -n 30
    exit 1
fi

rm -f /tmp/cloudflared.rpm

log_success "Cloudflare Tunnel installation complete!"
