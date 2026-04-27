#!/bin/bash
set -euo pipefail

# Parse arguments
REALM=""
CLIENT_ID=""
REDIRECT_URIS=""
ADMIN_USER="admin"
ADMIN_PASSWORD=""
ORCHESTRATOR_ADMIN_EMAIL=""
ORCHESTRATOR_ADMIN_PASSWORD=""
ORCHESTRATOR_URL=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --realm) REALM="$2"; shift 2 ;;
    --client-id) CLIENT_ID="$2"; shift 2 ;;
    --redirect-uris) REDIRECT_URIS="$2"; shift 2 ;;
    --admin-user) ADMIN_USER="$2"; shift 2 ;;
    --admin-password) ADMIN_PASSWORD="$2"; shift 2 ;;
    --orchestrator-admin-email) ORCHESTRATOR_ADMIN_EMAIL="$2"; shift 2 ;;
    --orchestrator-admin-password) ORCHESTRATOR_ADMIN_PASSWORD="$2"; shift 2 ;;
    --orchestrator-url) ORCHESTRATOR_URL="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# Validate identifier (alphanumeric, hyphen, underscore only)
validate_identifier() {
  if ! [[ "$1" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo "ERROR: Invalid identifier: $1 (only alphanumeric, hyphen, underscore allowed)" >&2
    exit 1
  fi
}

if [[ -z "$REALM" || -z "$ADMIN_PASSWORD" ]]; then
  echo "Usage: $0 --realm <realm> --admin-password <password> [--client-id <client>] [--redirect-uris <uris>]"
  exit 1
fi

validate_identifier "$REALM"
validate_identifier "$ADMIN_USER"
if [[ -n "$CLIENT_ID" ]]; then
  validate_identifier "$CLIENT_ID"
fi

echo "Configuring Keycloak realm: ${REALM}..."

# Wait for Keycloak to be ready
echo "Waiting for Keycloak to be ready..."
for i in {1..30}; do
  if podman exec keycloak /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master --user "$ADMIN_USER" --password "$ADMIN_PASSWORD" 2>/dev/null; then
    echo "Keycloak is ready"
    break
  fi
  echo "Waiting... ($i/30)"
  sleep 10
done

# Create realm
echo "Creating realm: ${REALM}"
podman exec keycloak /opt/keycloak/bin/kcadm.sh create realms -s realm="${REALM}" -s enabled=true 2>/dev/null || echo "Realm may already exist"

# Create client if specified
if [[ -n "$CLIENT_ID" ]]; then
  echo "Creating client: ${CLIENT_ID}"

  # Build redirect URIs JSON array
  REDIRECT_JSON="[]"
  if [[ -n "$REDIRECT_URIS" ]]; then
    IFS=',' read -ra URIS <<< "$REDIRECT_URIS"
    REDIRECT_JSON=$(printf '%s\n' "${URIS[@]}" | jq -R . | jq -s .)
  fi

  # Create public client with PKCE
  podman exec keycloak /opt/keycloak/bin/kcadm.sh create clients -r "${REALM}" \
    -s clientId="${CLIENT_ID}" \
    -s enabled=true \
    -s publicClient=true \
    -s 'redirectUris='"${REDIRECT_JSON}"'' \
    -s 'webOrigins=["+"]' \
    -s standardFlowEnabled=true \
    -s directAccessGrantsEnabled=true \
    -s 'attributes={"pkce.code.challenge.method":"S256"}' \
    2>/dev/null || echo "Client may already exist"
    # directAccessGrantsEnabled=true is required by the orchestrator's
    # POST /auth/verify-password endpoint, which uses the OAuth2
    # Resource Owner Password Credentials grant against Keycloak's
    # token endpoint to verify SSO users' passwords. With it disabled
    # the call returns 401 even for correct credentials.
fi

# Create default roles
echo "Creating default roles..."
for role in admin operator viewer; do
  podman exec keycloak /opt/keycloak/bin/kcadm.sh create roles -r "${REALM}" -s name="${role}" 2>/dev/null || true
done

# Migrate orchestrator admin user to Keycloak realm
if [[ -n "$ORCHESTRATOR_ADMIN_EMAIL" && -n "$ORCHESTRATOR_ADMIN_PASSWORD" ]]; then
  echo "Creating orchestrator admin user in realm ${REALM}..."

  # Create user
  podman exec keycloak /opt/keycloak/bin/kcadm.sh create users -r "${REALM}" \
    -s username="${ORCHESTRATOR_ADMIN_EMAIL}" \
    -s email="${ORCHESTRATOR_ADMIN_EMAIL}" \
    -s enabled=true \
    -s emailVerified=true \
    2>/dev/null || echo "User may already exist"

  # Set password (non-temporary)
  podman exec keycloak /opt/keycloak/bin/kcadm.sh set-password -r "${REALM}" \
    --username "${ORCHESTRATOR_ADMIN_EMAIL}" \
    --new-password "${ORCHESTRATOR_ADMIN_PASSWORD}" \
    --temporary=false \
    2>/dev/null || echo "Failed to set password"

  # Assign admin role
  podman exec keycloak /opt/keycloak/bin/kcadm.sh add-roles -r "${REALM}" \
    --uname "${ORCHESTRATOR_ADMIN_EMAIL}" \
    --rolename admin \
    2>/dev/null || true

  echo "Orchestrator admin user migrated to Keycloak."
fi

# Add orchestrator URL as redirect URI if not already in list
if [[ -n "$ORCHESTRATOR_URL" && -n "$CLIENT_ID" ]]; then
  echo "Adding orchestrator callback URL..."
  CALLBACK_URL="${ORCHESTRATOR_URL}/auth/callback"
  # Get client UUID
  CLIENT_UUID=$(podman exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r "${REALM}" \
    -q clientId="${CLIENT_ID}" --fields id --format csv --noquotes 2>/dev/null | tail -1)
  if [[ -n "$CLIENT_UUID" ]]; then
    podman exec keycloak /opt/keycloak/bin/kcadm.sh update "clients/${CLIENT_UUID}" -r "${REALM}" \
      -s "redirectUris=[\"${CALLBACK_URL}\", \"http://localhost:8080/auth/callback\"]" \
      -s 'webOrigins=["+"]' \
      -s directAccessGrantsEnabled=true \
      2>/dev/null || true
    echo "Redirect URI updated: ${CALLBACK_URL}"
    echo "Direct access grants enabled (idempotent re-run path)."
  fi
fi

# Save credentials info
CREDS_DIR="$HOME/.keycloak"
mkdir -p "$CREDS_DIR"
chmod 700 "$CREDS_DIR"

cat > "$CREDS_DIR/orchestrator-config.json" << CEOF
{
  "realm": "${REALM}",
  "clientId": "${CLIENT_ID:-homelab-orchestrator}",
  "adminUser": "${ORCHESTRATOR_ADMIN_EMAIL}",
  "adminConsole": "https://$(hostname -I | awk '{print $1}'):8443/admin"
}
CEOF
chmod 600 "$CREDS_DIR/orchestrator-config.json"

echo ""
echo "Keycloak configuration complete."
echo "  Realm: ${REALM}"
echo "  Client: ${CLIENT_ID:-homelab-orchestrator}"
echo "  Admin console: https://$(hostname -I | awk '{print $1}'):8443/admin"
echo "  Realm OIDC URL: https://$(hostname -I | awk '{print $1}'):8443/realms/${REALM}"
