#!/bin/bash
#
# Traefik Reverse Proxy Installation Script
# Cloudflare-only mode: Binds to localhost, no external ports
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/traefik-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

# Default values
TRAEFIK_VERSION="3.2.3"
TRAEFIK_CONFIG_DIR="/etc/traefik"
DOMAIN=""
CLOUDFLARE_ONLY=false
CF_ORIGIN_CERT=""
CF_ORIGIN_KEY=""
CF_ORIGIN_CERT_FILE=""
CF_ORIGIN_KEY_FILE=""
HTTP_PROVIDER_URL=""

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --version) TRAEFIK_VERSION="$2"; shift 2 ;;
        --config-dir) TRAEFIK_CONFIG_DIR="$2"; shift 2 ;;
        --domain) DOMAIN="$2"; shift 2 ;;
        --cloudflare-only) CLOUDFLARE_ONLY=true; shift ;;
        --cf-origin-cert) CF_ORIGIN_CERT="$2"; shift 2 ;;
        --cf-origin-key) CF_ORIGIN_KEY="$2"; shift 2 ;;
        --cf-origin-cert-file) CF_ORIGIN_CERT_FILE="$2"; shift 2 ;;
        --cf-origin-key-file) CF_ORIGIN_KEY_FILE="$2"; shift 2 ;;
        --http-provider-url) HTTP_PROVIDER_URL="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

# Read certificates from files if provided
if [[ -n "$CF_ORIGIN_CERT_FILE" ]] && [[ -f "$CF_ORIGIN_CERT_FILE" ]]; then
    CF_ORIGIN_CERT=$(cat "$CF_ORIGIN_CERT_FILE")
    log_info "Read Cloudflare Origin Certificate from file"
fi
if [[ -n "$CF_ORIGIN_KEY_FILE" ]] && [[ -f "$CF_ORIGIN_KEY_FILE" ]]; then
    CF_ORIGIN_KEY=$(cat "$CF_ORIGIN_KEY_FILE")
    log_info "Read Cloudflare Origin Key from file"
fi

log_info "Installing Traefik v$TRAEFIK_VERSION"
log_info "  Config directory: $TRAEFIK_CONFIG_DIR"
log_info "  Cloudflare-only mode: $CLOUDFLARE_ONLY"
[[ -n "$DOMAIN" ]] && log_info "  Domain: $DOMAIN"

# Download Traefik
TRAEFIK_URL="https://github.com/traefik/traefik/releases/download/v${TRAEFIK_VERSION}/traefik_v${TRAEFIK_VERSION}_linux_amd64.tar.gz"

log_info "Downloading Traefik..."
cd /tmp
curl -fSL -o traefik.tar.gz "$TRAEFIK_URL" || {
    log_error "Failed to download Traefik"
    exit 1
}

log_info "Installing Traefik binary..."
tar xzf traefik.tar.gz
mv traefik /usr/local/bin/
chown root:root /usr/local/bin/traefik
chmod +x /usr/local/bin/traefik
restorecon -v /usr/local/bin/traefik 2>/dev/null || true

# Create traefik user
if ! id traefik &>/dev/null; then
    log_info "Creating Traefik user..."
    useradd -r -s /bin/false traefik
fi

# Create directories
mkdir -p "$TRAEFIK_CONFIG_DIR"
mkdir -p "$TRAEFIK_CONFIG_DIR/dynamic"
mkdir -p "$TRAEFIK_CONFIG_DIR/certs"
mkdir -p /var/log/traefik

chown -R traefik:traefik "$TRAEFIK_CONFIG_DIR"
chown -R traefik:traefik /var/log/traefik

setcap 'cap_net_bind_service=+ep' /usr/local/bin/traefik

# Determine bind address
if [[ "$CLOUDFLARE_ONLY" == "true" ]]; then
    BIND_ADDRESS="127.0.0.1"
    log_info "Cloudflare-only mode: Binding to localhost only"
else
    BIND_ADDRESS="0.0.0.0"
fi

# Create static configuration
log_info "Creating Traefik configuration..."

cat > "$TRAEFIK_CONFIG_DIR/traefik.yml" << EOF
# Traefik Static Configuration
# Shared proxy for homelab services

global:
  checkNewVersion: false
  sendAnonymousUsage: false

api:
  dashboard: true
  insecure: false

log:
  level: INFO
  filePath: /var/log/traefik/traefik.log

accessLog:
  filePath: /var/log/traefik/access.log

entryPoints:
  # HTTPS entrypoint
  websecure:
    address: "$BIND_ADDRESS:443"
    http:
      tls: {}

  # TCP entrypoint for gaming (Minecraft, etc.)
  gaming:
    address: "$BIND_ADDRESS:25565"

  # Dashboard/API entrypoint - accessible from private network for HTTP provider
  traefik:
    address: "$BIND_ADDRESS:8080"

providers:
  file:
    directory: $TRAEFIK_CONFIG_DIR/dynamic
    watch: true
EOF

# Add HTTP provider if URL is provided
if [[ -n "$HTTP_PROVIDER_URL" ]]; then
    log_info "Adding HTTP provider: $HTTP_PROVIDER_URL"
    cat >> "$TRAEFIK_CONFIG_DIR/traefik.yml" << EOF
  http:
    endpoint: "$HTTP_PROVIDER_URL"
    pollInterval: "5s"
EOF
fi

# Create default TLS configuration
log_info "Setting up TLS..."

if [[ -n "$CF_ORIGIN_CERT" ]] && [[ -n "$CF_ORIGIN_KEY" ]]; then
    log_info "Installing Cloudflare Origin Certificate..."
    echo "$CF_ORIGIN_CERT" > "$TRAEFIK_CONFIG_DIR/certs/server.crt"
    echo "$CF_ORIGIN_KEY" > "$TRAEFIK_CONFIG_DIR/certs/server.key"
    log_success "Cloudflare Origin Certificate installed"
else
    log_info "Creating self-signed certificate..."
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout "$TRAEFIK_CONFIG_DIR/certs/server.key" \
        -out "$TRAEFIK_CONFIG_DIR/certs/server.crt" \
        -subj "/CN=${DOMAIN:-localhost}/O=Homelab/C=HU" \
        -addext "subjectAltName=DNS:${DOMAIN:-localhost},DNS:localhost,IP:127.0.0.1"
    log_warn "Using self-signed certificate"
fi

chown traefik:traefik "$TRAEFIK_CONFIG_DIR/certs/"*
chmod 600 "$TRAEFIK_CONFIG_DIR/certs/"*

# Create default dynamic config with TLS
cat > "$TRAEFIK_CONFIG_DIR/dynamic/tls.yml" << EOF
# TLS Configuration
tls:
  certificates:
    - certFile: $TRAEFIK_CONFIG_DIR/certs/server.crt
      keyFile: $TRAEFIK_CONFIG_DIR/certs/server.key
  stores:
    default:
      defaultCertificate:
        certFile: $TRAEFIK_CONFIG_DIR/certs/server.crt
        keyFile: $TRAEFIK_CONFIG_DIR/certs/server.key
EOF

chown -R traefik:traefik "$TRAEFIK_CONFIG_DIR"

# Create systemd service
log_info "Creating Traefik systemd service..."
cat > /etc/systemd/system/traefik.service << EOF
[Unit]
Description=Traefik Reverse Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
User=traefik
Group=traefik
ExecStart=/usr/local/bin/traefik --configFile=$TRAEFIK_CONFIG_DIR/traefik.yml
Restart=on-failure
RestartSec=5

NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/log/traefik $TRAEFIK_CONFIG_DIR

AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable traefik

log_info "Starting Traefik..."
systemctl start traefik

sleep 3
if systemctl is-active --quiet traefik; then
    log_success "Traefik is running"
else
    log_error "Traefik failed to start"
    journalctl -u traefik -n 50
    exit 1
fi

log_success "Traefik v$TRAEFIK_VERSION installation complete!"
