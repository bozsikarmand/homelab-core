#!/bin/bash
set -euo pipefail

# Read inputs from environment variables with sensible defaults

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

REALM="${REALM:-}"
CLIENT_ID="${CLIENT_ID:-}"
REDIRECT_URIS="${REDIRECT_URIS:-}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD_B64="${ADMIN_PASSWORD_B64:-}"
ORCHESTRATOR_ADMIN_EMAIL="${ORCHESTRATOR_ADMIN_EMAIL:-}"
# Provided as base64 by the provisioner env template; keep the plain env as
# a fallback for hand-run invocations.
ORCHESTRATOR_ADMIN_PASSWORD=$(printf '%s' "${ORCHESTRATOR_ADMIN_PASSWORD_B64:-}" | base64 -d 2>/dev/null) || true
[[ -z "$ORCHESTRATOR_ADMIN_PASSWORD" ]] && ORCHESTRATOR_ADMIN_PASSWORD="${ORCHESTRATOR_ADMIN_PASSWORD:-}"
ORCHESTRATOR_URL="${ORCHESTRATOR_URL:-}"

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

validate_identifier() {
  local val="$1" desc="$2"
  if [[ -n "$val" && ! "$val" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo "ERROR: Invalid $desc: $val (only alphanumeric, hyphen, underscore allowed)" >&2
    exit 1
  fi
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_url_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_url "$val" "$desc"
}

validate_redirect_uris_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  IFS=',' read -ra uris <<< "$val"
  for uri in "${uris[@]}"; do
    uri=$(echo "$uri" | xargs)
    [[ -z "$uri" ]] && continue
    validate_url "$uri" "$desc URI"
  done
}

validate_identifier "$REALM" "realm"
validate_identifier "$ADMIN_USER" "admin user"
validate_identifier "$CLIENT_ID" "client id"
validate_redirect_uris_optional "$REDIRECT_URIS" "redirect URIs"
validate_url_optional "$ORCHESTRATOR_URL" "orchestrator URL"
validate_non_empty "$ADMIN_PASSWORD_B64" "Admin password (base64)"

# Decode secret input safely
ADMIN_PASSWORD=$(printf '%s' "$ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode admin password" >&2
  exit 1
}

validate_non_empty "$ADMIN_PASSWORD" "Decoded admin password"

echo "Configuring Keycloak realm: ${REALM}..."

# Wait for Keycloak to be ready
echo "Waiting for Keycloak to be ready..."
KEYCLOAK_READY=false
for i in {1..30}; do
  if podman exec keycloak /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master --user "$ADMIN_USER" --password "$ADMIN_PASSWORD" 2>/dev/null; then
    echo "Keycloak is ready"
    KEYCLOAK_READY=true
    break
  fi
  echo "Waiting... ($i/30)"
  sleep 10
done

if [[ "$KEYCLOAK_READY" != "true" ]]; then
  echo "ERROR: Keycloak did not become ready" >&2
  podman ps >&2
  podman logs keycloak --tail 50 >&2 || true
  exit 1
fi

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

# Enable MFA (OTP) requirement for the realm.
# Users without configured OTP will be prompted to set it up at next login.
echo "Enabling MFA (OTP) requirement for realm ${REALM}..."
podman exec keycloak /opt/keycloak/bin/kcadm.sh update "realms/${REALM}" \
  -s 'otpPolicyType=totp' \
  -s 'otpPolicyAlgorithm=HmacSHA1' \
  -s 'otpPolicyDigits=6' \
  -s 'otpPolicyInitialCounter=0' \
  -s 'otpPolicyLookAheadWindow=1' \
  -s 'otpPolicyPeriod=30' \
  -s 'otpSupportedApplications=["FreeOTP","Google Authenticator"]' \
  -s 'requiredCredentials=["password","otp"]' \
  -s 'browserFlow=browser' \
  2>/dev/null || echo "WARNING: Failed to update realm MFA settings"

# requiredCredentials alone does not enforce OTP on Keycloak 26 (it is
# legacy) — the browser flow's OTP sub-flow must be REQUIRED so every user
# is prompted to enrol at login.
echo "Setting browser flow OTP sub-flow to REQUIRED..."
OTP_EXEC_ID=$(podman exec keycloak /opt/keycloak/bin/kcadm.sh get \
  "authentication/flows/browser/executions" -r "${REALM}" 2>/dev/null \
  | jq -r '.[] | select(.displayName == "Browser - Conditional OTP") | .id // empty')
if [[ -n "$OTP_EXEC_ID" ]]; then
  # The executions endpoint rewrites the whole execution from the given
  # fields: omitting priority resets it to 0, which moves the OTP sub-flow
  # BEFORE the username/password form and breaks every login with an
  # AuthenticationFlowException. Always send the full target state.
  podman exec keycloak /opt/keycloak/bin/kcadm.sh update \
    "authentication/flows/browser/executions" -r "${REALM}" \
    -b "{\"id\":\"${OTP_EXEC_ID}\",\"requirement\":\"REQUIRED\",\"priority\":20}" \
    2>/dev/null && echo "Browser OTP flow is REQUIRED." \
    || echo "WARNING: Failed to set OTP flow requirement"
else
  echo "WARNING: OTP sub-flow not found in browser flow"
fi

# Brute-force protection: the OTP-required browser flow alone does not
# rate-limit password guessing — an attacker can hammer OTP attempts
# without ever locking an account (audit 2026-09-30 found it OFF).
# Field set verified against this Keycloak build: maxLoginFailures and
# minQuickLoginWaitSeconds were REMOVED from RealmRepresentation and
# reject the whole update if sent.
echo "Enabling realm brute-force protection..."
podman exec keycloak /opt/keycloak/bin/kcadm.sh update "realms/${REALM}" \
  -s bruteForceProtected=true \
  -s permanentLockout=false \
  -s maxFailureWaitSeconds=900 \
  -s quickLoginCheckMilliSeconds=1000 \
  -s waitIncrementSeconds=60 \
  2>/dev/null && echo "Brute-force protection enabled." \
  || echo "WARNING: Failed to enable brute-force protection"

# Service-account client for DEPLOY-TIME kcadm access. The realm requires
# OTP for every user, so a user+password direct grant can never
# authenticate (invalid_grant) — a client-credentials service account
# bypasses OTP. Created here while the bootstrap session is alive.
KEYCLOAK_ADMIN_CLIENT_SECRET=$(printf '%s' "${KEYCLOAK_ADMIN_CLIENT_SECRET_B64:-}" | base64 -d 2>/dev/null) || true
if [[ -n "$KEYCLOAK_ADMIN_CLIENT_SECRET" ]]; then
  echo "Ensuring the homelab-deploy-admin service account..."
  podman exec keycloak /opt/keycloak/bin/kcadm.sh create clients -r "${REALM}" \
    -s clientId=homelab-deploy-admin -s enabled=true -s publicClient=false \
    -s secret="${KEYCLOAK_ADMIN_CLIENT_SECRET}" -s serviceAccountsEnabled=true \
    -s directAccessGrantsEnabled=false -s standardFlowEnabled=false \
    2>/dev/null || echo "Client may already exist"
  CLIENT_DB_ID=$(podman exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r "${REALM}" \
    -q clientId=homelab-deploy-admin --fields id --format csv --noquotes 2>/dev/null | head -1)
  SA_ID=$(podman exec keycloak /opt/keycloak/bin/kcadm.sh get \
    "clients/${CLIENT_DB_ID}/service-account-user" -r "${REALM}" \
    --fields id --format csv --noquotes 2>/dev/null | head -1)
  # realm-management CLIENT role (a same-named realm role would be empty):
  # deploy-time tooling manages clients (14a gitlab-ce) AND users
  # (post-deploy OIDC link) — realm-admin covers both.
  podman exec keycloak /opt/keycloak/bin/kcadm.sh add-roles -r "${REALM}" \
    --uid "${SA_ID}" --cclientid realm-management --rolename realm-admin 2>/dev/null || true
  echo "homelab-deploy-admin service account ready."
fi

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

jq -n \
  --arg realm "$REALM" \
  --arg clientId "${CLIENT_ID:-homelab-orchestrator}" \
  --arg adminUser "$ORCHESTRATOR_ADMIN_EMAIL" \
  --arg adminConsole "https://$(hostname -I | awk '{print $1}'):8443/admin" \
  '{realm: $realm, clientId: $clientId, adminUser: $adminUser, adminConsole: $adminConsole}' \
  > "$CREDS_DIR/orchestrator-config.json"
chmod 600 "$CREDS_DIR/orchestrator-config.json"

echo ""
echo "Keycloak configuration complete."
echo "  Realm: ${REALM}"
echo "  Client: ${CLIENT_ID:-homelab-orchestrator}"
echo "  Admin console: https://$(hostname -I | awk '{print $1}'):8443/admin"
echo "  Realm OIDC URL: https://$(hostname -I | awk '{print $1}'):8443/realms/${REALM}"
