#!/bin/bash
set -euo pipefail

# Configure OpenBao Agent with AppRole auto-auth and secret templates
# Usage: configure-agent.sh --openbao-addr <addr> --role-id <id> --secret-id <id> [options]

LOG_FILE="/var/log/openbao-agent-configure.log"
exec > >(tee -a "$LOG_FILE") 2>&1

OPENBAO_ADDR="${OPENBAO_ADDR:-}"
ROLE_ID_B64="${ROLE_ID_B64:-}"
SECRET_ID_B64="${SECRET_ID_B64:-}"
SKIP_TLS_VERIFY="${SKIP_TLS_VERIFY:-false}"
SERVICE_ID="${SERVICE_ID:-}"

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

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_url "$OPENBAO_ADDR" "OpenBao address"
validate_bool "$SKIP_TLS_VERIFY" "skip-tls-verify"
validate_non_empty "$ROLE_ID_B64" "Role ID (base64)"
validate_non_empty "$SECRET_ID_B64" "Secret ID (base64)"

# Decode secret inputs safely
ROLE_ID=$(printf '%s' "$ROLE_ID_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode Role ID" >&2
  exit 1
}
SECRET_ID=$(printf '%s' "$SECRET_ID_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode Secret ID" >&2
  exit 1
}

validate_non_empty "$ROLE_ID" "Decoded Role ID"
validate_non_empty "$SECRET_ID" "Decoded Secret ID"

echo "=== Configuring OpenBao Agent ==="
echo "  OpenBao: $OPENBAO_ADDR"
echo "  TLS verify skip: $SKIP_TLS_VERIFY"

AGENT_DIR="/etc/openbao-agent"
TEMPLATE_DIR="${AGENT_DIR}/templates"
OUTPUT_DIR="/var/lib/openbao-agent/rendered"

sudo mkdir -p "$TEMPLATE_DIR" "$OUTPUT_DIR"

# Write AppRole credentials securely
sudo tee "${AGENT_DIR}/role-id" > /dev/null <<< "$ROLE_ID"
sudo tee "${AGENT_DIR}/secret-id" > /dev/null <<< "$SECRET_ID"
sudo chmod 600 "${AGENT_DIR}/role-id" "${AGENT_DIR}/secret-id"
sudo chown openbao-agent:openbao-agent "${AGENT_DIR}/role-id" "${AGENT_DIR}/secret-id"

# Build TLS config
TLS_CONFIG=""
if [[ "$SKIP_TLS_VERIFY" == "true" ]]; then
  TLS_CONFIG='tls_skip_verify = true'
fi

# Write agent configuration
sudo tee "${AGENT_DIR}/agent.hcl" > /dev/null << EOHCL
pid_file = "/var/run/openbao-agent.pid"

vault {
  address = "${OPENBAO_ADDR}"
  ${TLS_CONFIG}
}

auto_auth {
  method "approle" {
    config = {
      role_id_file_path   = "${AGENT_DIR}/role-id"
      secret_id_file_path = "${AGENT_DIR}/secret-id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path = "${AGENT_DIR}/token"
      mode = 0600
    }
  }
}

# Template rendering — populated by Terraform provisioner
EOHCL

sudo chmod 640 "${AGENT_DIR}/agent.hcl"
sudo chown openbao-agent:openbao-agent "${AGENT_DIR}/agent.hcl"

# Create systemd service
sudo tee /etc/systemd/system/openbao-agent.service > /dev/null << EOSERVICE
[Unit]
Description=OpenBao Agent
Documentation=https://openbao.org/docs/agent
After=network-online.target
Wants=network-online.target

[Service]
User=openbao-agent
Group=openbao-agent
Environment="SERVICE_ID=${SERVICE_ID}"
ExecStart=/usr/local/bin/bao agent -config=${AGENT_DIR}/agent.hcl
ExecReload=/bin/kill -HUP \$MAINPID
KillSignal=SIGTERM
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

# Hardening
ProtectSystem=full
ProtectHome=true
NoNewPrivileges=true
PrivateDevices=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOSERVICE

echo "OpenBao Agent configured"
