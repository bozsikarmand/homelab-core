#!/bin/bash
set -euo pipefail

# Ensure XDG_RUNTIME_DIR is set for systemd --user (required for SSH sessions)

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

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

# Extract host IP from API_ADDR for certificate SAN
OPENBAO_HOST=$(echo "$API_ADDR" | sed -E 's|https?://||; s|:[0-9]+$||')

# Create config directory
mkdir -p /opt/openbao/config /opt/openbao/data /opt/openbao/logs /opt/openbao/certs
mkdir -p ~/.config/systemd/user

# Idempotency helpers
cert_needs_renewal() {
  local cert="/opt/openbao/certs/openbao.crt"
  local key="/opt/openbao/certs/openbao.key"
  if [[ ! -f "$cert" ]] || [[ ! -f "$key" ]]; then
    return 0
  fi
  # Check expiry: renew if expiring within 30 days or not a valid cert.
  if ! openssl x509 -checkend 2592000 -noout -in "$cert" 2>/dev/null; then
    return 0
  fi
  # Check that the cert covers the current host.
  local san
  san=$(openssl x509 -in "$cert" -noout -ext subjectAltName 2>/dev/null | grep -oE 'IP:[^ ,]+|DNS:[^ ,]+' || true)
  if [[ ! "$san" =~ IP:${OPENBAO_HOST} ]] && [[ ! "$san" =~ DNS:${OPENBAO_HOST} ]]; then
    return 0
  fi
  return 1
}

config_needs_update() {
  local desired
  desired=$(cat <<EOF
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
)
  local current=""
  if [[ -f /opt/openbao/config/config.hcl ]]; then
    current=$(cat /opt/openbao/config/config.hcl)
  fi
  [[ "$current" != "$desired" ]]
}

service_needs_update() {
  local desired
  desired=$(cat <<EOF
[Unit]
Description=OpenBao Secret Management (Podman)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Restart=on-failure
RestartSec=5

ExecStart=/usr/bin/podman run --name openbao \
  --replace \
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
)
  local current=""
  if [[ -f ~/.config/systemd/user/openbao.service ]]; then
    current=$(cat ~/.config/systemd/user/openbao.service)
  fi
  [[ "$current" != "$desired" ]]
}

# Fast path: nothing changed and service is healthy.
if ! cert_needs_renewal && ! config_needs_update && ! service_needs_update; then
  if systemctl --user is-active openbao >/dev/null 2>&1; then
    echo "OpenBao ${VERSION} is already installed, configured, and running; skipping."
    exit 0
  fi
fi

echo "Installing / reconciling OpenBao ${VERSION} via Podman..."

# Generate bootstrap self-signed TLS certificate only if missing or expiring.
if cert_needs_renewal; then
  openssl genrsa -out /opt/openbao/certs/openbao.key 4096 2>/dev/null
  openssl req -new -x509 -days 365 -key /opt/openbao/certs/openbao.key \
    -out /opt/openbao/certs/openbao.crt \
    -subj "/CN=openbao/O=Homelab/C=HU" \
    -addext "subjectAltName=DNS:openbao,DNS:localhost,DNS:homelab-openbao,IP:127.0.0.1,IP:${OPENBAO_HOST}" 2>/dev/null
  chmod 600 /opt/openbao/certs/openbao.key
  echo "Generated bootstrap TLS certificate for ${OPENBAO_HOST}"
else
  echo "Existing TLS certificate is still valid; skipping generation."
fi

# Write configuration only when it changed.
if config_needs_update; then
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
  echo "Wrote OpenBao configuration."
else
  echo "OpenBao configuration is up to date."
fi

# Write systemd service only when it changed.
if service_needs_update; then
  cat > ~/.config/systemd/user/openbao.service << EOF
[Unit]
Description=OpenBao Secret Management (Podman)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Restart=on-failure
RestartSec=5

ExecStart=/usr/bin/podman run --name openbao \
  --replace \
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
  echo "Wrote OpenBao systemd service."
else
  echo "OpenBao systemd service is up to date."
fi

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
ensure_podman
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
