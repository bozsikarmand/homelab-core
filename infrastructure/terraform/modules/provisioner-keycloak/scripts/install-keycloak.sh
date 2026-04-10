#!/bin/bash
set -euo pipefail

# Parse arguments
DOMAIN=""
ADMIN_USER="admin"
ADMIN_PASSWORD=""
DB_PASSWORD=""
VERSION="26.0"

while [[ $# -gt 0 ]]; do
  case $1 in
    --domain) DOMAIN="$2"; shift 2 ;;
    --admin-user) ADMIN_USER="$2"; shift 2 ;;
    --admin-password) ADMIN_PASSWORD="$2"; shift 2 ;;
    --db-password) DB_PASSWORD="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$DOMAIN" || -z "$ADMIN_PASSWORD" || -z "$DB_PASSWORD" ]]; then
  echo "Usage: $0 --domain <domain> --admin-password <password> --db-password <password> [--admin-user <user>] [--version <version>]"
  exit 1
fi

echo "Installing Keycloak ${VERSION}..."

# Create directories — owned by deploy user for rootless Podman
mkdir -p /opt/keycloak/data/postgres
chown -R deploy:deploy /opt/keycloak
# Set SELinux context so rootless Podman can relabel with :Z
chcon -R -t container_file_t /opt/keycloak/data || true

# Create .env file
cat > /opt/keycloak/.env << EOF
KEYCLOAK_VERSION=${VERSION}
KEYCLOAK_ADMIN=${ADMIN_USER}
KEYCLOAK_ADMIN_PASSWORD=${ADMIN_PASSWORD}
KC_HOSTNAME=${DOMAIN}
KC_PROXY_HEADERS=xforwarded
KC_HTTP_ENABLED=true
KC_HEALTH_ENABLED=true
POSTGRES_USER=keycloak
POSTGRES_PASSWORD=${DB_PASSWORD}
POSTGRES_DB=keycloak
EOF

# Create podman-compose.yml
cat > /opt/keycloak/podman-compose.yml << 'EOF'
version: "3.8"

services:
  postgres:
    image: docker.io/library/postgres:16-alpine
    container_name: keycloak-postgres
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    volumes:
      - /opt/keycloak/data/postgres:/var/lib/postgresql/data:Z
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: unless-stopped

  keycloak:
    image: quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}
    container_name: keycloak
    command: start
    environment:
      KC_DB: postgres
      KC_DB_URL: jdbc:postgresql://postgres:5432/${POSTGRES_DB}
      KC_DB_USERNAME: ${POSTGRES_USER}
      KC_DB_PASSWORD: ${POSTGRES_PASSWORD}
      KC_HOSTNAME: ${KC_HOSTNAME}
      KC_PROXY_HEADERS: ${KC_PROXY_HEADERS}
      KC_HTTP_ENABLED: ${KC_HTTP_ENABLED}
      KC_HEALTH_ENABLED: ${KC_HEALTH_ENABLED}
      KEYCLOAK_ADMIN: ${KEYCLOAK_ADMIN}
      KEYCLOAK_ADMIN_PASSWORD: ${KEYCLOAK_ADMIN_PASSWORD}
    ports:
      - "8080:8080"
      - "9000:9000"  # Management interface (health + metrics)
    depends_on:
      postgres:
        condition: service_healthy
    healthcheck:
      test: ["CMD-SHELL", "exec 3<>/dev/tcp/127.0.0.1/9000"]
      interval: 30s
      timeout: 5s
      retries: 10
    restart: unless-stopped
EOF

echo "Keycloak installation complete."
echo "Start with: cd /opt/keycloak && podman-compose --env-file .env up -d"
