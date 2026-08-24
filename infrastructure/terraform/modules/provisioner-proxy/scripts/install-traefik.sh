#!/bin/bash
#
# Traefik Reverse Proxy Installation Script
# Cloudflare-only mode: Binds to localhost, no external ports
#
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  . "$ENV_FILE"
  set +a
fi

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

# Read inputs from environment variables with sensible defaults
TRAEFIK_VERSION="${TRAEFIK_VERSION:-3.2.3}"
TRAEFIK_CONFIG_DIR="${TRAEFIK_CONFIG_DIR:-/etc/traefik}"
DOMAIN="${DOMAIN:-}"
CLOUDFLARE_ONLY="${CLOUDFLARE_ONLY:-false}"
CF_ORIGIN_CERT=""
CF_ORIGIN_KEY=""
CF_ORIGIN_CERT_FILE="${CF_ORIGIN_CERT_FILE:-}"
CF_ORIGIN_KEY_FILE="${CF_ORIGIN_KEY_FILE:-}"
HTTP_PROVIDER_URL="${HTTP_PROVIDER_URL:-}"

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

validate_path() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^/[a-zA-Z0-9_./-]+$' "$desc"
}

validate_domain_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_url_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_version "$TRAEFIK_VERSION" "Traefik version"
validate_path "$TRAEFIK_CONFIG_DIR" "Traefik config directory"
validate_domain_optional "$DOMAIN" "Domain"
validate_bool "$CLOUDFLARE_ONLY" "cloudflare-only"
validate_url_optional "$HTTP_PROVIDER_URL" "HTTP provider URL"

wait_for_dnf_lock() {
  local attempts=0
  local max_attempts=60
  while [[ $attempts -lt $max_attempts ]]; do
    if ! fuser /var/lib/rpm/.rpm.lock >/dev/null 2>&1 && \
       ! fuser /var/run/dnf.pid >/dev/null 2>&1 && \
       ! pgrep -x "dnf" >/dev/null 2>&1; then
      return 0
    fi
    echo "Waiting for DNF lock... (${attempts}/${max_attempts})"
    sleep 5
    attempts=$((attempts + 1))
  done
  echo "ERROR: Timed out waiting for DNF lock" >&2
  return 1
}

ensure_package() {
  local pkg="$1"
  if ! rpm -q "$pkg" >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf install -y "$pkg"
  fi
}

ensure_podman() {
  if ! command -v podman >/dev/null 2>&1; then
    ensure_package podman
  fi
}

ensure_podman_compose() {
  if ! command -v podman-compose >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf config-manager --enable ol9_developer_EPEL 2>/dev/null || sudo dnf install -y oracle-epel-release-el9
    sudo dnf install -y podman-compose
  fi
}

# Idempotency guard
IDEMPOTENCY_MARKER="/var/lib/.homelab-traefik-${TRAEFIK_VERSION}"
if [[ -f "$IDEMPOTENCY_MARKER" ]]; then
  log_info "Traefik ${TRAEFIK_VERSION} appears to be already installed (marker present). Skipping."
  exit 0
fi

# Read certificates from files if provided
if [[ -n "$CF_ORIGIN_CERT_FILE" ]] && [[ -f "$CF_ORIGIN_CERT_FILE" ]]; then
    CF_ORIGIN_CERT=$(cat "$CF_ORIGIN_CERT_FILE")
    # Ignore placeholder files written when no certificate was supplied
    if [[ "$CF_ORIGIN_CERT" == "# No certificate provided" ]]; then
        CF_ORIGIN_CERT=""
    else
        log_info "Read Cloudflare Origin Certificate from file"
    fi
fi
if [[ -n "$CF_ORIGIN_KEY_FILE" ]] && [[ -f "$CF_ORIGIN_KEY_FILE" ]]; then
    CF_ORIGIN_KEY=$(cat "$CF_ORIGIN_KEY_FILE")
    if [[ "$CF_ORIGIN_KEY" == "# No key provided" ]]; then
        CF_ORIGIN_KEY=""
    else
        log_info "Read Cloudflare Origin Key from file"
    fi
fi

log_info "Installing Traefik v$TRAEFIK_VERSION"
log_info "  Config directory: $TRAEFIK_CONFIG_DIR"
log_info "  Cloudflare-only mode: $CLOUDFLARE_ONLY"
[[ -n "$DOMAIN" ]] && log_info "  Domain: $DOMAIN"

# Install fail2ban for brute-force protection on the proxy VM.
log_info "Installing fail2ban..."
wait_for_dnf_lock
if ! rpm -q oracle-epel-release-el9 >/dev/null 2>&1; then
  dnf install -y oracle-epel-release-el9
fi
dnf config-manager --enable ol9_developer_EPEL 2>/dev/null || true
wait_for_dnf_lock
dnf install -y fail2ban || log_warn "fail2ban installation failed"

# Download Traefik
ARCH=$(uname -m)
case "$ARCH" in
  x86_64) TRAEFIK_ARCH="linux_amd64" ;;
  aarch64|arm64) TRAEFIK_ARCH="linux_arm64" ;;
  *) log_error "Unsupported architecture: $ARCH"; exit 1 ;;
esac
TRAEFIK_URL="https://github.com/traefik/traefik/releases/download/v${TRAEFIK_VERSION}/traefik_v${TRAEFIK_VERSION}_${TRAEFIK_ARCH}.tar.gz"

log_info "Downloading Traefik for ${TRAEFIK_ARCH}..."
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
restorecon -Rv "$TRAEFIK_CONFIG_DIR" /var/log/traefik /usr/local/bin/traefik 2>/dev/null || true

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

  # Internal entrypoint for dashboard/API (no external access)
  traefik:
    address: "127.0.0.1:8081"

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
    touch "$IDEMPOTENCY_MARKER"
else
    log_error "Traefik failed to start"
    journalctl -u traefik -n 50
    exit 1
fi

log_success "Traefik v$TRAEFIK_VERSION installation complete!"
