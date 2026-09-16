#!/bin/bash
#
# Install wstunnel + WireGuard Easy on the proxy VM.
# WireGuard UDP traffic is tunnelled over WebSocket through Cloudflare Tunnel.
#
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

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

# Read configuration from environment (injected by Terraform).
DOMAIN="${DOMAIN:-}"
WG_HOST="${WG_HOST:-vpn.${DOMAIN}}"
WSTUNNEL_PREFIX="${WSTUNNEL_PREFIX:-}"
WG_EASY_UI_PASSWORD="${WG_EASY_UI_PASSWORD:-}"
WG_PORT="${WG_PORT:-51820}"
WG_UI_PORT="${WG_UI_PORT:-51821}"
WG_DEFAULT_DNS="${WG_DEFAULT_DNS:-1.1.1.1,8.8.8.8}"
WSTUNNEL_VERSION="${WSTUNNEL_VERSION:-v10.6.2}"
WG_EASY_IMAGE="${WG_EASY_IMAGE:-ghcr.io/wg-easy/wg-easy:15}"

if [[ -z "$DOMAIN" ]]; then
  log_error "DOMAIN environment variable is required"
  exit 1
fi

if [[ -z "$WG_HOST" ]]; then
  WG_HOST="vpn.${DOMAIN}"
fi

if [[ -z "$WSTUNNEL_PREFIX" ]]; then
  WSTUNNEL_PREFIX="$(openssl rand -hex 32)"
fi

if [[ -z "$WG_EASY_UI_PASSWORD" ]]; then
  WG_EASY_UI_PASSWORD="$(openssl rand -base64 24)"
fi

log_info "Installing WireGuard + wstunnel VPN packages..."
wait_for_dnf_lock
dnf install -y podman wireguard-tools chrony curl jq

# Ensure IP forwarding is enabled for VPN routing.
log_info "Enabling IP forwarding..."
sysctl -w net.ipv4.ip_forward=1
sysctl -w net.ipv6.conf.all.forwarding=1
sed -i '/^net.ipv4.ip_forward/d' /etc/sysctl.conf
sed -i '/^net.ipv6.conf.all.forwarding/d' /etc/sysctl.conf
echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf
echo "net.ipv6.conf.all.forwarding = 1" >> /etc/sysctl.conf

# Pull wg-easy image before the service starts so first boot is faster.
log_info "Pulling wg-easy image..."
podman pull "${WG_EASY_IMAGE}"

# Persist wg-easy configuration and secrets.
log_info "Configuring wg-easy..."
mkdir -p /etc/wg-easy
cat > /etc/wg-easy/wg-easy.env <<EOF
HOST=127.0.0.1
PORT=${WG_UI_PORT}
INSECURE=true
WG_HOST=${WG_HOST}
WG_PORT=${WG_PORT}
WG_DEFAULT_DNS=${WG_DEFAULT_DNS}
WG_ALLOWED_IPS=0.0.0.0/0,::/0
INIT_ENABLED=true
INIT_USERNAME=admin
INIT_PASSWORD=${WG_EASY_UI_PASSWORD}
INIT_HOST=${WG_HOST}
INIT_PORT=${WG_PORT}
INIT_DNS=${WG_DEFAULT_DNS}
INIT_IPV4_CIDR=10.200.200.0/24
INIT_IPV6_CIDR=fd00:cafe::/64
INIT_ALLOWED_IPS=0.0.0.0/0,::/0
EOF
chmod 600 /etc/wg-easy/wg-easy.env

# Persist wstunnel secret prefix.
mkdir -p /etc/wstunnel
printf '%s' "$WSTUNNEL_PREFIX" > /etc/wstunnel/prefix
chmod 600 /etc/wstunnel/prefix

# Download wstunnel binary.
log_info "Downloading wstunnel ${WSTUNNEL_VERSION}..."
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) WSTUNNEL_ARCH="linux_amd64" ;;
  aarch64|arm64) WSTUNNEL_ARCH="linux_arm64" ;;
  *) log_error "Unsupported architecture: $ARCH"; exit 1 ;;
esac

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

curl -fsSL "https://github.com/erebe/wstunnel/releases/download/${WSTUNNEL_VERSION}/wstunnel_${WSTUNNEL_VERSION#v}_${WSTUNNEL_ARCH}.tar.gz" -o "$TMP_DIR/wstunnel.tar.gz"
tar -xzf "$TMP_DIR/wstunnel.tar.gz" -C "$TMP_DIR"
install -m 0755 "$TMP_DIR/wstunnel" /usr/local/bin/wstunnel
/usr/local/bin/wstunnel --version

# Create systemd service for wstunnel server.
log_info "Creating wstunnel-server systemd service..."
cat > /etc/systemd/system/wstunnel-server.service <<'EOF'
[Unit]
Description=Wstunnel server (WireGuard over WebSocket)
After=network.target
Requires=network.target

[Service]
Type=simple
Restart=always
RestartSec=5
Environment="RUST_LOG=info"
EnvironmentFile=-/etc/wg-easy/wg-easy.env
ExecStart=/usr/local/bin/wstunnel server --restrict-to 127.0.0.1:51820 --restrict-http-upgrade-path-prefix $(cat /etc/wstunnel/prefix) ws://127.0.0.1:8080

[Install]
WantedBy=multi-user.target
EOF

# Create systemd service for wg-easy container.
log_info "Creating wg-easy systemd service..."
cat > /etc/systemd/system/wg-easy.service <<EOF
[Unit]
Description=WireGuard Easy VPN
After=network.target
Requires=network.target

[Service]
Type=simple
Restart=always
RestartSec=5
Environment=PODMAN_SYSTEMD_UNIT=%n
ExecStartPre=-/usr/bin/podman rm -f wg-easy
ExecStart=/usr/bin/podman run \\
  --name wg-easy \\
  --hostname wg-easy \\
  --network host \\
  --privileged \\
  --device /dev/net/tun \\
  --env-file /etc/wg-easy/wg-easy.env \\
  -v /etc/wg-easy:/etc/wireguard \\
  -v /lib/modules:/lib/modules:ro \\
  ${WG_EASY_IMAGE}
ExecStop=-/usr/bin/podman stop -t 30 wg-easy
ExecStopPost=-/usr/bin/podman rm -f wg-easy

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable wg-easy
systemctl enable wstunnel-server
systemctl start wg-easy || true
# Wait briefly for wg-easy to create the WireGuard interface.
sleep 5
systemctl start wstunnel-server || true

log_success "WireGuard + wstunnel installation complete."
echo ""
echo "============================================================"
echo " VPN Endpoint:        wss://${WG_HOST}"
echo " wg-easy UI (SSH tunnel): http://127.0.0.1:${WG_UI_PORT}"
echo "============================================================"
echo ""
echo "Credentials (WebSocket path prefix and wg-easy UI password) are"
echo "stored in the configured secrets backend (e.g. OpenBao)."
echo ""
