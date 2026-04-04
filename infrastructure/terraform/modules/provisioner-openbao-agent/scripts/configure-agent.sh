#!/bin/bash
set -euo pipefail

# Configure OpenBao Agent with AppRole auto-auth and secret templates
# Usage: configure-agent.sh --openbao-addr <addr> --role-id <id> --secret-id <id> [options]

LOG_FILE="/var/log/openbao-agent-configure.log"
exec > >(tee -a "$LOG_FILE") 2>&1

OPENBAO_ADDR=""
ROLE_ID=""
SECRET_ID=""
SKIP_TLS_VERIFY="false"

while [[ $# -gt 0 ]]; do
  case $1 in
    --openbao-addr) OPENBAO_ADDR="$2"; shift 2 ;;
    --role-id) ROLE_ID="$2"; shift 2 ;;
    --secret-id) SECRET_ID="$2"; shift 2 ;;
    --skip-tls-verify) SKIP_TLS_VERIFY="$2"; shift 2 ;;
    *) echo "ERROR: Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$OPENBAO_ADDR" || -z "$ROLE_ID" || -z "$SECRET_ID" ]]; then
  echo "ERROR: --openbao-addr, --role-id, and --secret-id are required" >&2
  exit 1
fi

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
