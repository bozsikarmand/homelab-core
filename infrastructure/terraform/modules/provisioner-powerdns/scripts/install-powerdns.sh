#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  . "$ENV_FILE"
  set +a
fi

DB_HOST="${DB_HOST:-$(printf '%s' 'MTI3LjAuMC4x' | base64 -d)}"
DB_PORT="${DB_PORT:-$(printf '%s' 'NTQzMg==' | base64 -d)}"
DB_NAME="${DB_NAME:-$(printf '%s' 'cG93ZXJkbnM=' | base64 -d)}"
DB_USERNAME="${DB_USERNAME:-$(printf '%s' 'cG93ZXJkbnM=' | base64 -d)}"
DB_PASSWORD_B64="${DB_PASSWORD_B64:-}"
API_KEY_B64="${API_KEY_B64:-}"

if [[ -z "$DB_PASSWORD_B64" || -z "$API_KEY_B64" ]]; then
  echo "ERROR: DB_PASSWORD and API_KEY are required" >&2
  exit 1
fi

DB_PASSWORD=$(printf '%s' "$DB_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode DB_PASSWORD" >&2
  exit 1
}
API_KEY=$(printf '%s' "$API_KEY_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode API_KEY" >&2
  exit 1
}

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

ensure_podman_compose() {
  if ! command -v podman-compose >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf config-manager --enable ol9_developer_EPEL 2>/dev/null || sudo dnf install -y oracle-epel-release-el9
    sudo dnf install -y podman-compose
  fi
}

ensure_epel() {
  if ! rpm -q oracle-epel-release-el9 >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf install -y oracle-epel-release-el9
  fi
  sudo dnf config-manager --enable ol9_developer_EPEL 2>/dev/null || true
}

ensure_psql() {
  if command -v psql >/dev/null 2>&1; then return 0; fi
  wait_for_dnf_lock
  sudo dnf module enable -y postgresql:16
  sudo dnf install -y postgresql
}

ensure_epel
ensure_package pdns
ensure_package pdns-backend-postgresql
ensure_psql

export PGPASSWORD="$DB_PASSWORD"

# Create database and user if they don't exist (requires admin credentials)
# For bootstrap we assume the PostgreSQL HA admin database exists and the
# superuser password is available; here we use the provided powerdns user which
# must have been created beforehand.

# Wait for PostgreSQL
for i in {1..60}; do
  if psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_NAME" -c "SELECT 1" >/dev/null 2>&1; then
    echo "PostgreSQL backend is reachable"
    break
  fi
  sleep 2
  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: PostgreSQL backend not reachable" >&2
    exit 1
  fi
done

# Initialise schema if not already present
SCHEMA_EXISTS=$(psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_NAME" -tc "SELECT 1 FROM information_schema.tables WHERE table_name='domains';" 2>/dev/null | xargs || true)
if [[ "$SCHEMA_EXISTS" != "1" ]]; then
  echo "Initialising PowerDNS schema..."
  SCHEMA_FILE="/usr/share/doc/pdns-backend-postgresql/schema.pgsql.sql"
  if [[ ! -f "$SCHEMA_FILE" ]]; then
    SCHEMA_FILE=$(find /usr/share -name 'schema.pgsql.sql' 2>/dev/null | head -1 || true)
  fi
  if [[ -n "$SCHEMA_FILE" && -f "$SCHEMA_FILE" ]]; then
    psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USERNAME" -d "$DB_NAME" -f "$SCHEMA_FILE" >/dev/null
  else
    echo "WARNING: PowerDNS PostgreSQL schema file not found" >&2
  fi
fi

# Configure PowerDNS
cat > /etc/pdns/pdns.conf <<EOF
launch=gpgsql
gpgsql-host=${DB_HOST}
gpgsql-port=${DB_PORT}
gpgsql-dbname=${DB_NAME}
gpgsql-user=${DB_USERNAME}
gpgsql-password=${DB_PASSWORD}
api=yes
api-key=${API_KEY}
webserver=yes
webserver-address=0.0.0.0
webserver-port=8081
webserver-allow-from=0.0.0.0/0
master=yes
slave=no
EOF
chmod 640 /etc/pdns/pdns.conf
chown root:pdns /etc/pdns/pdns.conf

# SELinux allow pdns to bind port 53
setsebool -P pdns_can_network_connect 1 2>/dev/null || true

systemctl enable --now pdns

for i in {1..30}; do
  if curl -fsS -H "X-API-Key: ${API_KEY}" "http://localhost:8081/api/v1/servers/localhost" >/dev/null 2>&1; then
    echo "PowerDNS API is ready"
    break
  fi
  sleep 2
  if [[ "$i" -eq 30 ]]; then
    echo "ERROR: PowerDNS API did not become ready" >&2
    exit 1
  fi
done

echo "PowerDNS installation complete"
