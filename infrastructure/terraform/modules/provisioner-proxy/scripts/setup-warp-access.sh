#!/bin/bash
#
# Setup WARP Access Configuration
#
set -euo pipefail

BLUE='\033[0;34m'
GREEN='\033[0;32m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }

TRAEFIK_CONFIG_DIR="/etc/traefik"
PROXY_IP="${1:-192.168.100.10}"

log_info "Setting up WARP access configuration..."
log_info "  Proxy IP: $PROXY_IP"

cat > "$TRAEFIK_CONFIG_DIR/dynamic/warp-access.yml" << EOF
# WARP Access Configuration
# Allows direct access when connecting via IP (Cloudflare WARP)

http:
  routers:
    warp-access:
      rule: "HostRegexp(\`^[0-9.]+$\`) || Host(\`$PROXY_IP\`)"
      entryPoints:
        - websecure
      service: default-backend
      tls: {}
      priority: 100

  services:
    default-backend:
      loadBalancer:
        servers:
          - url: "http://127.0.0.1:8080"
EOF

chown traefik:traefik "$TRAEFIK_CONFIG_DIR/dynamic/warp-access.yml"

log_success "WARP access configuration created"
