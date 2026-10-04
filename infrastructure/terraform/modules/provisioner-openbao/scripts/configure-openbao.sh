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

# Strict input validators
validate_name() {
  local name="$1" desc="$2"
  if [[ -z "$name" || ! "$name" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo "ERROR: Invalid $desc: $name" >&2
    exit 1
  fi
}

validate_kv_path() { validate_name "$1" "KV path"; }
validate_approle_name() { validate_name "$1" "AppRole name"; }

validate_shamir() {
  local val="$1" desc="$2"
  if [[ ! "$val" =~ ^[1-9]$ ]]; then
    echo "ERROR: $desc must be a single digit between 1 and 9" >&2
    exit 1
  fi
}

validate_bool() {
  local val="$1" desc="$2"
  if [[ "$val" != "true" && "$val" != "false" ]]; then
    echo "ERROR: $desc must be 'true' or 'false'" >&2
    exit 1
  fi
}

validate_version() {
  local val="$1"
  if [[ -z "$val" || ! "$val" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9._-]+)?(\+[a-zA-Z0-9._-]+)?$ ]]; then
    echo "ERROR: Invalid version: $val" >&2
    exit 1
  fi
}

validate_ip() {
  local input="$1"
  local ip cidr
  ip="${input%/*}"
  cidr="${input#"$ip"}"
  if [[ -n "$cidr" && ! "$cidr" =~ ^/([0-9]|[12][0-9]|3[0-2])$ ]]; then
    echo "ERROR: Invalid CIDR suffix: $input" >&2
    exit 1
  fi
  if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: Invalid IP address: $input" >&2
    exit 1
  fi
  local IFS='.'
  local -a octets
  read -ra octets <<< "$ip"
  for octet in "${octets[@]}"; do
    if (( 10#$octet > 255 )); then
      echo "ERROR: Invalid IP address: $input" >&2
      exit 1
    fi
  done
}

# Read inputs from environment variables with sensible defaults
KV_PATH="${KV_PATH:-secret}"
APPROLE_NAME="${APPROLE_NAME:-provisioner}"
POLICIES="${POLICIES:-default}"
ADMIN_PASSWORD=""
ADMIN_PASSWORD_B64="${ADMIN_PASSWORD_B64:-}"
ALLOWED_IPS="${ALLOWED_IPS:-}"
OPENBAO_HOST="${OPENBAO_HOST:-}"
ENABLE_TLS="${ENABLE_TLS:-true}"
ENABLE_DATABASE_ENGINE="${ENABLE_DATABASE_ENGINE:-false}"
ENABLE_AUDIT_LOG="${ENABLE_AUDIT_LOG:-true}"
SHAMIR_SHARES="${SHAMIR_SHARES:-3}"
SHAMIR_THRESHOLD="${SHAMIR_THRESHOLD:-2}"
OPENBAO_VERSION="${OPENBAO_VERSION:-2.1.0}"

# Validate all controlled inputs
validate_kv_path "$KV_PATH"
validate_approle_name "$APPROLE_NAME"
validate_bool "$ENABLE_TLS" "enable-tls"
validate_bool "$ENABLE_DATABASE_ENGINE" "enable-database-engine"
validate_bool "$ENABLE_AUDIT_LOG" "enable-audit-log"
validate_shamir "$SHAMIR_SHARES" "shamir-shares"
validate_shamir "$SHAMIR_THRESHOLD" "shamir-threshold"
validate_version "$OPENBAO_VERSION"

# Decode base64 password if provided
if [[ -n "$ADMIN_PASSWORD_B64" ]]; then
  ADMIN_PASSWORD=$(printf '%s' "$ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
    echo "ERROR: Failed to decode base64 password" >&2; exit 1
  }
  if [[ -z "$ADMIN_PASSWORD" ]]; then
    echo "ERROR: Decoded password is empty" >&2; exit 1
  fi
fi

# Get host IP if not specified
if [[ -z "$OPENBAO_HOST" ]]; then
  OPENBAO_HOST="$(hostname -I | awk '{print $1}')"
fi
validate_ip "$OPENBAO_HOST"

export BAO_ADDR="https://127.0.0.1:8200"
# Use -k for self-signed cert on localhost
export CURL_OPTS="-sk"

# Wait for OpenBao to be ready
echo "Waiting for OpenBao to be ready..."
for i in {1..30}; do
  if curl $CURL_OPTS --max-time 2 "${BAO_ADDR}/v1/sys/health" >/dev/null 2>&1; then
    echo "OpenBao is ready!"
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "ERROR: OpenBao not responding after 30 attempts"
    exit 1
  fi
  echo "Attempt $i/30 - waiting..."
  sleep 2
done

echo "Configuring OpenBao..."

# Use a separate credentials directory (not mounted into container, avoids SELinux issues)
CREDS_DIR="$HOME/.openbao"
mkdir -p "$CREDS_DIR"
chmod 700 "$CREDS_DIR"

# Check if already initialized
INIT_STATUS=$(curl $CURL_OPTS "${BAO_ADDR}/v1/sys/init" | jq -r '.initialized')

if [[ "$INIT_STATUS" == "false" ]]; then
  echo "Initializing OpenBao..."

  # Initialize with configurable Shamir shares (enterprise: 5 shares, 3 threshold)
  echo "Shamir config: ${SHAMIR_SHARES} shares, ${SHAMIR_THRESHOLD} threshold"
  INIT_OUTPUT=$(curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/init" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --argjson shares "$SHAMIR_SHARES" --argjson threshold "$SHAMIR_THRESHOLD" '{"secret_shares": $shares, "secret_threshold": $threshold}')")

  # Save init output (restricted permissions — contains root token and unseal keys)
  # Also record the unseal threshold so the auto-unseal script knows how many keys to use.
  echo "$INIT_OUTPUT" | jq --argjson threshold "$SHAMIR_THRESHOLD" '. + {keys_threshold: $threshold}' > "$CREDS_DIR/init-output.json"
  chmod 600 "$CREDS_DIR/init-output.json"
  echo "WARNING: Root token and unseal keys stored in $CREDS_DIR/init-output.json"
  echo "         Consider revoking the root token after setup: bao token revoke <root_token>"

  ROOT_TOKEN=$(echo "$INIT_OUTPUT" | jq -r '.root_token')

  echo "Unsealing OpenBao (${SHAMIR_THRESHOLD} of ${SHAMIR_SHARES} keys)..."
  for i in $(seq 0 $((SHAMIR_THRESHOLD - 1))); do
    UNSEAL_KEY=$(echo "$INIT_OUTPUT" | jq -r ".keys[$i]")
    UNSEAL_RESULT=$(curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/unseal" \
      -H "Content-Type: application/json" \
      -d "$(jq -n --arg key "$UNSEAL_KEY" '{"key": $key}')")
    echo "  Key $((i+1))/${SHAMIR_THRESHOLD}: sealed=$(echo "$UNSEAL_RESULT" | jq -r '.sealed')"
  done
else
  echo "OpenBao already initialized"

  if [[ -f "$CREDS_DIR/init-output.json" ]]; then
    ROOT_TOKEN=$(jq -r '.root_token' "$CREDS_DIR/init-output.json")

    # Check if sealed — unseal with threshold number of keys
    SEALED=$(curl $CURL_OPTS "${BAO_ADDR}/v1/sys/seal-status" | jq -r '.sealed')
    if [[ "$SEALED" == "true" ]]; then
      THRESHOLD=$(jq -r '.keys_threshold // 2' "$CREDS_DIR/init-output.json")
      echo "Unsealing OpenBao (${THRESHOLD} keys)..."
      for i in $(seq 0 $((THRESHOLD - 1))); do
        UNSEAL_KEY=$(jq -r ".keys[$i]" "$CREDS_DIR/init-output.json")
        UNSEAL_RESULT=$(curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/unseal" \
          -H "Content-Type: application/json" \
          -d "$(jq -n --arg key "$UNSEAL_KEY" '{"key": $key}')")
        echo "  Key $((i+1))/${THRESHOLD}: sealed=$(echo "$UNSEAL_RESULT" | jq -r '.sealed')"
      done
    fi
  else
    echo "ERROR: Cannot find init-output.json"
    exit 1
  fi
fi

export BAO_TOKEN="$ROOT_TOKEN"

# Verify unsealed
echo "Verifying unseal status..."
for i in {1..10}; do
  HEALTH=$(curl $CURL_OPTS "${BAO_ADDR}/v1/sys/health" 2>/dev/null)
  SEALED=$(echo "$HEALTH" | jq -r '.sealed' 2>/dev/null)
  INIT=$(echo "$HEALTH" | jq -r '.initialized' 2>/dev/null)
  if [[ "$SEALED" == "false" && "$INIT" == "true" ]]; then
    echo "OpenBao is initialized and unsealed!"
    break
  fi
  if [[ $i -eq 10 ]]; then
    echo "ERROR: OpenBao is still sealed after unseal attempts"
    echo "Health: $HEALTH"
    exit 1
  fi
  echo "Waiting for unseal to complete... ($i/10)"
  sleep 2
done

# Verify root token works
echo "Verifying root token..."
TOKEN_CHECK=$(curl $CURL_OPTS "${BAO_ADDR}/v1/auth/token/lookup-self" \
  -H "X-Vault-Token: ${BAO_TOKEN}" 2>/dev/null)
TOKEN_VALID=$(echo "$TOKEN_CHECK" | jq -r '.data.id // empty' 2>/dev/null)
if [[ -z "$TOKEN_VALID" ]]; then
  echo "ERROR: Root token verification failed"
  echo "Response: $TOKEN_CHECK"
  exit 1
fi
echo "Root token verified successfully."

# Enable KV v2 secrets engine
echo "Enabling KV v2 secrets engine at ${KV_PATH}..."
KV_RESULT=$(curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/sys/mounts/${KV_PATH}" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"type": "kv", "options": {"version": "2"}}' 2>/dev/null)
if echo "$KV_RESULT" | jq -e '.errors' >/dev/null 2>&1; then
  # Check if already mounted (not an error)
  if echo "$KV_RESULT" | grep -q "existing mount"; then
    echo "KV engine already mounted at ${KV_PATH}."
  else
    echo "WARNING: KV mount result: $KV_RESULT"
  fi
else
  echo "KV v2 engine mounted at ${KV_PATH}."
fi

# Enable Transit secret engine (for config encryption)
echo "Enabling Transit secret engine..."
curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/sys/mounts/transit" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"type": "transit"}' 2>/dev/null || true

# Create encryption key for config
curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/transit/keys/config-encryption" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"type": "aes256-gcm96"}' 2>/dev/null || true
echo "Transit engine enabled with config-encryption key."

# Enable Database secret engine (if requested)
if [[ "$ENABLE_DATABASE_ENGINE" == "true" ]]; then
  echo "Enabling Database secret engine..."
  curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/sys/mounts/database" \
    -H "X-Vault-Token: ${BAO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"type": "database"}' || true
  echo "Database secret engine enabled."
fi

# Enable audit logging
if [[ "$ENABLE_AUDIT_LOG" == "true" ]]; then
  echo "Enabling audit logging..."
  curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/audit/file" \
    -H "X-Vault-Token: ${BAO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"type": "file", "options": {"file_path": "/openbao/logs/audit.log", "log_raw": false}}' || true
  echo "Audit logging enabled."
fi

# Enable AppRole auth
echo "Enabling AppRole auth..."
curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/sys/auth/approle" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"type": "approle"}' || true

# Create policy for secrets access
echo "Creating policy..."

DB_POLICY=""
if [[ "$ENABLE_DATABASE_ENGINE" == "true" ]]; then
  DB_POLICY=$(cat << 'DBEOF'

path "database/config/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "database/roles/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "database/creds/*" {
  capabilities = ["read"]
}
path "database/rotate-root/*" {
  capabilities = ["create", "update"]
}
path "sys/leases/revoke" {
  capabilities = ["update"]
}
path "sys/leases/renew" {
  capabilities = ["update"]
}
DBEOF
  )
fi

# Security-follow-ups #3: the AppRole is pinned to the platform subtree it
# actually uses (the app reads/writes orchestrator/platform/* only). The
# previous policy granted CRUD on the ENTIRE secret/* tree — including
# orchestrator/infra/*, which is root/break-glass only.
POLICY_HCL=$(cat << EOF
path "${KV_PATH}/data/orchestrator/platform/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "${KV_PATH}/metadata/orchestrator/platform/*" {
  capabilities = ["list", "read", "delete"]
}
path "transit/encrypt/*" {
  capabilities = ["update"]
}
path "transit/decrypt/*" {
  capabilities = ["update"]
}
path "transit/keys/*" {
  capabilities = ["read"]
}
${DB_POLICY}
EOF
)

curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/policies/acl/${APPROLE_NAME}-policy" \
  -H "X-Vault-Token: ${BAO_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{\"policy\": $(echo "$POLICY_HCL" | jq -Rs .)}"

# Create AppRole (idempotent)
echo "Creating AppRole: ${APPROLE_NAME}..."
if curl $CURL_OPTS --fail --max-time 2 "${BAO_ADDR}/v1/auth/approle/role/${APPROLE_NAME}" \
     -H "X-Vault-Token: ${BAO_TOKEN}" >/dev/null 2>&1; then
  echo "AppRole ${APPROLE_NAME} already exists."
else
  # The orchestrator holds this token in its DB and never renews it, so a
  # short TTL silently kills every authenticated OpenBao call hours later
  # (health still passes — sys/health is unauthenticated). Issue long-lived
  # periodic tokens instead; rotate via the platform's secret rotation.
  # (Comment must stay ABOVE the command — a comment inside a backslash
  # continuation breaks it and the -d payload never reaches curl.)
  curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/auth/approle/role/${APPROLE_NAME}" \
    -H "X-Vault-Token: ${BAO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg policy "${APPROLE_NAME}-policy" '{"policies": [$policy], "token_ttl": "720h", "token_max_ttl": "720h", "period": "24h"}')"
  echo "AppRole ${APPROLE_NAME} created."
fi

# Get Role ID
ROLE_ID=$(curl $CURL_OPTS "${BAO_ADDR}/v1/auth/approle/role/${APPROLE_NAME}/role-id" \
  -H "X-Vault-Token: ${BAO_TOKEN}" | jq -r '.data.role_id')

# Generate Secret ID
SECRET_ID=$(curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/auth/approle/role/${APPROLE_NAME}/secret-id" \
  -H "X-Vault-Token: ${BAO_TOKEN}" | jq -r '.data.secret_id')

# Validate credentials before saving
if [[ -z "$ROLE_ID" || "$ROLE_ID" == "null" || -z "$SECRET_ID" || "$SECRET_ID" == "null" ]]; then
  echo "ERROR: Failed to obtain valid AppRole credentials (role_id='${ROLE_ID}', secret_id='${SECRET_ID}')" >&2
  exit 1
fi

# Save AppRole credentials
jq -n \
  --arg role_id "$ROLE_ID" \
  --arg secret_id "$SECRET_ID" \
  --arg approle_name "$APPROLE_NAME" \
  --arg mount_path "$KV_PATH" \
  '{role_id: $role_id, secret_id: $secret_id, approle_name: $approle_name, mount_path: $mount_path}' \
  > "$CREDS_DIR/approle-credentials.json"
chmod 600 "$CREDS_DIR/approle-credentials.json"

# ============================================
# HARDENING SECTION
# ============================================

# Create admin user if password provided
if [[ -n "$ADMIN_PASSWORD" ]]; then
  echo ""
  echo "=== Setting up admin user ==="

  # Enable userpass auth if not already enabled
  curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/sys/auth/userpass" \
    -H "X-Vault-Token: ${BAO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"type": "userpass"}' 2>/dev/null || true

  # Create admin policy
  ADMIN_POLICY=$(cat << 'ADMINPOLICYEOF'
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
ADMINPOLICYEOF
)

  curl $CURL_OPTS -X PUT "${BAO_ADDR}/v1/sys/policies/acl/admin" \
    -H "X-Vault-Token: ${BAO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "{\"policy\": $(echo "$ADMIN_POLICY" | jq -Rs .)}"

  # Create admin user (idempotent; use jq to properly escape password with special characters)
  if curl $CURL_OPTS --fail --max-time 2 "${BAO_ADDR}/v1/auth/userpass/users/admin" \
       -H "X-Vault-Token: ${BAO_TOKEN}" >/dev/null 2>&1; then
    echo "Admin user already exists."
  else
    curl $CURL_OPTS -X POST "${BAO_ADDR}/v1/auth/userpass/users/admin" \
      -H "X-Vault-Token: ${BAO_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "$(jq -n --arg pw "$ADMIN_PASSWORD" '{"password": $pw, "policies": ["admin"]}')"
    echo "Admin user created."
  fi

  # Save admin credentials (use jq to properly escape)
  jq -n --arg pw "$ADMIN_PASSWORD" '{"username": "admin", "password": $pw}' > "$CREDS_DIR/admin-credentials.json"
  chmod 600 "$CREDS_DIR/admin-credentials.json"
  echo "Admin user created."
fi

# Configure firewall if allowed IPs provided
if [[ -n "$ALLOWED_IPS" ]]; then
  echo ""
  echo "=== Configuring firewall ==="

  # Remove open ports
  sudo firewall-cmd --permanent --remove-port=8200/tcp 2>/dev/null || true
  sudo firewall-cmd --permanent --remove-port=8201/tcp 2>/dev/null || true

  # Always allow localhost
  sudo firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="127.0.0.1" port port="8200" protocol="tcp" accept' 2>/dev/null || true

  # Add allowed IPs (validated)
  IFS=',' read -ra IPS <<< "$ALLOWED_IPS"
  for ip in "${IPS[@]}"; do
    ip=$(echo "$ip" | xargs)  # trim whitespace
    [[ -z "$ip" ]] && continue
    validate_ip "$ip"
    echo "  Allowing IP: $ip"
    sudo firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${ip}\" port port=\"8200\" protocol=\"tcp\" accept" 2>/dev/null || true
  done

  sudo firewall-cmd --reload
  echo "Firewall configured."
fi

# Enable TLS
if [[ "$ENABLE_TLS" == "true" ]]; then
  echo ""
  echo "=== Enabling TLS ==="

  CERT_DIR="/opt/openbao/certs"
  mkdir -p "$CERT_DIR"

  # Idempotency guard: skip cert generation if valid certs already exist
  if [[ -f "$CERT_DIR/openbao.crt" && -f "$CERT_DIR/openbao.key" ]] && \
     openssl x509 -checkend 86400 -noout -in "$CERT_DIR/openbao.crt" 2>/dev/null; then
    echo "TLS certificates already present and valid; skipping generation."
  else

  # Generate private key and self-signed certificate
  openssl genrsa -out "$CERT_DIR/openbao.key" 4096 2>/dev/null
  openssl req -new -x509 -days 365 -key "$CERT_DIR/openbao.key" \
    -out "$CERT_DIR/openbao.crt" \
    -subj "/CN=openbao/O=Homelab/C=HU" \
    -addext "subjectAltName=DNS:openbao,DNS:localhost,DNS:homelab-openbao,IP:127.0.0.1,IP:${OPENBAO_HOST}" 2>/dev/null

    chmod 600 "$CERT_DIR/openbao.key"
    chmod 644 "$CERT_DIR/openbao.crt"
    echo "TLS certificates generated."
  fi

  # Update OpenBao config for TLS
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
  --network=host \\
  --userns=keep-id \\
  -v /opt/openbao/config:/openbao/config:z \\
  -v /opt/openbao/data:/openbao/data:z \\
  -v /opt/openbao/logs:/openbao/logs:z \\
  -v /opt/openbao/certs:/openbao/certs:z \\
  --cap-add=IPC_LOCK \\
  --entrypoint bao \\
  docker.io/openbao/openbao:${OPENBAO_VERSION} server -config=/openbao/config/config.hcl

ExecStop=/usr/bin/podman stop openbao

[Install]
WantedBy=default.target
EOF

  # Update auto-unseal script to use HTTPS
  cat > ~/.local/bin/openbao-unseal.sh << 'UNSEALEOF'
#!/bin/bash
set -euo pipefail

CREDS_DIR="$HOME/.openbao"
BAO_ADDR="https://127.0.0.1:8200"

# Wait for OpenBao API to be reachable (works even while sealed)
for i in {1..60}; do
  if curl -sk --max-time 2 "${BAO_ADDR}/v1/sys/seal-status" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

# Check seal status
SEAL_STATUS=$(curl -sk --max-time 2 "${BAO_ADDR}/v1/sys/seal-status" 2>/dev/null || true)
SEALED=$(echo "$SEAL_STATUS" | jq -r '.sealed' 2>/dev/null || echo "unknown")

if [[ "$SEALED" == "true" ]]; then
  if [[ -f "$CREDS_DIR/init-output.json" ]]; then
    echo "Unsealing OpenBao..."
    # Prefer the threshold recorded at init time; fall back to the live seal-status value.
    THRESHOLD=$(jq -r '.keys_threshold // empty' "$CREDS_DIR/init-output.json" 2>/dev/null || true)
    if [[ -z "$THRESHOLD" || "$THRESHOLD" == "null" ]]; then
      THRESHOLD=$(echo "$SEAL_STATUS" | jq -r '.t' 2>/dev/null || echo "2")
    fi
    for i in $(seq 0 $((THRESHOLD - 1))); do
      UNSEAL_KEY=$(jq -r ".keys[$i]" "$CREDS_DIR/init-output.json")
      curl -sk -X PUT "${BAO_ADDR}/v1/sys/unseal" \
        -H "Content-Type: application/json" \
        -d "$(jq -n --arg key "$UNSEAL_KEY" '{"key": $key}')" >/dev/null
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

  # Systemd user unit to auto-unseal after boot/login
  mkdir -p ~/.config/systemd/user
  cat > ~/.config/systemd/user/openbao-unseal.service << EOF
[Unit]
Description=OpenBao auto-unseal
After=network-online.target openbao.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=%h/.local/bin/openbao-unseal.sh

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable openbao-unseal.service

  # Ensure XDG_RUNTIME_DIR is set
  USER_ID=$(id -u)
  export XDG_RUNTIME_DIR="/run/user/${USER_ID}"

  # Reload and restart
  systemctl --user daemon-reload
  systemctl --user restart openbao

  echo "Waiting for OpenBao to restart with TLS..."
  sleep 5

  # Wait and unseal
  for i in {1..30}; do
    if curl -sk --max-time 2 "https://127.0.0.1:8200/v1/sys/health" >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done

  # Unseal after restart
  SEALED=$(curl -sk "https://127.0.0.1:8200/v1/sys/seal-status" 2>/dev/null | jq -r '.sealed' 2>/dev/null || echo "unknown")
  if [[ "$SEALED" == "true" ]]; then
    echo "Unsealing after TLS restart..."
    curl -sk -X PUT "https://127.0.0.1:8200/v1/sys/unseal" \
      -H "Content-Type: application/json" \
      -d "$(jq -n --arg key "$UNSEAL_KEY" '{"key": $key}')" >/dev/null
  fi

  echo "TLS enabled and OpenBao restarted."
fi

# Restart unseal service so it picks up the newly created init-output.json
# (it may have failed on first boot when init-output.json didn't exist yet)
systemctl --user restart openbao-unseal 2>/dev/null || true

echo ""
echo "============================================"
echo "OpenBao configuration complete!"
echo "============================================"
echo ""
echo "AppRole credentials: $CREDS_DIR/approle-credentials.json"
echo "  Role ID: ${ROLE_ID}"
echo "  Secret ID: ${SECRET_ID}"
echo ""
if [[ -n "$ADMIN_PASSWORD" ]]; then
  echo "Admin credentials: $CREDS_DIR/admin-credentials.json"
  echo "  Username: admin"
  echo ""
fi
if [[ "$ENABLE_TLS" == "true" ]]; then
  echo "API URL: https://${OPENBAO_HOST}:8200"
  echo "UI URL:  https://${OPENBAO_HOST}:8200/ui"
else
  echo "API URL: http://${OPENBAO_HOST}:8200"
  echo "UI URL:  http://${OPENBAO_HOST}:8200/ui"
fi
echo ""
echo "Root token: $CREDS_DIR/init-output.json"
echo "============================================"
