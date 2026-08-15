#!/bin/bash
set -euo pipefail

# OpenBao Security Hardening Script
# Usage: ./harden-openbao.sh --admin-password <password> [--allowed-ips <ip1,ip2,...>]

# Validate IPv4 address (with optional CIDR)
validate_ip() {
  local ip="${1%/*}"
  if ! [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
    echo "ERROR: Invalid IP address: $1" >&2
    exit 1
  fi
}

ADMIN_USER="admin"
ADMIN_PASSWORD=""
ALLOWED_IPS=""
OPENBAO_HOST=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --admin-password) ADMIN_PASSWORD="$2"; shift 2 ;;
    --allowed-ips) ALLOWED_IPS="$2"; shift 2 ;;
    --host) OPENBAO_HOST="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$ADMIN_PASSWORD" ]]; then
  echo "Usage: $0 --admin-password <password> [--allowed-ips <ip1,ip2,...>]"
  exit 1
fi

# Default host IP
if [[ -z "$OPENBAO_HOST" ]]; then
  OPENBAO_HOST="$(hostname -I | awk '{print $1}')"
fi
validate_ip "$OPENBAO_HOST"

CREDS_DIR="$HOME/.openbao"
export BAO_ADDR="http://127.0.0.1:8200"

# Get root token
if [[ ! -f "$CREDS_DIR/init-output.json" ]]; then
  echo "ERROR: Cannot find init-output.json"
  exit 1
fi
ROOT_TOKEN=$(jq -r '.root_token' "$CREDS_DIR/init-output.json")
export BAO_TOKEN="$ROOT_TOKEN"

echo "=== OpenBao Security Hardening ==="
echo ""

# ============================================
# 1. FIREWALL CONFIGURATION
# ============================================
echo "[1/4] Configuring firewall..."

# Remove open port
sudo firewall-cmd --permanent --remove-port=8200/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --remove-port=8201/tcp 2>/dev/null || true

# Always allow localhost
sudo firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="127.0.0.1" port port="8200" protocol="tcp" accept' 2>/dev/null || true

# Add allowed IPs
if [[ -n "$ALLOWED_IPS" ]]; then
  IFS=',' read -ra IPS <<< "$ALLOWED_IPS"
  for ip in "${IPS[@]}"; do
    ip=$(echo "$ip" | xargs)  # trim whitespace
    [[ -z "$ip" ]] && continue
    validate_ip "$ip"
    echo "  Allowing IP: $ip"
    sudo firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"$ip\" port port=\"8200\" protocol=\"tcp\" accept"
  done
fi

sudo firewall-cmd --reload
echo "  Firewall configured."

# ============================================
# 2. GENERATE TLS CERTIFICATES
# ============================================
echo ""
echo "[2/4] Generating TLS certificates..."

CERT_DIR="/opt/openbao/certs"
mkdir -p "$CERT_DIR"

# Generate private key
openssl genrsa -out "$CERT_DIR/openbao.key" 4096

# Generate self-signed certificate
openssl req -new -x509 -days 365 -key "$CERT_DIR/openbao.key" \
  -out "$CERT_DIR/openbao.crt" \
  -subj "/CN=openbao/O=Homelab/C=HU" \
  -addext "subjectAltName=DNS:openbao,DNS:localhost,DNS:homelab-openbao,IP:127.0.0.1,IP:$OPENBAO_HOST"

chmod 600 "$CERT_DIR/openbao.key"
chmod 644 "$CERT_DIR/openbao.crt"

echo "  Certificates generated at $CERT_DIR"

# ============================================
# 3. CREATE ADMIN USER
# ============================================
echo ""
echo "[3/4] Creating admin user..."

# Enable userpass auth if not already enabled
curl -s -X POST "${BAO_ADDR}/v1/sys/auth/userpass" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"type": "userpass"}' 2>/dev/null || true

# Create admin policy (full access except root operations)
ADMIN_POLICY=$(cat << 'POLICYEOF'
# Admin policy - full access to secrets and configuration
path "secret/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

path "sys/mounts/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

path "sys/mounts" {
  capabilities = ["read", "list"]
}

path "sys/auth/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

path "sys/auth" {
  capabilities = ["read", "list"]
}

path "sys/policies/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

path "sys/policies" {
  capabilities = ["read", "list"]
}

path "auth/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}

path "sys/health" {
  capabilities = ["read"]
}

path "sys/seal-status" {
  capabilities = ["read"]
}
POLICYEOF
)

curl -s -X PUT "${BAO_ADDR}/v1/sys/policies/acl/admin" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{\"policy\": $(echo "$ADMIN_POLICY" | jq -Rs .)}"

# Create admin user
curl -s -X POST "${BAO_ADDR}/v1/auth/userpass/users/${ADMIN_USER}" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{\"password\": \"${ADMIN_PASSWORD}\", \"policies\": [\"admin\"]}"

echo "  Admin user '${ADMIN_USER}' created."

# ============================================
# 4. UPDATE OPENBAO CONFIG FOR TLS
# ============================================
echo ""
echo "[4/4] Updating OpenBao configuration for TLS..."

# Update config file
cat > /opt/openbao/config/config.hcl << EOF
ui = true

listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/openbao/certs/openbao.crt"
  tls_key_file  = "/openbao/certs/openbao.key"
}

api_addr     = "https://${OPENBAO_HOST}:8200"
cluster_addr = "https://${OPENBAO_HOST}:8201"

storage "file" {
  path = "/openbao/data"
}
EOF

# Update systemd service to mount certs directory
cat > ~/.config/systemd/user/openbao.service << EOF
[Unit]
Description=OpenBao Secret Management (Podman)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Restart=on-failure
RestartSec=5

ExecStartPre=-/usr/bin/podman rm -f openbao
ExecStart=/usr/bin/podman run --name openbao \\
  --rm \\
  --userns=keep-id \\
  -p 8200:8200 \\
  -p 8201:8201 \\
  -v /opt/openbao/config:/openbao/config:z \\
  -v /opt/openbao/data:/openbao/data:z \\
  -v /opt/openbao/logs:/openbao/logs:z \\
  -v /opt/openbao/certs:/openbao/certs:z \\
  --cap-add=IPC_LOCK \\
  --entrypoint bao \\
  docker.io/openbao/openbao:2.4.4 server -config=/openbao/config/config.hcl

ExecStop=/usr/bin/podman stop openbao

[Install]
WantedBy=default.target
EOF

# Save admin credentials
cat > "$CREDS_DIR/admin-credentials.json" << EOF
{
  "username": "${ADMIN_USER}",
  "password": "${ADMIN_PASSWORD}",
  "login_url": "https://${OPENBAO_HOST}:8200/ui"
}
EOF
chmod 600 "$CREDS_DIR/admin-credentials.json"

echo "  Configuration updated."

# ============================================
# RESTART OPENBAO
# ============================================
echo ""
echo "Restarting OpenBao with TLS..."

# Ensure XDG_RUNTIME_DIR is set
USER_ID=$(id -u)
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"

systemctl --user daemon-reload
systemctl --user restart openbao

# Wait for restart
echo "Waiting for OpenBao to restart..."
sleep 5

for i in {1..30}; do
  if curl -sk --max-time 2 "https://127.0.0.1:8200/v1/sys/health" >/dev/null 2>&1; then
    echo "OpenBao is running with TLS!"
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "WARNING: OpenBao may not have started properly. Check: systemctl --user status openbao"
  fi
  sleep 2
done

echo ""
echo "=== Hardening Complete ==="
echo ""
echo "Admin credentials saved to: $CREDS_DIR/admin-credentials.json"
echo ""
echo "Login URL: https://${OPENBAO_HOST}:8200/ui"
echo "Username: ${ADMIN_USER}"
echo ""
echo "NOTE: The certificate is self-signed. You'll need to accept the warning in your browser."
echo ""
echo "To add more allowed IPs later:"
echo "  sudo firewall-cmd --permanent --add-rich-rule='rule family=\"ipv4\" source address=\"<IP>\" port port=\"8200\" protocol=\"tcp\" accept'"
echo "  sudo firewall-cmd --reload"
