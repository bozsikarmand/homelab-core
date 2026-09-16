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

GRAFANA_ADMIN_PASSWORD_B64="${GRAFANA_ADMIN_PASSWORD_B64:-}"
DOMAIN="${DOMAIN:-$(printf '%s' 'bG9jYWw=' | base64 -d)}"

if [[ -z "$GRAFANA_ADMIN_PASSWORD_B64" ]]; then
  echo "ERROR: GRAFANA_ADMIN_PASSWORD is required" >&2
  exit 1
fi

GRAFANA_ADMIN_PASSWORD=$(printf '%s' "$GRAFANA_ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode GRAFANA_ADMIN_PASSWORD" >&2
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

mkdir -p /opt/monitoring/{victoriametrics,loki,grafana/provisioning/datasources,grafana/provisioning/dashboards}
chown -R deploy:deploy /opt/monitoring

# Grafana datasource provisioning
cat > /opt/monitoring/grafana/provisioning/datasources/datasources.yml <<EOF
apiVersion: 1
datasources:
  - name: VictoriaMetrics
    type: prometheus
    access: proxy
    url: http://victoriametrics:8428
    isDefault: true
    editable: false
  - name: Loki
    type: loki
    access: proxy
    url: http://loki:3100
    editable: false
EOF
chown -R deploy:deploy /opt/monitoring/grafana

# Loki minimal config
cat > /opt/monitoring/loki/loki.yml <<EOF
auth_enabled: false
server:
  http_listen_port: 3100
  grpc_listen_port: 9096
common:
  path_prefix: /loki
  storage:
    filesystem:
      chunks_directory: /loki/chunks
      rules_directory: /loki/rules
  replication_factor: 1
  ring:
    kvstore:
      store: inmemory
schema_config:
  configs:
    - from: 2020-10-24
      store: boltdb-shipper
      object_store: filesystem
      schema: v11
      index:
        prefix: index_
        period: 24h
EOF
chown deploy:deploy /opt/monitoring/loki/loki.yml

# Podman compose
cat > /opt/monitoring/podman-compose.yml <<EOF
version: "3.8"
services:
  victoriametrics:
    image: docker.io/victoriametrics/victoria-metrics:v1.152.0
    container_name: victoriametrics
    command:
      - "--promscrape.config=/etc/victoriametrics/scrape.yml"
      - "--retentionPeriod=30d"
      - "--httpListenAddr=:8428"
    ports:
      - "8428:8428"
    volumes:
      - victoriametrics-data:/victoria-metrics-data
      - /opt/monitoring/victoriametrics/scrape.yml:/etc/victoriametrics/scrape.yml:ro,Z
    restart: unless-stopped

  loki:
    image: docker.io/grafana/loki:2.9.17
    container_name: loki
    command: ["-config.file=/etc/loki/loki.yml"]
    ports:
      - "3100:3100"
    volumes:
      - /opt/monitoring/loki/loki.yml:/etc/loki/loki.yml:ro,Z
      - loki-data:/loki
    restart: unless-stopped

  grafana:
    image: docker.io/grafana/grafana:13.2.2
    container_name: grafana
    environment:
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_ADMIN_PASSWORD}
      GF_USERS_ALLOW_SIGN_UP: "false"
      GF_SERVER_ROOT_URL: "https://monitoring.${DOMAIN}"
    ports:
      - "3000:3000"
    volumes:
      - grafana-data:/var/lib/grafana
      - /opt/monitoring/grafana/provisioning:/etc/grafana/provisioning:ro,Z
    depends_on:
      - victoriametrics
      - loki
    restart: unless-stopped

volumes:
  victoriametrics-data:
  loki-data:
  grafana-data:
EOF
chown deploy:deploy /opt/monitoring/podman-compose.yml

ensure_podman
ensure_podman_compose

# Minimal scrape config (self-monitoring + placeholder for orchestrator)
cat > /opt/monitoring/victoriametrics/scrape.yml <<EOF
global:
  scrape_interval: 15s
scrape_configs:
  - job_name: 'victoriametrics'
    static_configs:
      - targets: ['localhost:8428']
  - job_name: 'loki'
    static_configs:
      - targets: ['localhost:3100']
  - job_name: 'grafana'
    static_configs:
      - targets: ['localhost:3000']
EOF
chown deploy:deploy /opt/monitoring/victoriametrics/scrape.yml

# Rootless podman needs linger enabled and XDG_RUNTIME_DIR for sudo -u deploy
sudo loginctl enable-linger deploy 2>/dev/null || true
DEPLOY_UID=$(id -u deploy)

# Pre-pull images so podman-compose does not hang on a slow/intermittent pull.
for image in docker.io/victoriametrics/victoria-metrics:v1.152.0 docker.io/grafana/loki:2.9.17 docker.io/grafana/grafana:13.2.2; do
  echo "Pulling ${image}..."
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman pull --retry 5 "$image"
done

sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman-compose -f /opt/monitoring/podman-compose.yml up -d

# Wait for services
for svc in "victoriametrics:8428" "loki:3100" "grafana:3000"; do
  name=${svc%%:*}
  port=${svc##*:}
  echo "Waiting for ${name} on port ${port}..."
  for i in {1..60}; do
    if curl -fsS --max-time 5 "http://localhost:${port}/" >/dev/null 2>&1 || curl -fsS --max-time 5 "http://localhost:${port}/ready" >/dev/null 2>&1; then
      echo "${name} is ready"
      break
    fi
    sleep 2
    if [[ "$i" -eq 60 ]]; then
      echo "ERROR: ${name} did not become ready" >&2
      echo "=== podman ps ===" >&2
      sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman ps --all >&2 || true
      echo "=== ${name} logs ===" >&2
      sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman logs "$name" >&2 || true
      exit 1
    fi
  done
done

# Enable auto-start after host reboot via a systemd user unit
mkdir -p /home/deploy/.config/systemd/user
cat > /home/deploy/.config/systemd/user/monitoring-compose.service <<EOF
[Unit]
Description=Monitoring podman-compose
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=XDG_RUNTIME_DIR=/run/user/%U
ExecStart=/usr/bin/podman-compose -f /opt/monitoring/podman-compose.yml up -d
ExecStop=/usr/bin/podman-compose -f /opt/monitoring/podman-compose.yml down

[Install]
WantedBy=default.target
EOF
chown -R deploy:deploy /home/deploy/.config/systemd/user
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user daemon-reload
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" systemctl --user enable monitoring-compose.service

echo "Monitoring stack installation complete"
echo "  VictoriaMetrics: http://localhost:8428"
echo "  Loki:            http://localhost:3100"
echo "  Grafana:         http://localhost:3000"
