#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

LISTEN_PORT="${LISTEN_PORT:-$(printf '%s' 'NTE4MjA=' | base64 -d)}"
VPN_SUBNET="${VPN_SUBNET:-$(printf '%s' 'MTAuMjAwLjIwMC4wLzI0' | base64 -d)}"
SERVER_IP="${SERVER_IP:-$(printf '%s' 'MTAuMjAwLjIwMC4x' | base64 -d)}"
PUBLIC_ENDPOINT="${PUBLIC_ENDPOINT:-}"
PEERS_B64="${PEERS_B64:-}"

if [[ -z "$PUBLIC_ENDPOINT" || -z "$PEERS_B64" ]]; then
  echo "ERROR: PUBLIC_ENDPOINT and PEERS are required" >&2
  exit 1
fi

PEERS=$(printf '%s' "$PEERS_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode PEERS" >&2
  exit 1
}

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
    # dnf/rpm occasionally segfaults during interpreter teardown AFTER a
    # completed transaction (observed: exit 139 right after kernel-uek-modules
    # + linux-firmware on OL9 UEK). Trust the rpm db over the exit code —
    # a genuinely failed install leaves no trace in the db and still fails.
    sudo dnf install -y "$pkg" || {
      rpm -q "$pkg" >/dev/null 2>&1 || {
        echo "ERROR: failed to install $pkg" >&2
        exit 1
      }
    }
  fi
}

ensure_package wireguard-tools

# Make sure the WireGuard kernel module is available (UEK cloud images ship
# only the core module set by default).
if ! modprobe wireguard >/dev/null 2>&1; then
  if uname -r | grep -q 'uek'; then
    ensure_package "kernel-uek-modules-$(uname -r)"
  else
    ensure_package "kernel-modules-extra"
  fi
  modprobe wireguard || {
    echo "ERROR: Failed to load wireguard kernel module" >&2
    exit 1
  }
fi

SERVER_PRIVATE_KEY=$(wg genkey)
SERVER_PUBLIC_KEY=$(echo "$SERVER_PRIVATE_KEY" | wg pubkey)

mkdir -p /etc/wireguard
chmod 700 /etc/wireguard

# Detect the default outbound interface (Proxmox cloud images may use ens18 instead of eth0)
DEFAULT_IF=$(ip route show default | awk '/default/ {print $5; exit}')
[[ -z "$DEFAULT_IF" ]] && DEFAULT_IF="eth0"

# Build server config
cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
PrivateKey = ${SERVER_PRIVATE_KEY}
Address = ${SERVER_IP}/${VPN_SUBNET#*/}
ListenPort = ${LISTEN_PORT}
PostUp = iptables -A FORWARD -i wg0 -j ACCEPT; iptables -t nat -A POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE; ip6tables -A FORWARD -i wg0 -j ACCEPT; ip6tables -t nat -A POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE
PostDown = iptables -D FORWARD -i wg0 -j ACCEPT; iptables -t nat -D POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE; ip6tables -D FORWARD -i wg0 -j ACCEPT; ip6tables -t nat -D POSTROUTING -o ${DEFAULT_IF} -j MASQUERADE
EOF

# Generate peer configs
PEER_INDEX=2
mkdir -p /opt/wireguard/peers
chmod 700 /opt/wireguard/peers

for peer in $(echo "$PEERS" | jq -c '.[]'); do
  name=$(echo "$peer" | jq -r '.name')
  allowed_ips=$(echo "$peer" | jq -r '.allowed_ips')
  peer_ip="${VPN_SUBNET%.*}.${PEER_INDEX}"
  peer_private=$(wg genkey)
  peer_public=$(echo "$peer_private" | wg pubkey)
  peer_preshared=$(wg genpsk)

  cat >> /etc/wireguard/wg0.conf <<EOF

[Peer]
# ${name}
PublicKey = ${peer_public}
PresharedKey = ${peer_preshared}
AllowedIPs = ${peer_ip}/32, ${allowed_ips}
EOF

  cat > "/opt/wireguard/peers/${name}.conf" <<EOF
[Interface]
PrivateKey = ${peer_private}
Address = ${peer_ip}/${VPN_SUBNET#*/}
DNS = ${SERVER_IP}

[Peer]
PublicKey = ${SERVER_PUBLIC_KEY}
PresharedKey = ${peer_preshared}
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = ${PUBLIC_ENDPOINT}:${LISTEN_PORT}
PersistentKeepalive = 25
EOF
  chmod 600 "/opt/wireguard/peers/${name}.conf"

  PEER_INDEX=$((PEER_INDEX + 1))
done

chmod 600 /etc/wireguard/wg0.conf

# Peers connect from OUTSIDE the 100.x subnet (e.g. the LAN via the Proxmox
# host, or WAN). Strict reverse-path filtering drops their handshake packets:
# the wg-quick policy rules (not-fwmark lookup into table 51820, which holds
# the peer AllowedIPs) pull the source-validation lookup into the tunnel, so
# the arriving packet fails the ingress-interface check and wireguard never
# sees it (server peer rx stays 0; verified 2026-09-24). Loose mode accepts
# as long as the source is reachable via ANY interface.
cat >/etc/sysctl.d/99-wireguard-rpfilter.conf <<'EOF'
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
EOF
sysctl -p /etc/sysctl.d/99-wireguard-rpfilter.conf >/dev/null

systemctl enable --now wg-quick@wg0

# Wait for interface
for i in {1..30}; do
  if ip link show wg0 >/dev/null 2>&1; then
    echo "WireGuard interface wg0 is up"
    break
  fi
  sleep 1
  if [[ "$i" -eq 30 ]]; then
    echo "ERROR: WireGuard interface did not come up" >&2
    exit 1
  fi
done

echo "WireGuard server public key: ${SERVER_PUBLIC_KEY}"
echo "Peer configs are in /opt/wireguard/peers/"

# ---------------------------------------------------------------------------
# wstunnel server — carries WireGuard UDP over WebSocket through Cloudflare
# Tunnel, so peers outside the LAN (phones) reach the VPN without any UDP
# exposure. The client side (e.g. atlas wg0) runs `wstunnel client` locally
# and points its WireGuard endpoint at 127.0.0.1:${LISTEN_PORT}.
# ---------------------------------------------------------------------------
# Decoded from the provisioner env template (base64, like PEERS_B64).
WSTUNNEL_PREFIX=$(printf '%s' "${WSTUNNEL_PREFIX_B64:-}" | base64 -d 2>/dev/null) || true
[[ -z "$WSTUNNEL_PREFIX" ]] && WSTUNNEL_PREFIX="${WSTUNNEL_PREFIX:-}"
WSTUNNEL_VERSION="v10.6.2"

if [[ -n "$WSTUNNEL_PREFIX" ]]; then
  echo "Installing wstunnel server ${WSTUNNEL_VERSION}..."
  mkdir -p /etc/wstunnel
  printf '%s' "$WSTUNNEL_PREFIX" > /etc/wstunnel/prefix
  chmod 600 /etc/wstunnel/prefix

  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64) WSTUNNEL_ARCH="linux_amd64" ;;
    aarch64|arm64) WSTUNNEL_ARCH="linux_arm64" ;;
    *) echo "ERROR: unsupported architecture: $ARCH" >&2; exit 1 ;;
  esac
  TMP_DIR="$(mktemp -d)"
  curl -fsSL "https://github.com/erebe/wstunnel/releases/download/${WSTUNNEL_VERSION}/wstunnel_${WSTUNNEL_VERSION#v}_${WSTUNNEL_ARCH}.tar.gz" -o "$TMP_DIR/wstunnel.tar.gz"
  tar -xzf "$TMP_DIR/wstunnel.tar.gz" -C "$TMP_DIR"
  install -m 0755 "$TMP_DIR/wstunnel" /usr/local/bin/wstunnel
  rm -rf "$TMP_DIR"

  cat > /etc/systemd/system/wstunnel-server.service <<'UNIT'
[Unit]
Description=Wstunnel server (WireGuard over WebSocket through Cloudflare Tunnel)
After=network.target wg-quick@wg0.service
Wants=wg-quick@wg0.service

[Service]
Type=simple
Restart=always
RestartSec=5
Environment="RUST_LOG=info"
ExecStart=/usr/local/bin/wstunnel server --restrict-to 127.0.0.1:51820 --restrict-http-upgrade-path-prefix $(cat /etc/wstunnel/prefix) ws://0.0.0.0:8080

[Install]
WantedBy=multi-user.target
UNIT

  firewall-cmd --permanent --add-port=8080/tcp >/dev/null 2>&1 || true
  firewall-cmd --reload >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable --now wstunnel-server
  echo "wstunnel server listening on :8080 (path-prefix restricted)"
fi
