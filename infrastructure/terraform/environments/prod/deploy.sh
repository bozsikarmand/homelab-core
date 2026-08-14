#!/bin/bash
set -euo pipefail

# =============================================================================
# Homelab Core Infrastructure Deploy Script
# =============================================================================
# Loads secrets from Bitwarden Secrets Manager and runs OpenTofu
#
# Prerequisites:
#   - bws CLI installed and configured
#   - BWS_ACCESS_TOKEN environment variable set
#   - BWS_PROJECT_ID environment variable set
#
# Usage:
#   ./deploy.sh plan          # Plan changes
#   ./deploy.sh apply         # Apply changes
#   ./deploy.sh destroy       # Destroy infrastructure
#   ./deploy.sh bootstrap     # Full deploy (OpenBao → creds → secrets → Proxy → APEX)
# =============================================================================

# SSH Configuration (matches terraform.tfvars)
SSH_JUMP_HOST="192.168.1.156"
SSH_BASTION_USER="root"
SSH_BASTION_KEY="$HOME/.ssh/homeserver"
SSH_DEPLOY_KEY="$HOME/.ssh/terraform-deploy"
DEPLOY_USER="deploy"
OPENBAO_IP="192.168.100.20"

# =============================================================================
# OpenTofu helpers
# =============================================================================

init_tofu() {
  # -migrate-state lets us move an existing local state file to the remote
  # backend automatically; -input=false keeps the script non-interactive.
  tofu init -upgrade -migrate-state -input=false "$@"
}

# =============================================================================
# SSH Tunnel management
# =============================================================================

start_ssh_tunnel() {
  # Check if tunnel already exists
  if ss -tln 2>/dev/null | grep -q ':8200 '; then
    echo "SSH tunnel to OpenBao already active (port 8200 in use)."
    return 0
  fi

  echo "Starting SSH tunnel to OpenBao (localhost:8200 -> ${OPENBAO_IP}:8200)..."
  ssh -i "$SSH_BASTION_KEY" \
    -L "8200:${OPENBAO_IP}:8200" \
    "${SSH_BASTION_USER}@${SSH_JUMP_HOST}" \
    -N -f -o StrictHostKeyChecking=accept-new -o ExitOnForwardFailure=yes

  # Wait for tunnel to be ready
  for i in $(seq 1 10); do
    if ss -tln 2>/dev/null | grep -q ':8200 '; then
      echo "SSH tunnel established."
      return 0
    fi
    sleep 0.5
  done
  echo "WARNING: SSH tunnel may not be ready yet."
}

stop_ssh_tunnel() {
  # Kill any ssh tunnel we started (port forwarding to 8200)
  local pids
  pids=$(pgrep -f "ssh.*-L.*8200:${OPENBAO_IP}:8200" || true)
  if [[ -n "$pids" ]]; then
    echo "Stopping SSH tunnel (PID: $pids)..."
    kill "$pids" 2>/dev/null || true
  fi
}

cleanup() {
  stop_ssh_tunnel
}
trap cleanup EXIT

# Check for BWS access token
if [[ -z "${BWS_ACCESS_TOKEN:-}" ]]; then
  echo "ERROR: BWS_ACCESS_TOKEN environment variable not set"
  echo "Set it with: export BWS_ACCESS_TOKEN='your-token'"
  exit 1
fi

# Check for BWS project ID
if [[ -z "${BWS_PROJECT_ID:-}" ]]; then
  echo "ERROR: BWS_PROJECT_ID environment variable not set"
  echo "Find your project ID in Bitwarden Secrets Manager UI"
  exit 1
fi

# Check for bws CLI
if ! command -v bws &> /dev/null; then
  echo "ERROR: bws CLI not found"
  echo "Install it from: https://bitwarden.com/help/secrets-manager-cli/"
  exit 1
fi

# =============================================================================
# Load all secrets from BWS (single API call)
# =============================================================================

echo "Loading secrets from Bitwarden Secrets Manager..."

BWS_SECRETS=$(bws secret list "$BWS_PROJECT_ID" --output json)

# Helper: get secret value by key name
bws_get() {
  local key="$1"
  echo "$BWS_SECRETS" | jq -r --arg k "$key" '.[] | select(.key == $k) | .value // empty'
}

# Helper: get secret UUID by key name
bws_get_id() {
  local key="$1"
  echo "$BWS_SECRETS" | jq -r --arg k "$key" '.[] | select(.key == $k) | .id // empty'
}

# Helper: create or update a BWS secret (delete + create to avoid edit issues)
bws_upsert() {
  local key="$1" value="$2"
  local existing_id
  existing_id=$(bws_get_id "$key")
  if [[ -n "$existing_id" ]]; then
    echo "  Deleting existing BWS secret '$key' (${existing_id:0:8}...)..."
    bws secret delete "$existing_id" > /dev/null 2>&1 || true
  fi
  echo "  Creating BWS secret '$key'..."
  bws secret create "$key" "$value" "$BWS_PROJECT_ID" --output json > /dev/null
}

# Base secrets (always needed)
TF_VAR_proxmox_api_token=$(bws_get "proxmox-api-token")
export TF_VAR_proxmox_api_token
TF_VAR_openbao_admin_password=$(bws_get "openbao-admin-password")
export TF_VAR_openbao_admin_password

# Verify base secrets
if [[ -z "$TF_VAR_proxmox_api_token" ]]; then
  echo "ERROR: 'proxmox-api-token' not found in BWS project"
  exit 1
fi

if [[ -z "$TF_VAR_openbao_admin_password" ]]; then
  echo "ERROR: 'openbao-admin-password' not found in BWS project"
  exit 1
fi

# =============================================================================
# Configure remote Terraform state backend (GitLab-managed state)
# =============================================================================
GITLAB_HOST=$(bws_get "gitlab-host")
GITLAB_PROJECT_ID=$(bws_get "gitlab-project-id")
GITLAB_API_TOKEN=$(bws_get "gitlab-api-token")

if [[ -n "$GITLAB_HOST" && -n "$GITLAB_PROJECT_ID" && -n "$GITLAB_API_TOKEN" ]]; then
  TF_HTTP_ADDRESS="${GITLAB_HOST}/api/v4/projects/${GITLAB_PROJECT_ID}/terraform/state/homelab-core-prod"
  TF_HTTP_LOCK_ADDRESS="${TF_HTTP_ADDRESS}/lock"
  TF_HTTP_UNLOCK_ADDRESS="${TF_HTTP_ADDRESS}/lock"
  TF_HTTP_USERNAME="gitlab-ci-token"
  TF_HTTP_PASSWORD="$GITLAB_API_TOKEN"
  export TF_HTTP_ADDRESS TF_HTTP_LOCK_ADDRESS TF_HTTP_UNLOCK_ADDRESS TF_HTTP_USERNAME TF_HTTP_PASSWORD
  echo "Remote Terraform backend configured: ${TF_HTTP_ADDRESS}"
else
  echo "WARNING: GitLab backend secrets not found in BWS. Falling back to local Terraform state."
  echo "         Set 'gitlab-host', 'gitlab-project-id', and 'gitlab-api-token' in BWS to enable remote state."
fi

# =============================================================================
# Load OpenBao AppRole + Cloudflare secrets (optional)
# =============================================================================

load_full_creds() {
  local role_id secret_id
  role_id=$(bws_get "openbao-approle-role-id")
  secret_id=$(bws_get "openbao-approle-secret-id")

  if [[ -n "$role_id" && -n "$secret_id" ]]; then
    echo "OpenBao AppRole credentials loaded."
    export TF_VAR_openbao_approle_role_id="$role_id"
    export TF_VAR_openbao_approle_secret_id="$secret_id"

    # Cloudflare secrets (needed for Proxy VM)
    local cf_token cf_cert cf_key
    cf_token=$(bws_get "cloudflare-tunnel-token")
    cf_cert=$(bws_get "cloudflare-origin-cert")
    cf_key=$(bws_get "cloudflare-origin-key")

    if [[ -n "$cf_token" ]]; then
      export TF_VAR_cloudflare_tunnel_token="$cf_token"
      [[ -n "$cf_cert" ]] && export TF_VAR_cloudflare_origin_cert="$cf_cert"
      [[ -n "$cf_key" ]] && export TF_VAR_cloudflare_origin_key="$cf_key"
      echo "Cloudflare secrets loaded."
    else
      echo "WARNING: 'cloudflare-tunnel-token' not found in BWS. Proxy VM will deploy without Cloudflare tunnel."
    fi
    return 0
  else
    return 1
  fi
}

set_first_run_mode() {
  echo "First run mode: only OpenBao VM will be deployed."
  # Set dummy VAULT_TOKEN so the vault provider skips auth_login
  # (no vault resources will be created since all have count=0)
  export VAULT_TOKEN="not-configured"
  export TF_VAR_openbao_approle_role_id=""
  export TF_VAR_openbao_approle_secret_id=""
}

# =============================================================================
# Bootstrap: Full first-time setup
# =============================================================================

run_bootstrap() {
  echo "============================================================"
  echo "HOMELAB CORE - BOOTSTRAP"
  echo "============================================================"
  echo ""
  echo "This will:"
  echo "  1. Deploy OpenBao + Proxy VMs"
  echo "  2. Read AppRole credentials from OpenBao"
  echo "  3. Store credentials in BWS"
  echo "  4. Start SSH tunnel to OpenBao"
  echo "  5. Generate secrets + deploy Proxy VM"
  echo "  6. Deploy Oracle APEX stack (DB + Web VMs)"
  echo ""

  read -rp "Continue? [y/N] " confirm
  if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
    echo "Aborted."
    exit 0
  fi

  # --- Pre-step: Load Cloudflare secrets (needed for Proxy VM in Step 1) ---
  local cf_token cf_cert cf_key
  cf_token=$(bws_get "cloudflare-tunnel-token")
  cf_cert=$(bws_get "cloudflare-origin-cert")
  cf_key=$(bws_get "cloudflare-origin-key")

  if [[ -n "$cf_token" ]]; then
    export TF_VAR_cloudflare_tunnel_token="$cf_token"
    [[ -n "$cf_cert" ]] && export TF_VAR_cloudflare_origin_cert="$cf_cert"
    [[ -n "$cf_key" ]] && export TF_VAR_cloudflare_origin_key="$cf_key"
    echo "Cloudflare secrets loaded."
  else
    echo "WARNING: 'cloudflare-tunnel-token' not found in BWS. Proxy will deploy without Cloudflare tunnel."
  fi

  # --- Step 1: Deploy OpenBao + Proxy VMs ---
  echo ""
  echo ">>> Step 1/5: Deploying OpenBao + Proxy VMs..."
  set_first_run_mode
  init_tofu
  tofu apply -auto-approve

  # --- Step 2: Read AppRole credentials ---
  echo ""
  echo ">>> Step 2/5: Reading AppRole credentials from OpenBao VM..."
  local openbao_ip
  openbao_ip=$(tofu output -raw openbao_vm_ip)

  echo "Waiting for OpenBao VM ($openbao_ip) to be ready..."
  local ssh_proxy_cmd="ssh -i $SSH_BASTION_KEY -W %h:%p ${SSH_BASTION_USER}@${SSH_JUMP_HOST}"

  for i in $(seq 1 60); do
    if ssh -i "$SSH_DEPLOY_KEY" \
         -o StrictHostKeyChecking=accept-new \
         -o ConnectTimeout=5 \
         -o ProxyCommand="$ssh_proxy_cmd" \
         "${DEPLOY_USER}@${openbao_ip}" \
         'test -f ~/.openbao/approle-credentials.json' 2>/dev/null; then
      echo "OpenBao VM is ready."
      break
    fi
    if [[ "$i" -eq 60 ]]; then
      echo "ERROR: Timed out waiting for AppRole credentials file (10 min)"
      exit 1
    fi
    echo "  Attempt $i/60 - waiting 10s..."
    sleep 10
  done

  local approle_json
  approle_json=$(ssh -i "$SSH_DEPLOY_KEY" \
    -o StrictHostKeyChecking=accept-new \
    -o ProxyCommand="$ssh_proxy_cmd" \
    "${DEPLOY_USER}@${openbao_ip}" \
    'cat ~/.openbao/approle-credentials.json')

  local role_id secret_id_val
  role_id=$(echo "$approle_json" | jq -r '.role_id')
  secret_id_val=$(echo "$approle_json" | jq -r '.secret_id')

  if [[ -z "$role_id" || "$role_id" == "null" ]]; then
    echo "ERROR: Failed to read AppRole credentials from OpenBao VM"
    exit 1
  fi
  echo "AppRole Role ID: ${role_id:0:8}..."

  # --- Step 3: Store in BWS ---
  echo ""
  echo ">>> Step 3/5: Storing AppRole credentials in BWS..."
  # Re-fetch BWS secrets list so bws_get_id sees any previously created entries
  BWS_SECRETS=$(bws secret list "$BWS_PROJECT_ID" --output json)
  bws_upsert "openbao-approle-role-id" "$role_id"
  bws_upsert "openbao-approle-secret-id" "$secret_id_val"
  echo "AppRole credentials stored in BWS."

  # Load Cloudflare secrets from BWS
  local cf_token cf_cert cf_key
  cf_token=$(bws_get "cloudflare-tunnel-token")
  cf_cert=$(bws_get "cloudflare-origin-cert")
  cf_key=$(bws_get "cloudflare-origin-key")

  if [[ -n "$cf_token" ]]; then
    export TF_VAR_cloudflare_tunnel_token="$cf_token"
    [[ -n "$cf_cert" ]] && export TF_VAR_cloudflare_origin_cert="$cf_cert"
    [[ -n "$cf_key" ]] && export TF_VAR_cloudflare_origin_key="$cf_key"
    echo "Cloudflare secrets loaded."
  else
    echo "WARNING: 'cloudflare-tunnel-token' not found in BWS."
  fi

  # --- Step 4: SSH Tunnel ---
  echo ""
  echo ">>> Step 4/5: Starting SSH tunnel to OpenBao..."
  ssh -i "$SSH_BASTION_KEY" \
    -L "8200:${openbao_ip}:8200" \
    "${SSH_BASTION_USER}@${SSH_JUMP_HOST}" \
    -N -f
  echo "SSH tunnel established (localhost:8200 -> ${openbao_ip}:8200)"

  # --- Step 5: Re-run with real credentials ---
  echo ""
  echo ">>> Step 5/6: Generating secrets + deploying Proxy VM..."
  unset VAULT_TOKEN
  export TF_VAR_openbao_approle_role_id="$role_id"
  export TF_VAR_openbao_approle_secret_id="$secret_id_val"
  tofu apply -auto-approve

  # --- Step 6: Deploy oracle-apex-prod ---
  echo ""
  echo ">>> Step 6/6: Deploying Oracle APEX stack..."
  local apex_dir="$HOME/Projects/oracle-apex-prod/infrastructure/terraform/environments/prod"
  if [[ ! -d "$apex_dir" ]]; then
    echo "WARNING: oracle-apex-prod not found at $apex_dir"
    echo "Skipping Phase 3. Deploy manually when ready."
  else
    # oracle-apex-prod uses different TF_VAR names for AppRole
    export TF_VAR_openbao_role_id="$role_id"
    export TF_VAR_openbao_secret_id="$secret_id_val"

    pushd "$apex_dir" > /dev/null
    init_tofu
    tofu apply -auto-approve
    popd > /dev/null

    echo "Oracle APEX stack deployed."
  fi

  # --- Done ---
  echo ""
  echo "============================================================"
  echo "BOOTSTRAP COMPLETE"
  echo "============================================================"
  echo ""
  echo "Verify:"
  echo "  OpenBao UI:  https://localhost:8200/ui"
  echo "  APEX:        https://apex.armands.dev"
  echo ""
  echo "For future runs, just run: ./deploy.sh plan"
  echo "============================================================"
}

# =============================================================================
# Main
# =============================================================================

COMMAND="${1:-plan}"

# Bootstrap is handled separately (has its own tofu calls)
if [[ "$COMMAND" == "bootstrap" ]]; then
  run_bootstrap
  exit 0
fi

# Normal mode: load AppRole creds or set first-run mode
if load_full_creds; then
  start_ssh_tunnel
else
  set_first_run_mode
fi

echo "Secrets loaded successfully."
echo ""

# Ensure providers are up to date
init_tofu

# Run tofu with provided arguments
case "$COMMAND" in
  plan)
    echo "Running: tofu plan"
    tofu plan
    ;;
  apply)
    echo "Running: tofu apply"
    tofu apply
    ;;
  destroy)
    echo "Running: tofu destroy"
    tofu destroy
    ;;
  *)
    echo "Usage: $0 {plan|apply|destroy|bootstrap}"
    exit 1
    ;;
esac
