#!/bin/bash
set -euo pipefail

# Read inputs from environment variables with sensible defaults
DOMAIN="${DOMAIN:-}"
REGISTRY_DOMAIN="${REGISTRY_DOMAIN:-}"
ADMIN_PASSWORD_B64="${ADMIN_PASSWORD_B64:-}"
ADMIN_PASSWORD_FILE="${ADMIN_PASSWORD_FILE:-/var/lib/openbao-agent/rendered/admin-password}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"
VERSION="${VERSION:-latest}"
SSH_PORT="${SSH_PORT:-2222}"
WEB_PORT="${WEB_PORT:-8080}"
REGISTRY_PORT="${REGISTRY_PORT:-5050}"
KEYCLOAK_ISSUER_URL="${KEYCLOAK_ISSUER_URL:-}"
KEYCLOAK_CLIENT_ID="${KEYCLOAK_CLIENT_ID:-gitlab-ce}"
KEYCLOAK_CLIENT_SECRET_B64="${KEYCLOAK_CLIENT_SECRET_B64:-}"
KEYCLOAK_CLIENT_SECRET_FILE="${KEYCLOAK_CLIENT_SECRET_FILE:-/var/lib/openbao-agent/rendered/keycloak-client-secret}"
ENABLE_SMTP="${ENABLE_SMTP:-false}"
SMTP_HOST="${SMTP_HOST:-}"
SMTP_PORT="${SMTP_PORT:-587}"
SMTP_USER="${SMTP_USER:-}"
SMTP_PASSWORD_B64="${SMTP_PASSWORD_B64:-}"
SMTP_DOMAIN="${SMTP_DOMAIN:-}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
RESTIC_REPOSITORY="${RESTIC_REPOSITORY:-}"
RESTIC_PASSWORD_B64="${RESTIC_PASSWORD_B64:-}"
RESTIC_AWS_ACCESS_KEY_ID_B64="${RESTIC_AWS_ACCESS_KEY_ID_B64:-}"
RESTIC_AWS_SECRET_ACCESS_KEY_B64="${RESTIC_AWS_SECRET_ACCESS_KEY_B64:-}"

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

validate_domain() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_email() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$' "$desc"
}

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9._-]+$' "$desc"
}

validate_port() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+$' "$desc"
  if (( 10#$val < 1 || 10#$val > 65535 )); then
    echo "ERROR: Invalid port in $desc: $val" >&2
    exit 1
  fi
}

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_url_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_username_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[a-zA-Z0-9._@-]+$' "$desc"
}

validate_retention() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+$' "$desc"
}

validate_restic_repo_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[a-zA-Z0-9_:.@/%-]+$' "$desc"
}

# Decode secret inputs safely
decode_b64() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    echo ""
    return 0
  fi
  printf '%s' "$val" | base64 -d 2>/dev/null || {
    echo "ERROR: Failed to decode $desc" >&2
    exit 1
  }
}

# Read a secret from an OpenBao Agent rendered file, falling back to a base64 env var.
# If neither is available and the secret is optional, returns empty string.
read_secret() {
  local b64_val="$1"
  local file_path="$2"
  local desc="$3"
  local optional="${4:-false}"

  local decoded
  decoded=$(decode_b64 "$b64_val" "$desc")
  if [[ -n "$decoded" ]]; then
    printf '%s' "$decoded"
    return 0
  fi

  if [[ -s "$file_path" ]]; then
    cat "$file_path"
    return 0
  fi

  if [[ "$optional" != "true" ]]; then
    echo "ERROR: $desc is required (neither env var nor rendered file $file_path)" >&2
    exit 1
  fi
  echo ""
}

ADMIN_PASSWORD=$(read_secret "$ADMIN_PASSWORD_B64" "$ADMIN_PASSWORD_FILE" "admin password")
KEYCLOAK_CLIENT_SECRET=$(read_secret "$KEYCLOAK_CLIENT_SECRET_B64" "$KEYCLOAK_CLIENT_SECRET_FILE" "Keycloak client secret" true)
SMTP_PASSWORD=$(read_secret "$SMTP_PASSWORD_B64" "/var/lib/openbao-agent/rendered/smtp-password" "SMTP password" true)
RESTIC_PASSWORD=$(read_secret "$RESTIC_PASSWORD_B64" "/var/lib/openbao-agent/rendered/restic-password" "Restic password" true)
RESTIC_AWS_ACCESS_KEY_ID=$(decode_b64 "$RESTIC_AWS_ACCESS_KEY_ID_B64" "Restic AWS access key ID")
RESTIC_AWS_SECRET_ACCESS_KEY=$(read_secret "$RESTIC_AWS_SECRET_ACCESS_KEY_B64" "/var/lib/openbao-agent/rendered/restic-aws-secret-access-key" "Restic AWS secret access key" true)

# Enable Keycloak OIDC only if we have both issuer URL and a client secret
if [[ -n "$KEYCLOAK_ISSUER_URL" && -n "$KEYCLOAK_CLIENT_SECRET" ]]; then
  ENABLE_KEYCLOAK=true
else
  ENABLE_KEYCLOAK=false
fi

validate_domain "$DOMAIN" "Domain"
validate_domain "$REGISTRY_DOMAIN" "Registry domain"
validate_non_empty "$ADMIN_PASSWORD" "Decoded admin password"
validate_email "$ADMIN_EMAIL" "Admin email"
validate_version "$VERSION" "GitLab version"
validate_port "$SSH_PORT" "SSH port"
validate_port "$WEB_PORT" "Web port"
validate_port "$REGISTRY_PORT" "Registry port"
validate_bool "$ENABLE_KEYCLOAK" "enable-keycloak"
validate_bool "$ENABLE_SMTP" "enable-smtp"
validate_retention "$BACKUP_RETENTION_DAYS" "Backup retention days"
validate_restic_repo_optional "$RESTIC_REPOSITORY" "Restic repository"

if [[ "$ENABLE_KEYCLOAK" == "true" ]]; then
  validate_url_optional "$KEYCLOAK_ISSUER_URL" "Keycloak issuer URL"
  validate_non_empty "$KEYCLOAK_CLIENT_ID" "Keycloak client ID"
  validate_non_empty "$KEYCLOAK_CLIENT_SECRET" "Keycloak client secret"
fi

if [[ "$ENABLE_SMTP" == "true" ]]; then
  validate_domain "$SMTP_HOST" "SMTP host"
  validate_port "$SMTP_PORT" "SMTP port"
  validate_username_optional "$SMTP_USER" "SMTP user"
  validate_non_empty "$SMTP_PASSWORD" "SMTP password"
fi

if [[ -n "$RESTIC_REPOSITORY" ]]; then
  validate_non_empty "$RESTIC_PASSWORD" "Restic password"
fi

# Idempotency guard
IDEMPOTENCY_MARKER="/var/lib/.homelab-gitlab-ce-${VERSION}"
if [[ -f "$IDEMPOTENCY_MARKER" ]]; then
  echo "GitLab CE ${VERSION} appears to be already installed (marker present). Skipping."
  exit 0
fi

# Detect OS
if [[ -f /etc/os-release ]]; then
  # /etc/os-release exports VERSION (e.g. VERSION="9.8" on OL9.8) — sourcing
  # it as-is would CLOBBER the pinned GitLab image version and the compose
  # file would reference gitlab/gitlab-ce:9.8. Preserve it explicitly.
  _SAVED_GITLAB_VERSION="$VERSION"
  source /etc/os-release
  VERSION="$_SAVED_GITLAB_VERSION"
  unset _SAVED_GITLAB_VERSION
else
  echo "ERROR: Cannot detect OS"
  exit 1
fi

install_deps() {
  echo "Installing dependencies..."
  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9
    # dnf/rpm occasionally segfaults during teardown after a completed
    # transaction (observed on OL9 UEK, exit 139) — trust the rpm db.
    dnf install -y podman podman-compose firewalld curl jq || {
      rpm -q podman podman-compose firewalld curl jq >/dev/null 2>&1 || {
        echo "ERROR: failed to install GitLab CE dependencies" >&2
        exit 1
      }
    }
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    apt-get update
    apt-get install -y podman podman-compose firewalld curl jq
  else
    echo "ERROR: Unsupported OS: $ID"
    exit 1
  fi
}

configure_firewall() {
  echo "Configuring firewall..."
  systemctl enable --now firewalld
  firewall-cmd --permanent --add-port=${WEB_PORT}/tcp
  firewall-cmd --permanent --add-port=${REGISTRY_PORT}/tcp
  firewall-cmd --permanent --add-port=${SSH_PORT}/tcp
  firewall-cmd --reload
}

build_omnibus_config() {
  local config=""
  config="external_url 'https://${DOMAIN}';"
  config="${config} nginx['listen_https'] = false;"
  config="${config} nginx['listen_port'] = 80;"
  config="${config} gitlab_rails['gitlab_shell_ssh_port'] = ${SSH_PORT};"
  config="${config} gitlab_rails['initial_root_password'] = '${ADMIN_PASSWORD}';"
  config="${config} gitlab_rails['display_initial_root_password'] = false;"
  config="${config} gitlab_rails['signup_enabled'] = false;"
  config="${config} gitlab_rails['signin_enabled'] = true;"

  # Enable comprehensive audit logging
  config="${config} gitlab_rails['audit_event_logging_enabled'] = true;"
  config="${config} gitlab_rails['audit_event_type_filters'] = ['all'];"
  config="${config} gitlab_rails['audit_event_streaming_enabled'] = false;"

  if [[ "$ENABLE_KEYCLOAK" == true && -n "$KEYCLOAK_CLIENT_SECRET" ]]; then
    config="${config} gitlab_rails['omniauth_providers'] = [{"
    config="${config}   name: 'openid_connect',"
    config="${config}   label: 'Homelab SSO',"
    config="${config}   args: {"
    config="${config}     name: 'openid_connect',"
    config="${config}     scope: ['openid','profile','email'],"
    config="${config}     response_type: 'code',"
    config="${config}     issuer: '${KEYCLOAK_ISSUER_URL}',"
    config="${config}     discovery: true,"
    config="${config}     client_auth_method: 'query',"
    config="${config}     uid_field: 'sub',"
    config="${config}     send_scope_to_token_endpoint: false,"
    config="${config}     client_options: {"
    config="${config}       identifier: '${KEYCLOAK_CLIENT_ID}',"
    config="${config}       secret: '${KEYCLOAK_CLIENT_SECRET}',"
    config="${config}       redirect_uri: 'https://${DOMAIN}/users/auth/openid_connect/callback',"
    config="${config}       end_session_endpoint: '${KEYCLOAK_ISSUER_URL}/protocol/openid-connect/logout'"
    config="${config}     }"
    config="${config}   }"
    config="${config} }];"
    config="${config} gitlab_rails['omniauth_auto_sign_in_with_provider'] = 'openid_connect';"
    config="${config} gitlab_rails['omniauth_block_auto_created_users'] = false;"
    config="${config} gitlab_rails['omniauth_allow_single_sign_on'] = ['openid_connect'];"
  fi

  if [[ -n "$SMTP_HOST" ]]; then
    config="${config} gitlab_rails['smtp_enable'] = true;"
    config="${config} gitlab_rails['smtp_address'] = '${SMTP_HOST}';"
    config="${config} gitlab_rails['smtp_port'] = ${SMTP_PORT};"
    config="${config} gitlab_rails['smtp_user_name'] = '${SMTP_USER}';"
    config="${config} gitlab_rails['smtp_password'] = '${SMTP_PASSWORD}';"
    config="${config} gitlab_rails['smtp_domain'] = '${SMTP_DOMAIN:-$DOMAIN}';"
    config="${config} gitlab_rails['smtp_authentication'] = 'login';"
    config="${config} gitlab_rails['smtp_enable_starttls_auto'] = true;"
    config="${config} gitlab_rails['gitlab_email_from'] = '${ADMIN_EMAIL}';"
    config="${config} gitlab_rails['gitlab_email_reply_to'] = '${ADMIN_EMAIL}';"
  fi

  # Registry config
  config="${config} registry_external_url 'https://${REGISTRY_DOMAIN}';"
  config="${config} registry_nginx['listen_port'] = 5050;"
  # Token realm on the internal URL: LAN machines cannot follow the default
  # (https://gitlab.<domain>/jwt/auth redirects into Cloudflare Access via
  # public DNS). With the realm internal, CI pushes and deploy pulls
  # authenticate directly against this VM (2026-09-30).
  config="${config} registry['token_realm'] = 'http://${GITLAB_IP:-$(hostname -I | awk '{print $1}')}:8080';"
  # Registry TLS on the LAN-facing name. The docker CLI in CI job containers
  # only falls back to plain HTTP for localhost, so a real cert is required
  # for pushes; step-ca signs it (deploy-from-bootstrap issues it BEFORE
  # this workspace runs; leaf+intermediate chain, SAN=registry.<domain>).
  config="${config} registry_nginx['listen_https'] = true;"
  config="${config} registry_nginx['ssl_certificate'] = '/etc/gitlab/registry-certs/registry.crt';"
  config="${config} registry_nginx['ssl_certificate_key'] = '/etc/gitlab/registry-certs/registry.key';"

  echo "$config"
}

deploy_gitlab() {
  echo "Deploying GitLab CE..."
  mkdir -p /opt/gitlab-ce/{config,logs,data}
  chown -R ${USER}:${USER} /opt/gitlab-ce

  local omnibus_config
  omnibus_config=$(build_omnibus_config)

  cat >/opt/gitlab-ce/podman-compose.yml <<EOF
services:
  gitlab:
    image: gitlab/gitlab-ce:${VERSION}
    container_name: gitlab-ce
    hostname: ${DOMAIN}
    restart: unless-stopped
    # privileged is required by GitLab Omnibus for package installation and
    # system-level operations. no-new-privileges prevents processes from
    # gaining additional privileges via setuid binaries.
    privileged: true
    security_opt:
      - no-new-privileges:true
    environment:
      GITLAB_ROOT_PASSWORD: ${ADMIN_PASSWORD}
      GITLAB_ROOT_EMAIL: ${ADMIN_EMAIL}
      EXTERNAL_URL: https://${DOMAIN}
      GITLAB_OMNIBUS_CONFIG: |
        ${omnibus_config}
    ports:
      - "${WEB_PORT}:80"
      - "${REGISTRY_PORT}:5050"
      - "${SSH_PORT}:22"
    volumes:
      - /opt/gitlab-ce/config:/etc/gitlab
      - /opt/gitlab-ce/logs:/var/log/gitlab
      - /opt/gitlab-ce/data:/var/opt/gitlab
    shm_size: 256m
    healthcheck:
      test: ["CMD-SHELL", "/opt/gitlab/bin/gitlab-healthcheck"]
      interval: 60s
      timeout: 10s
      retries: 5
      start_period: 120s
EOF

  # Rootful containers only restart after a HOST reboot when podman-restart
  # is enabled — without it the gitlab-ce container stays Exited(137) after
  # any reboot (e.g. the FDE finalize proof) and every post-reboot health
  # check fails.
  systemctl enable --now podman-restart.service

  cd /opt/gitlab-ce
  podman-compose down || true
  podman-compose up -d

  # Enable linger for the deploy user so containers survive logout
  loginctl enable-linger ${USER}
}

# Self-heal: on a fresh boot the embedded PostgreSQL data dir can be left
# root-owned (the gitlab-ce image's gitlab-psql user is uid 996, which the
# host maps to an unrelated user). Postgres then dies with
# "could not open file PG_VERSION: Permission denied" and the chef run
# crash-loops at registry::database_migrations. Detect the wrong owner and
# repair in place (chef re-runs inside the container on restart).
fix_postgres_perms() {
  local pgdir=/opt/gitlab-ce/data/postgresql/data
  local pg_version_owner
  pg_version_owner=$(stat -c %u "${pgdir}/PG_VERSION" 2>/dev/null) || return 0
  local psql_uid
  psql_uid=$(podman exec gitlab-ce id -u gitlab-psql 2>/dev/null || echo 996)
  if [[ "${pg_version_owner}" != "${psql_uid}" ]]; then
    echo "Fixing PostgreSQL data dir ownership (uid ${pg_version_owner} -> ${psql_uid})..."
    chown -R "${psql_uid}:${psql_uid}" /opt/gitlab-ce/data/postgresql
    podman restart gitlab-ce
  fi
}

wait_for_gitlab() {
  echo "Waiting for GitLab CE to become ready..."
  local max_attempts=90
  local attempt=1
  while [[ $attempt -le $max_attempts ]]; do
    fix_postgres_perms
    if curl -fsS "http://localhost:${WEB_PORT}/users/sign_in" >/dev/null 2>&1; then
      echo "GitLab CE is ready"
      return 0
    fi
    echo "Attempt $attempt/$max_attempts - GitLab not ready yet..."
    sleep 10
    attempt=$((attempt + 1))
  done
  echo "ERROR: GitLab CE did not become ready in time"
  podman logs gitlab-ce --tail 50 || true
  return 1
}

configure_backup() {
  echo "Configuring GitLab CE backup..."

  # Install Restic if remote backup is configured — a silent miss here
  # would leave the VM without offsite backups, so verify via the rpm db
  # (dnf can exit non-zero from a teardown segfault after succeeding).
  if [[ -n "$RESTIC_REPOSITORY" ]]; then
    dnf install -y restic || {
      rpm -q restic >/dev/null 2>&1 || {
        echo "ERROR: restic installation failed; offsite backups would be silently missing" >&2
        exit 1
      }
    }
  fi

  # Copy backup script to host
  cp /opt/install/scripts/backup-gitlab.sh /opt/gitlab-ce/backup-gitlab.sh
  chmod +x /opt/gitlab-ce/backup-gitlab.sh

  # Create backup environment file
  cat >/opt/gitlab-ce/backup.env <<EOF
BACKUP_RETENTION_DAYS=${BACKUP_RETENTION_DAYS}
RESTIC_REPOSITORY=${RESTIC_REPOSITORY}
RESTIC_PASSWORD=${RESTIC_PASSWORD}
AWS_ACCESS_KEY_ID=${RESTIC_AWS_ACCESS_KEY_ID}
AWS_SECRET_ACCESS_KEY=${RESTIC_AWS_SECRET_ACCESS_KEY}
EOF
  chmod 600 /opt/gitlab-ce/backup.env

  # Daily cron job at 02:00. backup-gitlab.sh sources backup.env itself
  # (with set -a) — do NOT add a bare `source` here: without set -a the
  # vars would not reach the script and the restic sync would silently
  # never run.
  cat >/etc/cron.d/gitlab-ce-backup <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 2 * * * root /opt/gitlab-ce/backup-gitlab.sh
EOF
  chmod 644 /etc/cron.d/gitlab-ce-backup

  # Weekly malware scan of backups + uploads (after the 02:00 backup window).
  # ClamAV finds infections AND surfaces scan errors — alert on any non-zero
  # exit, a silent miss here would poison the restic archive.
  if ! rpm -q clamav >/dev/null 2>&1; then
    dnf install -y clamav clamav-update
  fi
  cp /opt/install/scripts/clamav-scan.sh /opt/gitlab-ce/clamav-scan.sh
  chmod +x /opt/gitlab-ce/clamav-scan.sh
  cat >/etc/cron.d/gitlab-ce-clamav <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
30 3 * * 0 root /opt/gitlab-ce/clamav-scan.sh
EOF
  chmod 644 /etc/cron.d/gitlab-ce-clamav

  echo "GitLab CE backup configured (retention: ${BACKUP_RETENTION_DAYS} days)"
}

main() {
  install_deps
  configure_firewall
  deploy_gitlab
  wait_for_gitlab
  configure_backup
  echo "GitLab CE deployed successfully at https://${DOMAIN}"
  sudo touch "$IDEMPOTENCY_MARKER"
}

main "$@"
