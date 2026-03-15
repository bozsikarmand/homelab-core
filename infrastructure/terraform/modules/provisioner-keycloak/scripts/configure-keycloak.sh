#!/bin/bash
set -euo pipefail

# Parse arguments
REALM=""
CLIENT_ID=""
REDIRECT_URIS=""
ADMIN_USER="admin"
ADMIN_PASSWORD=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --realm) REALM="$2"; shift 2 ;;
    --client-id) CLIENT_ID="$2"; shift 2 ;;
    --redirect-uris) REDIRECT_URIS="$2"; shift 2 ;;
    --admin-user) ADMIN_USER="$2"; shift 2 ;;
    --admin-password) ADMIN_PASSWORD="$2"; shift 2 ;;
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
    -s 'webOrigins=["*"]' \
    -s standardFlowEnabled=true \
    -s directAccessGrantsEnabled=false \
    -s 'attributes={"pkce.code.challenge.method":"S256"}' \
    2>/dev/null || echo "Client may already exist"
fi

# Create default roles
echo "Creating default roles..."
for role in admin operator viewer; do
  podman exec keycloak /opt/keycloak/bin/kcadm.sh create roles -r "${REALM}" -s name="${role}" 2>/dev/null || true
done

echo "Keycloak configuration complete."
echo "Access: https://\${KC_HOSTNAME}/admin"
echo "Realm URL: https://\${KC_HOSTNAME}/realms/${REALM}"
