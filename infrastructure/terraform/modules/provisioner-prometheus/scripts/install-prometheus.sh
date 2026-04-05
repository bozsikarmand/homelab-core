#!/bin/bash
#
# Prometheus + Grafana + Alertmanager Installation Script
# Installs the monitoring stack via rootless Podman systemd services.
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }

# Defaults
PROMETHEUS_VERSION="v3.10.0"
GRAFANA_VERSION="12.4.2"
ALERTMANAGER_VERSION="v0.31.1"
PROMETHEUS_RETENTION="30d"
GRAFANA_ADMIN_USER="admin"
GRAFANA_ADMIN_PASSWORD=""
ORCHESTRATOR_HOST=""
DOMAIN=""
DASHBOARD_FILE=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --prometheus-version) PROMETHEUS_VERSION="$2"; shift 2 ;;
    --grafana-version) GRAFANA_VERSION="$2"; shift 2 ;;
    --alertmanager-version) ALERTMANAGER_VERSION="$2"; shift 2 ;;
    --retention) PROMETHEUS_RETENTION="$2"; shift 2 ;;
    --grafana-admin-user) GRAFANA_ADMIN_USER="$2"; shift 2 ;;
    --grafana-admin-password) GRAFANA_ADMIN_PASSWORD="$2"; shift 2 ;;
    --orchestrator-host) ORCHESTRATOR_HOST="$2"; shift 2 ;;
    --domain) DOMAIN="$2"; shift 2 ;;
    --dashboard-file) DASHBOARD_FILE="$2"; shift 2 ;;
    *) log_error "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$GRAFANA_ADMIN_PASSWORD" ]]; then
  log_error "Usage: $0 --grafana-admin-password <password> [options]"
  exit 1
fi

# --- Prerequisites ---
log_info "Installing prerequisites..."
sudo dnf install -y podman firewalld jq curl 2>/dev/null || sudo yum install -y podman firewalld jq curl
sudo systemctl enable --now firewalld
sudo loginctl enable-linger "$(whoami)" 2>/dev/null || true

# --- Firewall ---
log_info "Configuring firewall..."
sudo firewall-cmd --permanent --add-port=9090/tcp   # Prometheus
sudo firewall-cmd --permanent --add-port=3000/tcp   # Grafana
sudo firewall-cmd --permanent --add-port=9093/tcp   # Alertmanager
sudo firewall-cmd --reload

# --- Directories ---
log_info "Creating directories..."
sudo mkdir -p /opt/prometheus/config /opt/prometheus/data
sudo mkdir -p /opt/grafana/config/provisioning/datasources /opt/grafana/config/provisioning/dashboards /opt/grafana/data /opt/grafana/dashboards
sudo mkdir -p /opt/alertmanager/config /opt/alertmanager/data

# --- Prometheus config ---
log_info "Writing Prometheus configuration..."
SCRAPE_CONFIGS="
    scrape_configs:
      - job_name: 'prometheus'
        static_configs:
          - targets: ['localhost:9090']

      - job_name: 'node'
        static_configs:
          - targets: ['localhost:9100']"

if [[ -n "$ORCHESTRATOR_HOST" ]]; then
  SCRAPE_CONFIGS="$SCRAPE_CONFIGS

      - job_name: 'orchestrator'
        metrics_path: '/api/metrics'
        scrape_interval: 30s
        static_configs:
          - targets: ['${ORCHESTRATOR_HOST}']"
fi

sudo tee /opt/prometheus/config/prometheus.yml > /dev/null << EOF
global:
  scrape_interval: 30s
  evaluation_interval: 30s

alerting:
  alertmanagers:
    - static_configs:
        - targets: ['localhost:9093']
${SCRAPE_CONFIGS}
EOF

# --- Alertmanager config ---
log_info "Writing Alertmanager configuration..."
sudo tee /opt/alertmanager/config/alertmanager.yml > /dev/null << 'EOF'
global:
  resolve_timeout: 5m

route:
  receiver: 'default'
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h

receivers:
  - name: 'default'
EOF

# --- Grafana provisioning ---
log_info "Writing Grafana provisioning configs..."
sudo tee /opt/grafana/config/provisioning/datasources/prometheus.yml > /dev/null << 'EOF'
apiVersion: 1
datasources:
  - name: Prometheus
    type: prometheus
    uid: PBFA97CFB590B2093
    access: proxy
    url: http://localhost:9090
    isDefault: true
    editable: false
EOF

sudo tee /opt/grafana/config/provisioning/dashboards/default.yml > /dev/null << 'EOF'
apiVersion: 1
providers:
  - name: 'default'
    orgId: 1
    type: file
    disableDeletion: false
    editable: true
    options:
      path: /var/lib/grafana/dashboards
      foldersFromFilesStructure: true
EOF

# --- Dashboard ---
if [[ -n "$DASHBOARD_FILE" && -f "$DASHBOARD_FILE" ]]; then
  log_info "Installing dashboard..."
  sudo cp "$DASHBOARD_FILE" /opt/grafana/dashboards/homelab-overview.json
fi

# --- Permissions ---
sudo chown -R 65534:65534 /opt/prometheus/data
sudo chown -R 472:472 /opt/grafana/data /opt/grafana/dashboards

# --- Systemd services ---
log_info "Creating systemd services..."

GRAFANA_ROOT_URL=""
if [[ -n "$DOMAIN" ]]; then
  GRAFANA_ROOT_URL="-e GF_SERVER_ROOT_URL=https://grafana.${DOMAIN}"
fi

sudo tee /etc/systemd/system/prometheus.service > /dev/null << EOF
[Unit]
Description=Prometheus Monitoring
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f prometheus
ExecStart=/usr/bin/podman run --name prometheus --rm \\
  --network=host \\
  -v /opt/prometheus/config:/etc/prometheus:z \\
  -v /opt/prometheus/data:/prometheus:z \\
  docker.io/prom/prometheus:${PROMETHEUS_VERSION} \\
  --config.file=/etc/prometheus/prometheus.yml \\
  --storage.tsdb.path=/prometheus \\
  --storage.tsdb.retention.time=${PROMETHEUS_RETENTION} \\
  --web.enable-lifecycle
ExecStop=/usr/bin/podman stop prometheus
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo tee /etc/systemd/system/grafana.service > /dev/null << EOF
[Unit]
Description=Grafana Dashboard
After=network-online.target prometheus.service
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f grafana
ExecStart=/usr/bin/podman run --name grafana --rm \\
  --network=host \\
  -v /opt/grafana/config/provisioning:/etc/grafana/provisioning:z \\
  -v /opt/grafana/data:/var/lib/grafana:z \\
  -v /opt/grafana/dashboards:/var/lib/grafana/dashboards:z \\
  -e GF_SECURITY_ADMIN_USER=${GRAFANA_ADMIN_USER} \\
  -e GF_SECURITY_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASSWORD} \\
  -e GF_USERS_ALLOW_SIGN_UP=false \\
  ${GRAFANA_ROOT_URL} \\
  docker.io/grafana/grafana:${GRAFANA_VERSION}
ExecStop=/usr/bin/podman stop grafana
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

sudo tee /etc/systemd/system/alertmanager.service > /dev/null << EOF
[Unit]
Description=Prometheus Alertmanager
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f alertmanager
ExecStart=/usr/bin/podman run --name alertmanager --rm \\
  --network=host \\
  -v /opt/alertmanager/config:/etc/alertmanager:z \\
  -v /opt/alertmanager/data:/alertmanager:z \\
  docker.io/prom/alertmanager:${ALERTMANAGER_VERSION} \\
  --config.file=/etc/alertmanager/alertmanager.yml \\
  --storage.path=/alertmanager
ExecStop=/usr/bin/podman stop alertmanager
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

# --- Credentials file ---
sudo mkdir -p /opt/grafana
sudo tee /opt/grafana/admin-credentials.json > /dev/null << EOF
{"username": "${GRAFANA_ADMIN_USER}", "password": "${GRAFANA_ADMIN_PASSWORD}"}
EOF
sudo chmod 640 /opt/grafana/admin-credentials.json
sudo chown root:wheel /opt/grafana/admin-credentials.json

# --- Start ---
log_info "Starting monitoring services..."
sudo systemctl daemon-reload
sudo systemctl enable --now prometheus
sudo systemctl enable --now grafana
sudo systemctl enable --now alertmanager

sleep 5
if systemctl is-active --quiet prometheus && systemctl is-active --quiet grafana; then
  log_success "Monitoring stack installed and running!"
else
  log_error "Some services failed to start"
  systemctl status prometheus grafana alertmanager --no-pager || true
  exit 1
fi
