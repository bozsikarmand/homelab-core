#!/bin/bash
#
# Infisical Installation Script
# Deploys Infisical using rootless Podman
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

LOG_FILE="/var/log/install-infisical.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

DOMAIN="${DOMAIN:-}"
SITE_URL="${SITE_URL:-}"
INFISICAL_DIR="/opt/infisical"

# Strict input validators
validate_non_empty() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    log_error "$desc is required"
    exit 1
  fi
}

validate_regex() {
  local val="$1" regex="$2" desc="$3"
  if [[ ! "$val" =~ $regex ]]; then
    log_error "Invalid $desc: $val"
    exit 1
  fi
}

validate_domain() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_domain "$DOMAIN" "Domain"
validate_url "$SITE_URL" "Site URL"

log_info "Installing Infisical..."
log_info "Domain: $DOMAIN"
log_info "Site URL: $SITE_URL"

# Create directories
mkdir -p "$INFISICAL_DIR"/{data,postgres-data,redis-data}

# Generate secrets
ENCRYPTION_KEY=$(openssl rand -hex 16)
AUTH_SECRET=$(openssl rand -hex 32)
POSTGRES_PASSWORD=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)
REDIS_PASSWORD=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)

log_info "Generated encryption keys and passwords"

# Create .env file
cat > "$INFISICAL_DIR/.env" << EOF
# Infisical Configuration
# Generated: $(date -Iseconds)

# Site Configuration
SITE_URL=$SITE_URL

# Encryption
ENCRYPTION_KEY=$ENCRYPTION_KEY
AUTH_SECRET=$AUTH_SECRET

# PostgreSQL
POSTGRES_USER=infisical
POSTGRES_PASSWORD=$POSTGRES_PASSWORD
POSTGRES_DB=infisical
DB_CONNECTION_URI=postgresql://infisical:$POSTGRES_PASSWORD@postgres:5432/infisical

# Redis
REDIS_PASSWORD=$REDIS_PASSWORD
REDIS_URL=redis://default:$REDIS_PASSWORD@redis:6379

# Telemetry (disabled for self-hosted)
TELEMETRY_ENABLED=false
EOF

chmod 600 "$INFISICAL_DIR/.env"
log_success "Created .env file"

# Create podman-compose.yml
cat > "$INFISICAL_DIR/podman-compose.yml" << 'EOF'
version: "3.9"

services:
  postgres:
    image: docker.io/library/postgres:14-alpine
    container_name: infisical-postgres
    restart: always
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    volumes:
      - ./postgres-data:/var/lib/postgresql/data:Z
    networks:
      - infisical-network
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5

  redis:
    image: docker.io/library/redis:7-alpine
    container_name: infisical-redis
    restart: always
    command: redis-server --requirepass ${REDIS_PASSWORD}
    volumes:
      - ./redis-data:/data:Z
    networks:
      - infisical-network
    healthcheck:
      test: ["CMD", "redis-cli", "-a", "${REDIS_PASSWORD}", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

  infisical:
    image: docker.io/infisical/infisical:v0.165.12
    container_name: infisical-app
    restart: always
    depends_on:
      postgres:
        condition: service_healthy
      redis:
        condition: service_healthy
    environment:
      - ENCRYPTION_KEY=${ENCRYPTION_KEY}
      - AUTH_SECRET=${AUTH_SECRET}
      - DB_CONNECTION_URI=${DB_CONNECTION_URI}
      - REDIS_URL=${REDIS_URL}
      - SITE_URL=${SITE_URL}
      - TELEMETRY_ENABLED=${TELEMETRY_ENABLED}
    ports:
      - "8080:8080"
    networks:
      - infisical-network

networks:
  infisical-network:
    driver: bridge
EOF

log_success "Created podman-compose.yml"

# Create systemd user service for rootless podman
SYSTEMD_DIR="/home/deploy/.config/systemd/user"
mkdir -p "$SYSTEMD_DIR"

cat > "$SYSTEMD_DIR/infisical.service" << EOF
[Unit]
Description=Infisical Secrets Manager
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$INFISICAL_DIR
ExecStart=/usr/bin/podman-compose up
ExecStop=/usr/bin/podman-compose down
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF

# Set ownership - including user's home .config directory
chown -R deploy:deploy "$INFISICAL_DIR"
chown -R deploy:deploy /home/deploy/.config
chown -R deploy:deploy "$SYSTEMD_DIR"

log_success "Created systemd service"

# Skip systemd user service enable - will be handled on first login
# The lingering is already enabled by cloud-init
log_info "Systemd user service created - will be available after login"

log_success "Infisical installation complete!"
log_info "Files installed to: $INFISICAL_DIR"
log_info "Access at: $SITE_URL"
