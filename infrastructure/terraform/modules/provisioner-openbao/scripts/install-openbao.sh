#!/bin/bash
set -euo pipefail

# Ensure XDG_RUNTIME_DIR is set for systemd --user (required for SSH sessions)
USER_ID=$(id -u)
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"

# Ensure user lingering is enabled
sudo loginctl enable-linger "$(whoami)" 2>/dev/null || true

# Read inputs from environment variables with sensible defaults
VERSION="${VERSION:-2.4.4}"
API_ADDR="${API_ADDR:-}"
CLUSTER_ADDR="${CLUSTER_ADDR:-}"
STORAGE="${STORAGE:-file}"
ENABLE_UI="${ENABLE_UI:-true}"

# Pinned container image digest for OpenBao 2.4.4 (F-HC-P2c-006)
EXPECTED_VERSION="2.4.4"
IMAGE_DIGEST="sha256:01bdba095690b1fe7cc1ec956ca422cfe01fd9a994ea28d9a6a2f84886dc9569"

# Strict input validators
validate_non_empty() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    echo "ERROR: $desc is required" >&2
    exit 1
  fi
}

validate_regex() {
  local val="$1" regex="$2" desc="$3"
  if [[ ! "$val" =~ $regex ]]; then
    echo "ERROR: Invalid $desc: $val" >&2
    exit 1
  fi
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_storage() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^(file|raft)$' "$desc"
}

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_url "$API_ADDR" "API address"
validate_url "$CLUSTER_ADDR" "Cluster address"
validate_version "$VERSION" "OpenBao version"
if [[ "$VERSION" != "$EXPECTED_VERSION" ]]; then
  echo "ERROR: Only OpenBao version ${EXPECTED_VERSION} is supported" >&2
  exit 1
fi
validate_storage "$STORAGE" "Storage backend"
validate_bool "$ENABLE_UI" "enable-ui"

IMAGE="docker.io/openbao/openbao:${VERSION}@${IMAGE_DIGEST}"

# Idempotency guard: skip install if OpenBao is already installed and running
if [[ -f ~/.config/systemd/user/openbao.service ]] && systemctl --user is-active openbao >/dev/null 2>&1; then
  echo "OpenBao ${VERSION} is already installed and running; skipping install."
  exit 0
fi

echo "Installing OpenBao ${VERSION} via Podman..."

# Extract host IP from API_ADDR for certificate SAN
OPENBAO_HOST=$(echo "$API_ADDR" | sed -E 's|https?://||; s|:[0-9]+$||')

# Create config directory
mkdir -p /opt/openbao/config /opt/openbao/data /opt/openbao/logs /opt/openbao/certs

# Generate bootstrap self-signed TLS certificate
openssl genrsa -out /opt/openbao/certs/openbao.key 4096 2>/dev/null
openssl req -new -x509 -days 365 -key /opt/openbao/certs/openbao.key \
  -out /opt/openbao/certs/openbao.crt \
  -subj "/CN=openbao/O=Homelab/C=HU" \
  -addext "subjectAltName=DNS:openbao,DNS:localhost,DNS:homelab-openbao,IP:127.0.0.1,IP:${OPENBAO_HOST}" 2>/dev/null
chmod 600 /opt/openbao/certs/openbao.key
echo "Generated bootstrap TLS certificate for ${OPENBAO_HOST}"

# Create configuration file — TLS enabled from the start
cat > /opt/openbao/config/config.hcl << EOF
ui = ${ENABLE_UI}

listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/openbao/certs/openbao.crt"
  tls_key_file  = "/openbao/certs/openbao.key"
}

api_addr     = "${API_ADDR}"
cluster_addr = "${CLUSTER_ADDR}"

storage "${STORAGE}" {
  path = "/openbao/data"
}
EOF

# Create systemd user directory
mkdir -p ~/.config/systemd/user

# Create systemd user service for rootless podman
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
ExecStart=/usr/bin/podman run --name openbao \
  --rm \
  --network=host \
  --userns=keep-id \
  -v /opt/openbao/config:/openbao/config:z \
  -v /opt/openbao/data:/openbao/data:z \
  -v /opt/openbao/logs:/openbao/logs:z \
  -v /opt/openbao/certs:/openbao/certs:z \
  --cap-add=IPC_LOCK \
  --entrypoint bao \
  ${IMAGE} server -config=/openbao/config/config.hcl

ExecStop=/usr/bin/podman stop openbao

[Install]
WantedBy=default.target
EOF

# Create auto-unseal script
mkdir -p ~/.local/bin
cat > ~/.local/bin/openbao-unseal.sh << 'UNSEALEOF'
#!/bin/bash
set -euo pipefail

CREDS_DIR="$HOME/.openbao"
BAO_ADDR="https://127.0.0.1:8200"

# Wait for OpenBao to be ready
for i in {1..30}; do
  if curl -sk --max-time 2 "${BAO_ADDR}/v1/sys/health" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

# Check if sealed
SEALED=$(curl -sk "${BAO_ADDR}/v1/sys/seal-status" 2>/dev/null | jq -r '.sealed' 2>/dev/null || echo "unknown")

if [[ "$SEALED" == "true" ]]; then
  if [[ -f "$CREDS_DIR/init-output.json" ]]; then
    THRESHOLD=$(jq -r '.keys_threshold // 2' "$CREDS_DIR/init-output.json")
    echo "Unsealing OpenBao (${THRESHOLD} keys required)..."
    for i in $(seq 0 $((THRESHOLD - 1))); do
      UNSEAL_KEY=$(jq -r ".keys[$i]" "$CREDS_DIR/init-output.json")
      curl -sk -X PUT "${BAO_ADDR}/v1/sys/unseal" \
        -H "Content-Type: application/json" \
        -d "{\"key\": \"${UNSEAL_KEY}\"}" >/dev/null
      echo "  Key $((i+1))/${THRESHOLD} applied."
    done
    echo "OpenBao unsealed."
  else
    echo "No unseal keys found at $CREDS_DIR/init-output.json (not yet initialized)"
    exit 0
  fi
elif [[ "$SEALED" == "false" ]]; then
  echo "OpenBao is already unsealed."
else
  echo "Could not determine seal status."
fi
UNSEALEOF

chmod 700 ~/.local/bin/openbao-unseal.sh

# Create auto-unseal systemd service (runs after openbao starts)
cat > ~/.config/systemd/user/openbao-unseal.service << EOF
[Unit]
Description=OpenBao Auto-Unseal
After=openbao.service
BindsTo=openbao.service

[Service]
Type=oneshot
ExecStartPre=/bin/sleep 5
ExecStart=%h/.local/bin/openbao-unseal.sh
RemainAfterExit=yes

[Install]
WantedBy=openbao.service
EOF

# Open firewall ports (needed for --network=host mode)
sudo firewall-cmd --permanent --add-port=8200/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --add-port=8201/tcp 2>/dev/null || true
sudo firewall-cmd --reload 2>/dev/null || true
echo "Firewall ports 8200/8201 opened."

# Reload systemd user daemon
systemctl --user daemon-reload

# Enable services
systemctl --user enable openbao
systemctl --user enable openbao-unseal

# Start OpenBao (unseal will run after configure creates the init-output.json)
systemctl --user start openbao

# Check service status
echo "Checking OpenBao service status..."
sleep 3
systemctl --user status openbao --no-pager || true

# Wait for OpenBao to start
echo "Waiting for OpenBao to start..."
for i in {1..30}; do
  if curl -sk --max-time 2 "https://127.0.0.1:8200/v1/sys/health" >/dev/null 2>&1; then
    echo "OpenBao is running!"
    exit 0
  fi
  echo "Waiting... ($i/30)"
  sleep 2
done

echo "ERROR: OpenBao failed to start within 60 seconds"
echo "Service status:"
systemctl --user status openbao --no-pager || true
echo "Container logs:"
podman logs openbao 2>&1 || true
exit 1
