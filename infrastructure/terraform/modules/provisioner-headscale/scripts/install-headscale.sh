#!/bin/bash
#
# Headscale Installation Script
# Self-hosted Tailscale coordination server
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/headscale-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

# Read inputs from environment variables with sensible defaults
HEADSCALE_VERSION="${HEADSCALE_VERSION:-0.23.0}"
SERVER_URL="${SERVER_URL:-}"
BASE_DOMAIN="${BASE_DOMAIN:-}"
ENABLE_DERP="${ENABLE_DERP:-false}"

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

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_domain() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_url "$SERVER_URL" "Server URL"
validate_domain "$BASE_DOMAIN" "Base domain"
validate_bool "$ENABLE_DERP" "DERP enabled"
validate_version "$HEADSCALE_VERSION" "Headscale version"

log_info "Installing Headscale v$HEADSCALE_VERSION"
log_info "  Server URL: $SERVER_URL"
log_info "  Base domain: $BASE_DOMAIN"
log_info "  DERP enabled: $ENABLE_DERP"

# Download Headscale binary
HEADSCALE_URL="https://github.com/juanfont/headscale/releases/download/v${HEADSCALE_VERSION}/headscale_${HEADSCALE_VERSION}_linux_amd64"

log_info "Downloading Headscale..."
cd /tmp
wget --progress=bar:force -O headscale "$HEADSCALE_URL" || {
    log_error "Failed to download Headscale"
    exit 1
}

log_info "Installing Headscale..."
chmod +x headscale
mv headscale /usr/local/bin/headscale

# Set SELinux context for the binary
if command -v restorecon &> /dev/null; then
    restorecon -v /usr/local/bin/headscale
    # Allow execution as bin_t
    chcon -t bin_t /usr/local/bin/headscale
fi

# Create headscale user and group if they don't exist
if ! id -u headscale &>/dev/null; then
    useradd --system --no-create-home --shell /sbin/nologin headscale
fi

# Verify installation
if [[ ! -x /usr/local/bin/headscale ]]; then
    log_error "Headscale binary not executable"
    exit 1
fi

log_info "Installed: $(/usr/local/bin/headscale version)"

# Create systemd service
log_info "Creating systemd service..."
cat > /etc/systemd/system/headscale.service << 'SERVICEEOF'
[Unit]
Description=headscale coordination server for Tailscale
After=network-online.target
Wants=network-online.target

[Service]
User=headscale
Group=headscale
ExecStart=/usr/local/bin/headscale serve
Restart=always
RestartSec=5

# Security hardening
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/lib/headscale /var/run/headscale /etc/headscale

[Install]
WantedBy=multi-user.target
SERVICEEOF

# Create directories
mkdir -p /etc/headscale
mkdir -p /var/lib/headscale

# Generate Headscale configuration
log_info "Creating Headscale configuration..."

# Extract hostname from server URL
SERVER_HOSTNAME=$(echo "$SERVER_URL" | sed -e 's|^https://||' -e 's|:.*||')

cat > /etc/headscale/config.yaml << EOF
# Headscale Configuration
# Self-hosted Tailscale coordination server

server_url: ${SERVER_URL}
listen_addr: 0.0.0.0:8080
metrics_listen_addr: 127.0.0.1:9090
grpc_listen_addr: 0.0.0.0:50443
grpc_allow_insecure: false

# Database
database:
  type: sqlite
  sqlite:
    path: /var/lib/headscale/db.sqlite

# TLS - handled by reverse proxy (Traefik/Cloudflare)
tls_cert_path: ""
tls_key_path: ""

# Noise protocol (required for modern Tailscale clients)
noise:
  private_key_path: /var/lib/headscale/noise_private.key

# IP Prefixes for the tailnet
prefixes:
  v4: 100.64.0.0/10
  v6: fd7a:115c:a1e0::/48
  allocation: sequential

# DERP Configuration
derp:
  server:
    enabled: ${ENABLE_DERP}
    region_id: 999
    region_code: "homelab"
    region_name: "Homelab"
    stun_listen_addr: "0.0.0.0:3478"
    private_key_path: /var/lib/headscale/derp_server_private.key
  urls: []
  auto_update_enabled: true
  update_frequency: 24h

# DNS Configuration (MagicDNS)
dns:
  magic_dns: true
  base_domain: ${BASE_DOMAIN}
  nameservers:
    global:
      - 1.1.1.1
      - 8.8.8.8
  search_domains: []
  extra_records: []

# Disable legacy endpoints
disable_check_updates: true

# Unix socket for CLI
unix_socket: /var/run/headscale/headscale.sock
unix_socket_permission: "0770"

# Logging
log:
  format: text
  level: info

# Policy / ACL
policy:
  mode: file
  path: ""

# Node updates
ephemeral_node_inactivity_timeout: 30m

# OIDC (disabled by default)
oidc:
  only_start_if_oidc_is_available: false
  issuer: ""
  client_id: ""
  client_secret: ""
  expiry: 180d
  use_expiry_from_token: false
  scope: ["openid", "profile", "email"]
  extra_params: {}
  allowed_domains: []
  allowed_users: []
  allowed_groups: []
EOF

# Set permissions
chown -R headscale:headscale /etc/headscale
chown -R headscale:headscale /var/lib/headscale
chmod 600 /etc/headscale/config.yaml

# Create socket directory
mkdir -p /var/run/headscale
chown headscale:headscale /var/run/headscale

# SELinux adjustments
if command -v semanage &> /dev/null; then
    log_info "Configuring SELinux..."
    semanage port -a -t http_port_t -p tcp 8080 2>/dev/null || true
    semanage port -a -t http_port_t -p tcp 50443 2>/dev/null || true
fi

# Enable and start Headscale
log_info "Starting Headscale..."
systemctl daemon-reload
systemctl enable headscale
systemctl start headscale

# Wait for startup
sleep 5

if systemctl is-active --quiet headscale; then
    log_success "Headscale is running"
else
    log_error "Headscale failed to start"
    journalctl -u headscale -n 50
    exit 1
fi

# Clean up
rm -f /tmp/headscale

log_success "Headscale v$HEADSCALE_VERSION installation complete!"
echo ""
echo "Next steps:"
echo "  1. Create a user: headscale users create USERNAME"
echo "  2. Generate auth key: headscale preauthkeys create --user USERNAME"
echo "  3. Connect clients using: tailscale up --login-server $SERVER_URL --authkey <key>"
echo ""
