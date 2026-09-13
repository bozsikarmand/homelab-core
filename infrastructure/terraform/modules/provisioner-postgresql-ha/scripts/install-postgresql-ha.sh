#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

# Read inputs from environment variables with sensible defaults
NODE_NAME="${NODE_NAME:-$(printf '%s' 'cG9zdGdyZXNxbC1oYS0x' | base64 -d)}"
NODE_INDEX="${NODE_INDEX:-$(printf '%s' 'MA==' | base64 -d)}"
SCOPE="${SCOPE:-$(printf '%s' 'cG9zdGdyZXNxbC1oYQ==' | base64 -d)}"
ETCD_ENDPOINTS="${ETCD_ENDPOINTS:-$(printf '%s' 'MTI3LjAuMC4xOjIzNzk=' | base64 -d)}"
SELF_IP="${SELF_IP:-$(printf '%s' 'MTI3LjAuMC4x' | base64 -d)}"
POSTGRES_VERSION="${POSTGRES_VERSION:-$(printf '%s' 'MTY=' | base64 -d)}"
POSTGRES_DATA_DIR="${POSTGRES_DATA_DIR:-$(printf '%s' 'L3Zhci9saWIvcGdzcWwvZGF0YQ==' | base64 -d)}"
SUPERUSER_USERNAME="${SUPERUSER_USERNAME:-$(printf '%s' 'cG9zdGdyZXM=' | base64 -d)}"
SUPERUSER_PASSWORD_B64="${SUPERUSER_PASSWORD_B64:-}"
REPL_USERNAME="${REPL_USERNAME:-$(printf '%s' 'cmVwbGljYXRvcg==' | base64 -d)}"
REPL_PASSWORD_B64="${REPL_PASSWORD_B64:-}"
ADMIN_USERNAME="${ADMIN_USERNAME:-$(printf '%s' 'YWRtaW4=' | base64 -d)}"
ADMIN_PASSWORD_B64="${ADMIN_PASSWORD_B64:-}"
ADMIN_DATABASE="${ADMIN_DATABASE:-$(printf '%s' 'YXBwZGI=' | base64 -d)}"
LISTEN_ADDRESS="${LISTEN_ADDRESS:-$(printf '%s' 'MC4wLjAuMA==' | base64 -d)}"
EXTRA_DATABASES_B64="${EXTRA_DATABASES_B64:-}"

# Decode passwords
decode_b64() {
  local val="$1"
  if [[ -n "$val" ]]; then
    printf '%s' "$val" | base64 -d 2>/dev/null || true
  fi
}

SUPERUSER_PASSWORD=$(decode_b64 "$SUPERUSER_PASSWORD_B64")
REPL_PASSWORD=$(decode_b64 "$REPL_PASSWORD_B64")
ADMIN_PASSWORD=$(decode_b64 "$ADMIN_PASSWORD_B64")

# Allow passwords to be supplied as CLI arguments (overrides env/file values)
while [[ $# -gt 0 ]]; do
  case "$1" in
    --superuser-password) SUPERUSER_PASSWORD="$2"; shift 2 ;;
    --repl-password)      REPL_PASSWORD="$2";      shift 2 ;;
    --admin-password)     ADMIN_PASSWORD="$2";     shift 2 ;;
    --extra-databases-b64) EXTRA_DATABASES_B64="$2"; shift 2 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$SUPERUSER_PASSWORD" || -z "$REPL_PASSWORD" || -z "$ADMIN_PASSWORD" ]]; then
  echo "ERROR: SUPERUSER_PASSWORD, REPL_PASSWORD and ADMIN_PASSWORD are required" >&2
  exit 1
fi

# Generate a random etcd password for the etcd user (not exposed)
ETCD_PASSWORD=$(openssl rand -base64 32)
: "${ETCD_PASSWORD}" # generated for future etcd user setup; referenced to document intent

# Ensure required users and packages exist (cloud-init may not have finished)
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

ensure_user() {
  local user="$1"
  id "$user" &>/dev/null || sudo useradd -r -s /sbin/nologin "$user"
}

ensure_package() {
  local pkg="$1"
  if ! rpm -q "$pkg" >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf install -y "$pkg"
  fi
}

ensure_user etcd
ensure_user postgres
ensure_user haproxy

ensure_package haproxy

ensure_postgresql() {
  if ! rpm -q postgresql-server >/dev/null 2>&1; then
    wait_for_dnf_lock
    sudo dnf module enable -y "postgresql:${POSTGRES_VERSION}"
    sudo dnf install -y postgresql-server postgresql-contrib
  fi
}
ensure_postgresql
ensure_package python3-psycopg2

# etcd is not in the default OL9 repos; enable the Oracle Cloud Native Environment repo
if ! rpm -q oracle-olcne-release-el9 >/dev/null 2>&1; then
  wait_for_dnf_lock
  sudo dnf install -y oracle-olcne-release-el9
fi
if ! rpm -q etcd >/dev/null 2>&1; then
  wait_for_dnf_lock
  sudo dnf config-manager --enable ol9_olcne18
  sudo dnf install -y etcd
fi

if ! command -v patroni >/dev/null 2>&1; then
  wait_for_dnf_lock
  sudo dnf install -y python3-pip
  sudo python3 -m pip install --upgrade pip
  sudo python3 -m pip install "patroni[etcd3]" python-etcd
fi

# Setup etcd
sudo mkdir -p /etc/etcd /var/lib/etcd
sudo chown -R etcd:etcd /var/lib/etcd

# Determine if this is a single-node etcd or part of a cluster
IFS=',' read -ra ETCD_NODES <<< "$ETCD_ENDPOINTS"
ETCD_NODE_COUNT=${#ETCD_NODES[@]}

if [[ "$ETCD_NODE_COUNT" -eq 1 ]]; then
  # Single-node etcd
  cat <<EOF | sudo tee /etc/etcd/etcd.conf.yml >/dev/null
name: ${NODE_NAME}
data-dir: /var/lib/etcd
listen-client-urls: http://0.0.0.0:2379
advertise-client-urls: http://${SELF_IP}:2379
listen-peer-urls: http://${SELF_IP}:2380
initial-advertise-peer-urls: http://${SELF_IP}:2380
initial-cluster: ${NODE_NAME}=http://${SELF_IP}:2380
initial-cluster-token: ${SCOPE}
initial-cluster-state: new
EOF
else
  # Multi-node etcd: build initial cluster string
  # For now assume each Patroni node also runs etcd and uses NODE_NAME pattern
  INITIAL_CLUSTER=""
  for i in "${!ETCD_NODES[@]}"; do
    node_ip=${ETCD_NODES[$i]%%:*}
    node_name="postgresql-ha-$((i+1))"
    INITIAL_CLUSTER="${INITIAL_CLUSTER}${node_name}=http://${node_ip}:2380,"
  done
  INITIAL_CLUSTER="${INITIAL_CLUSTER%,}"

  cat <<EOF | sudo tee /etc/etcd/etcd.conf.yml >/dev/null
name: ${NODE_NAME}
data-dir: /var/lib/etcd
listen-client-urls: http://0.0.0.0:2379
advertise-client-urls: http://${SELF_IP}:2379
listen-peer-urls: http://${SELF_IP}:2380
initial-advertise-peer-urls: http://${SELF_IP}:2380
initial-cluster: ${INITIAL_CLUSTER}
initial-cluster-token: ${SCOPE}
initial-cluster-state: new
EOF
fi

# etcd systemd service (OLCNE etcd package only provides drop-ins, no base unit)
cat <<EOF | sudo tee /etc/systemd/system/etcd.service >/dev/null
[Unit]
Description=etcd key-value store
After=network.target

[Service]
Type=notify
User=etcd
Group=etcd
ExecStart=/usr/bin/etcd --config-file /etc/etcd/etcd.conf.yml
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now etcd

# Wait for etcd
for i in {1..30}; do
  if curl -fsS "http://localhost:2379/health" >/dev/null 2>&1; then
    echo "etcd is healthy"
    break
  fi
  sleep 2
  if [[ "$i" -eq 30 ]]; then
    echo "ERROR: etcd did not become healthy" >&2
    exit 1
  fi
done

# Setup Patroni
sudo mkdir -p /etc/patroni /var/run/postgresql
sudo chown postgres:postgres /var/run/postgresql
sudo chown -R postgres:postgres /var/lib/pgsql

cat <<EOF | sudo tee /etc/patroni/patroni.yml >/dev/null
scope: ${SCOPE}
name: ${NODE_NAME}

restapi:
  listen: 0.0.0.0:7000
  connect_address: ${SELF_IP}:7000

etcd3:
  hosts: ${ETCD_ENDPOINTS}

bootstrap:
  dcs:
    ttl: 30
    loop_wait: 10
    retry_timeout: 10
    maximum_lag_on_failover: 1048576
    postgresql:
      use_pg_rewind: true
      use_slots: true
      parameters:
        wal_level: replica
        hot_standby: "on"
        wal_keep_size: 1GB
        max_wal_senders: 10
        max_replication_slots: 10
        wal_log_hints: "on"
        archive_mode: "on"
        archive_command: 'cd .'
      pg_hba:
        - host replication ${REPL_USERNAME} 0.0.0.0/0 scram-sha-256
        - host all all 0.0.0.0/0 scram-sha-256
  initdb:
    - encoding: UTF8
    - data-checksums
  pg_hba:
    - host replication ${REPL_USERNAME} 0.0.0.0/0 scram-sha-256
    - host all all 0.0.0.0/0 scram-sha-256
  users:
    ${SUPERUSER_USERNAME}:
      password: ${SUPERUSER_PASSWORD}
      options:
        - superuser
    ${REPL_USERNAME}:
      password: ${REPL_PASSWORD}
      options:
        - replication

postgresql:
  listen: ${LISTEN_ADDRESS}:5432
  connect_address: ${SELF_IP}:5432
  data_dir: ${POSTGRES_DATA_DIR}
  bin_dir: /usr/bin
  pgpass: /tmp/pgpass0
  authentication:
    replication:
      username: ${REPL_USERNAME}
      password: ${REPL_PASSWORD}
    superuser:
      username: ${SUPERUSER_USERNAME}
      password: ${SUPERUSER_PASSWORD}
  parameters:
    unix_socket_directories: /var/run/postgresql
  create_replica_methods:
    - basebackup
  basebackup:
    checkpoint: fast
EOF

sudo chown postgres:postgres /etc/patroni/patroni.yml
sudo chmod 600 /etc/patroni/patroni.yml

# Patroni systemd service
cat <<EOF | sudo tee /etc/systemd/system/patroni.service >/dev/null
[Unit]
Description=Patroni - PostgreSQL HA Controller
After=syslog.target network.target etcd.service
Wants=etcd.service

[Service]
Type=simple
User=postgres
Group=postgres
ExecStart=/usr/local/bin/patroni /etc/patroni/patroni.yml
ExecReload=/bin/kill -HUP \$MAINPID
KillMode=process
TimeoutSec=30
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now patroni

# Wait for Patroni/PostgreSQL to become healthy
for i in {1..60}; do
  if curl -fsS "http://localhost:7000/health" >/dev/null 2>&1; then
    echo "Patroni is healthy"
    break
  fi
  sleep 2
  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: Patroni did not become healthy" >&2
    exit 1
  fi
done

# Create admin user and database
sleep 5
# Re-assert the superuser password over the local socket so re-runs on an
# already-initialized node (fresh terraform state) can still authenticate.
su - postgres -c "psql -c \"ALTER USER ${SUPERUSER_USERNAME} PASSWORD '${SUPERUSER_PASSWORD}';\"" >/dev/null 2>&1 || true
export PGPASSWORD="$SUPERUSER_PASSWORD"
/usr/bin/psql \
  -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -tc "SELECT 1 FROM pg_roles WHERE rolname='${ADMIN_USERNAME}';" | grep -q 1 || \
  /usr/bin/psql \
    -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -c "CREATE USER ${ADMIN_USERNAME} WITH PASSWORD '${ADMIN_PASSWORD}' SUPERUSER CREATEDB;"

/usr/bin/psql \
  -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -tc "SELECT 1 FROM pg_database WHERE datname='${ADMIN_DATABASE}';" | grep -q 1 || \
  /usr/bin/psql \
    -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -c "CREATE DATABASE ${ADMIN_DATABASE} OWNER ${ADMIN_USERNAME};"

# Create optional service databases (e.g. keycloak, orchestrator)
if [[ -n "$EXTRA_DATABASES_B64" ]]; then
  EXTRA_DATABASES=$(printf '%s' "$EXTRA_DATABASES_B64" | base64 -d 2>/dev/null) || {
    echo "ERROR: Failed to decode EXTRA_DATABASES_B64" >&2
    exit 1
  }
  if command -v jq >/dev/null 2>&1; then
    echo "$EXTRA_DATABASES" | jq -c '.[]' 2>/dev/null | while read -r db; do
      db_name=$(echo "$db" | jq -r '.name')
      db_owner=$(echo "$db" | jq -r '.owner')
      db_password=$(echo "$db" | jq -r '.password')
      if [[ -z "$db_name" || -z "$db_owner" || -z "$db_password" ]]; then
        echo "WARNING: Skipping invalid extra database entry: $db" >&2
        continue
      fi
      /usr/bin/psql \
        -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -tc "SELECT 1 FROM pg_roles WHERE rolname='${db_owner}';" | grep -q 1 || \
        /usr/bin/psql \
          -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -c "CREATE USER ${db_owner} WITH PASSWORD '${db_password}';"
      /usr/bin/psql \
        -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -tc "SELECT 1 FROM pg_database WHERE datname='${db_name}';" | grep -q 1 || \
        /usr/bin/psql \
          -h 127.0.0.1 -U "$SUPERUSER_USERNAME" -d postgres -c "CREATE DATABASE ${db_name} OWNER ${db_owner};"
      echo "Created extra database: ${db_name}"
    done
  else
    echo "WARNING: jq not available, skipping extra database creation" >&2
  fi
fi

# Setup HAProxy
sudo mkdir -p /etc/haproxy
cat <<EOF | sudo tee /etc/haproxy/haproxy.cfg >/dev/null
global
    log         127.0.0.1 local2
    chroot      /var/lib/haproxy
    pidfile     /var/run/haproxy.pid
    maxconn     4000
    user        haproxy
    group       haproxy
    daemon
    stats socket /var/lib/haproxy/stats

defaults
    mode                    tcp
    log                     global
    option                  tcplog
    option                  dontlognull
    timeout connect         10s
    # Pooled app connections (Keycloak agroal, Prisma) idle between requests;
    # 1m here silently killed them and every next use failed with
    # "connection has been closed" (seen mid-OTP-enrollment).
    timeout client          30m
    timeout server          30m

frontend postgres_write
    bind *:5433
    default_backend postgres_primary

frontend postgres_read
    bind *:5434
    default_backend postgres_replicas

backend postgres_primary
    option httpchk GET /primary
    http-check expect status 200
    default-server inter 3s fall 3 rise 2 on-marked-down shutdown-sessions
    server ${NODE_NAME} ${SELF_IP}:5432 check port 7000

backend postgres_replicas
    option httpchk GET /replica
    http-check expect status 200
    default-server inter 3s fall 3 rise 2 on-marked-down shutdown-sessions
    server ${NODE_NAME} ${SELF_IP}:5432 check port 7000 backup
EOF

setsebool -P haproxy_connect_any 1 2>/dev/null || true
sudo systemctl enable --now haproxy

echo "PostgreSQL HA installation complete"
echo "  Primary endpoint: ${SELF_IP}:5433"
echo "  Read endpoint:    ${SELF_IP}:5434"
echo "  Patroni API:      ${SELF_IP}:7000"
