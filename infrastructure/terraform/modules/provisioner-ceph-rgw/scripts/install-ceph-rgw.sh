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

RGW_USER="${RGW_USER:-$(printf '%s' 'aG9tZWxhYg==' | base64 -d)}"
RGW_PASSWORD_B64="${RGW_PASSWORD_B64:-}"

if [[ -z "$RGW_PASSWORD_B64" ]]; then
  echo "ERROR: RGW_PASSWORD is required" >&2
  exit 1
fi

RGW_PASSWORD=$(printf '%s' "$RGW_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode RGW_PASSWORD" >&2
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

mkdir -p /opt/ceph-rgw/data /opt/ceph-rgw/etc

# The ceph demo entrypoint feeds CEPH_DEMO_SECRET_KEY into sed expressions that
# use '/' as the delimiter, so a secret containing '/' (or '+') aborts the
# entrypoint and the container crash-loops. Sanitize defensively; deploy
# generates sed-safe secrets already, this also covers operator-supplied ones.
DEMO_SECRET_KEY=$(printf '%s' "${RGW_PASSWORD}" | tr '/+' '_-')

# Ceph demo container needs privileged mode and kernel module access, so run it
# with root podman instead of rootless.
cat > /opt/ceph-rgw/podman-compose.yml <<EOF
version: "3.8"
services:
  ceph-demo:
    # digest pin: what the latest-pacific tag pointed at on 2026-09-19
    # (the tag itself has not moved since 2021-08; no immutable version
    #    tags exist for the pacific line of ceph/daemon)
    image: docker.io/ceph/daemon@sha256:261bbe628f4b438f5bf10de5a8ee05282f2697a5a2cb7ff7668f776b61b9d586
    container_name: ceph-rgw
    privileged: true
    environment:
      - MON_IP=127.0.0.1
      - CEPH_PUBLIC_NETWORK=0.0.0.0/0
      - CEPH_DAEMON=demo
      - DEMO_SECRETS=/opt/ceph-rgw/etc/secrets.json
      - CEPH_DEMO_UID=${RGW_USER}
      - CEPH_DEMO_ACCESS_KEY=${RGW_USER}
      - CEPH_DEMO_SECRET_KEY=${DEMO_SECRET_KEY}
      - RGW_NAME=rgw.armands.dev
    ports:
      - "8080:8080"
      - "8443:8443"
    volumes:
      - /opt/ceph-rgw/data:/var/lib/ceph:Z
      - /opt/ceph-rgw/etc:/opt/ceph-rgw/etc:Z
    restart: unless-stopped
EOF

ensure_podman
ensure_podman_compose

# The ceph-demo container runs privileged, which maps every host device into
# the spec; crun then asks the systemd cgroup manager to install an eBPF
# device filter. Current OL9 images ship systemd built WITHOUT BPF_FRAMEWORK
# and cgroup v2 has no devices controller, so the filter cannot be installed
# and every container start fails with "systemd failed to install eBPF
# device filter" (image drift, observed 2026-10-12). Switching rootful podman
# to the cgroupfs manager makes crun install the filter itself via its own
# eBPF support. Single-purpose VM, so a global containers.conf is fine.
printf '[engine]\ncgroup_manager = "cgroupfs"\n' > /etc/containers/containers.conf

# Persist demo secrets (the sanitized secret is the effective S3 credential).
jq -n \
  --arg user "$RGW_USER" \
  --arg pass "$DEMO_SECRET_KEY" \
  '{rgw_user: $user, rgw_password: $pass}' > /opt/ceph-rgw/etc/secrets.json
chmod 600 /opt/ceph-rgw/etc/secrets.json

# Pull image explicitly with retries; Ceph demo image is large.
/usr/bin/podman pull --retry 5 docker.io/ceph/daemon@sha256:261bbe628f4b438f5bf10de5a8ee05282f2697a5a2cb7ff7668f776b61b9d586

/usr/bin/podman-compose -f /opt/ceph-rgw/podman-compose.yml up -d  # lint-ignore: rootless

# Enable auto-start after host reboot via a systemd system unit
sudo tee /etc/systemd/system/ceph-rgw-compose.service >/dev/null <<EOF
[Unit]
Description=Ceph RGW demo container
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=/opt/ceph-rgw
ExecStart=/usr/bin/podman-compose -f /opt/ceph-rgw/podman-compose.yml up -d
ExecStop=/usr/bin/podman-compose -f /opt/ceph-rgw/podman-compose.yml down

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable ceph-rgw-compose.service

for i in {1..180}; do
  status=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:8080" 2>/dev/null || echo "000")
  # RGW returns 404 on / when no bucket exists, but that means the gateway is up
  if [[ "$status" == "200" || "$status" == "403" || "$status" == "404" ]]; then
    echo "Ceph RGW is ready (HTTP ${status})"
    break
  fi
  sleep 5
  if [[ "$i" -eq 180 ]]; then
    echo "ERROR: Ceph RGW did not become ready" >&2
    /usr/bin/podman logs ceph-rgw --tail 50 >&2 || true
    exit 1
  fi
done

echo "Ceph RGW installation complete"
echo "  S3 endpoint: http://localhost:8080"
echo "  User:        ${RGW_USER}"
