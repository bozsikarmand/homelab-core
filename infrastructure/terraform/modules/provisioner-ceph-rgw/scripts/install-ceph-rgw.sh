#!/bin/bash
set -euo pipefail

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

mkdir -p /opt/ceph-rgw/data /opt/ceph-rgw/etc
chown -R deploy:deploy /opt/ceph-rgw

cat > /opt/ceph-rgw/podman-compose.yml <<EOF
version: "3.8"
services:
  ceph-demo:
    image: docker.io/ceph/daemon:latest-reef
    container_name: ceph-rgw
    privileged: true
    environment:
      - MON_IP=127.0.0.1
      - CEPH_PUBLIC_NETWORK=0.0.0.0/0
      - CEPH_DAEMON=demo
      - DEMO_SECRETS=/opt/ceph-rgw/etc/secrets.json
      - RGW_USER=${RGW_USER}
      - RGW_PASSWORD=${RGW_PASSWORD}
    ports:
      - "8080:8080"
      - "8443:8443"
    volumes:
      - /opt/ceph-rgw/data:/var/lib/ceph:Z
      - /opt/ceph-rgw/etc:/opt/ceph-rgw/etc:Z
    restart: unless-stopped
EOF
chown deploy:deploy /opt/ceph-rgw/podman-compose.yml

# Persist demo secrets
jq -n \
  --arg user "$RGW_USER" \
  --arg pass "$RGW_PASSWORD" \
  '{rgw_user: $user, rgw_password: $pass}' > /opt/ceph-rgw/etc/secrets.json
chown deploy:deploy /opt/ceph-rgw/etc/secrets.json
chmod 600 /opt/ceph-rgw/etc/secrets.json

sudo -u deploy /usr/bin/podman-compose -f /opt/ceph-rgw/podman-compose.yml up -d

for i in {1..120}; do
  if curl -fsS "http://localhost:8080" >/dev/null 2>&1 || curl -fsS "http://localhost:8080/admin" >/dev/null 2>&1; then
    echo "Ceph RGW is ready"
    break
  fi
  sleep 5
  if [[ "$i" -eq 120 ]]; then
    echo "ERROR: Ceph RGW did not become ready" >&2
    exit 1
  fi
done

echo "Ceph RGW installation complete"
echo "  S3 endpoint: http://localhost:8080"
echo "  User:        ${RGW_USER}"
