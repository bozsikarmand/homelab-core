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

: "${CLOUDFLARED_VERSION:=2025.2.1}"

log_info "Installing Cloudflare Tunnel (cloudflared) version ${CLOUDFLARED_VERSION}..."

ARCH=$(uname -m)
case $ARCH in
    x86_64) CLOUDFLARED_ARCH="amd64"; CLOUDFLARED_RPM_ARCH="x86_64" ;;
    aarch64) CLOUDFLARED_ARCH="arm64"; CLOUDFLARED_RPM_ARCH="aarch64" ;;
    *) log_error "Unsupported architecture: $ARCH"; exit 1 ;;
esac

# Prefer the Cloudflare package repository, which is signed. If it is
# unavailable, fall back to a version-pinned GitHub release and verify its
# checksum against the published checksums file (F-P4-002).
log_info "Installing cloudflared..."
dnf install -y cloudflared || {
    log_error "Failed to install cloudflared from repository"
    log_info "Trying fallback: direct download of version ${CLOUDFLARED_VERSION}..."

    CLOUDFLARED_BASE="https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}"
    CLOUDFLARED_RPM="cloudflared-linux-${CLOUDFLARED_RPM_ARCH}.rpm"

    curl -fSL -o "/tmp/${CLOUDFLARED_RPM}" "${CLOUDFLARED_BASE}/${CLOUDFLARED_RPM}"
    curl -fSL -o "/tmp/checksums.txt" "${CLOUDFLARED_BASE}/checksums.txt"

    EXPECTED_SHA256=$(grep "${CLOUDFLARED_RPM}$" /tmp/checksums.txt | awk '{print $1}')
    if [[ -z "$EXPECTED_SHA256" ]]; then
        log_error "Could not find checksum for ${CLOUDFLARED_RPM}"
        exit 1
    fi

    echo "${EXPECTED_SHA256}  /tmp/${CLOUDFLARED_RPM}" | sha256sum -c - || {
        log_error "Checksum verification failed for ${CLOUDFLARED_RPM}"
        exit 1
    }

    dnf install -y "/tmp/${CLOUDFLARED_RPM}"
}

if ! command -v cloudflared &> /dev/null; then
    log_error "cloudflared installation failed"
    exit 1
fi

CLOUDFLARED_VERSION=$(cloudflared --version 2>&1 | head -1)
log_info "Installed: $CLOUDFLARED_VERSION"

log_info "Configuring Cloudflare Tunnel service..."

# Create systemd unit manually instead of `cloudflared service install` which
# calls `systemctl enable --now` internally and times out on OL9 (Type=notify).
cat > /etc/systemd/system/cloudflared.service << SVCEOF
[Unit]
Description=cloudflared
After=network-online.target
Wants=network-online.target

[Service]
TimeoutStartSec=0
Type=notify
ExecStart=/usr/bin/cloudflared --no-autoupdate tunnel run --token ${TUNNEL_TOKEN}
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable cloudflared 2>/dev/null || true
systemctl start --no-block cloudflared 2>/dev/null || true

log_info "Waiting for tunnel connection..."
sleep 5

for i in {1..12}; do
    if pgrep -x cloudflared > /dev/null; then
        if journalctl -u cloudflared --since "2 minutes ago" --no-pager 2>/dev/null | grep -q "Registered tunnel connection"; then
            log_success "Cloudflare Tunnel connected!"
            break
        fi
        log_info "cloudflared process running, waiting for tunnel registration... ($i/12)"
    else
        log_warn "cloudflared not running, attempting restart..."
        systemctl restart cloudflared 2>/dev/null || true
    fi
    sleep 5
done

if pgrep -x cloudflared > /dev/null; then
    log_success "cloudflared is running"
    journalctl -u cloudflared --since "2 minutes ago" --no-pager 2>/dev/null | tail -10 || true
else
    log_error "cloudflared failed to start"
    journalctl -u cloudflared -n 30 --no-pager 2>/dev/null || true
    exit 1
fi

rm -f /tmp/cloudflared.rpm

log_success "Cloudflare Tunnel installation complete!"
