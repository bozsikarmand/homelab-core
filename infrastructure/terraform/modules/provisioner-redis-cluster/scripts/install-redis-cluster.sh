#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  . "$ENV_FILE"
  set +a
fi

NODE_NAME="${NODE_NAME:-$(printf '%s' 'cmVkaXMtMQ==' | base64 -d)}"
NODE_INDEX="${NODE_INDEX:-$(printf '%s' 'MA==' | base64 -d)}"
SELF_IP="${SELF_IP:-$(printf '%s' 'MTI3LjAuMC4x' | base64 -d)}"
MASTER_PORT="${MASTER_PORT:-$(printf '%s' 'NjM3OQ==' | base64 -d)}"
REPLICA_PORT="${REPLICA_PORT:-$(printf '%s' 'NjM4MA==' | base64 -d)}"
BUS_OFFSET="${BUS_OFFSET:-$(printf '%s' 'MTAwMDA=' | base64 -d)}"
REDIS_PASSWORD_B64="${REDIS_PASSWORD_B64:-}"
CLUSTER_NODES_B64="${CLUSTER_NODES:-}"
IS_BOOTSTRAP="${IS_BOOTSTRAP:-$(printf '%s' 'MA==' | base64 -d)}"

if [[ -z "$REDIS_PASSWORD_B64" || -z "$CLUSTER_NODES_B64" ]]; then
  echo "ERROR: REDIS_PASSWORD and CLUSTER_NODES are required" >&2
  exit 1
fi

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

REDIS_PASSWORD=$(printf '%s' "$REDIS_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode REDIS_PASSWORD" >&2
  exit 1
}

CLUSTER_NODES=$(printf '%s' "$CLUSTER_NODES_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode CLUSTER_NODES" >&2
  exit 1
}

# We expect at least 3 nodes for a Redis cluster
NODE_COUNT=$(echo "$CLUSTER_NODES" | jq 'length')
if [[ "$NODE_COUNT" -lt 3 ]]; then
  echo "ERROR: Redis Cluster requires at least 3 nodes (got $NODE_COUNT)" >&2
  exit 1
fi

MASTER_BUS_PORT=$((MASTER_PORT + BUS_OFFSET))
REPLICA_BUS_PORT=$((REPLICA_PORT + BUS_OFFSET))

mkdir -p /opt/redis/config /opt/redis/data/master /opt/redis/data/replica
chown -R deploy:deploy /opt/redis

write_redis_conf() {
  local port="$1"
  local bus_port="$2"
  local name="$3"
  # Inside the container /opt/redis/data/<name> is mounted at /data.
  local data_dir="/data"

  cat > "/opt/redis/config/${name}.conf" <<EOF
port ${port}
cluster-enabled yes
cluster-config-file nodes-${name}.conf
cluster-node-timeout 5000
cluster-announce-ip ${SELF_IP}
cluster-announce-port ${port}
cluster-announce-bus-port ${bus_port}
appendonly yes
appendfilename "appendonly-${name}.aof"
dir ${data_dir}
requirepass ${REDIS_PASSWORD}
masterauth ${REDIS_PASSWORD}
protected-mode no
bind 0.0.0.0
maxmemory-policy allkeys-lru
EOF
  chown deploy:deploy "/opt/redis/config/${name}.conf"
}

write_redis_conf "$MASTER_PORT" "$MASTER_BUS_PORT" "master"
write_redis_conf "$REPLICA_PORT" "$REPLICA_BUS_PORT" "replica"

# Ensure Podman short-name resolution is configured
if [[ ! -f /etc/containers/registries.conf.d/99-homelab.conf ]]; then
  sudo mkdir -p /etc/containers/registries.conf.d
  echo 'unqualified-search-registries = ["docker.io"]' | sudo tee /etc/containers/registries.conf.d/99-homelab.conf >/dev/null
fi

# Generate podman-compose file
sudo -u deploy mkdir -p /opt/redis
cat > /opt/redis/podman-compose.yml <<EOF
version: "3.8"
services:
  redis-master:
    image: docker.io/library/redis:7-alpine
    container_name: redis-master
    command: ["redis-server", "/usr/local/etc/redis/redis.conf"]
    ports:
      - "${MASTER_PORT}:${MASTER_PORT}"
      - "${MASTER_BUS_PORT}:${MASTER_BUS_PORT}"
    volumes:
      - /opt/redis/config/master.conf:/usr/local/etc/redis/redis.conf:ro,Z
      - /opt/redis/data/master:/data:Z
    restart: unless-stopped
  redis-replica:
    image: docker.io/library/redis:7-alpine
    container_name: redis-replica
    command: ["redis-server", "/usr/local/etc/redis/redis.conf"]
    ports:
      - "${REPLICA_PORT}:${REPLICA_PORT}"
      - "${REPLICA_BUS_PORT}:${REPLICA_BUS_PORT}"
    volumes:
      - /opt/redis/config/replica.conf:/usr/local/etc/redis/redis.conf:ro,Z
      - /opt/redis/data/replica:/data:Z
    restart: unless-stopped
EOF
chown deploy:deploy /opt/redis/podman-compose.yml

# Start containers
ensure_podman
ensure_podman_compose

# Rootless podman needs linger enabled and XDG_RUNTIME_DIR for sudo -u deploy
sudo loginctl enable-linger deploy 2>/dev/null || true
DEPLOY_UID=$(id -u deploy)
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman-compose -f /opt/redis/podman-compose.yml up -d

# Wait for local instances to be reachable
ensure_package redis

wait_for_redis() {
  local port="$1"
  for i in {1..60}; do
    if redis-cli -h "$SELF_IP" -p "$port" -a "$REDIS_PASSWORD" ping 2>/dev/null | grep -q PONG; then
      echo "Redis on port $port is ready"
      return 0
    fi
    sleep 2
  done
  echo "ERROR: Redis on port $port did not become ready" >&2
  echo "=== podman ps ===" >&2
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman ps --all >&2 || true
  echo "=== redis-master logs ===" >&2
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman logs redis-master >&2 || true
  echo "=== redis-replica logs ===" >&2
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${DEPLOY_UID}" /usr/bin/podman logs redis-replica >&2 || true
  return 1
}

wait_for_redis "$MASTER_PORT"
wait_for_redis "$REPLICA_PORT"

# Bootstrap the cluster from node 0
if [[ "$IS_BOOTSTRAP" == "1" ]]; then
  echo "Bootstrapping Redis Cluster from node ${NODE_NAME}..."

  # Wait for all other nodes to be reachable
  for node in $(echo "$CLUSTER_NODES" | jq -r '.[]'); do
    if [[ "$node" == "$SELF_IP" ]]; then
      continue
    fi
    for i in {1..60}; do
      if redis-cli -h "$node" -p "$MASTER_PORT" -a "$REDIS_PASSWORD" ping 2>/dev/null | grep -q PONG; then
        echo "Node $node master is reachable"
        break
      fi
      sleep 2
      if [[ "$i" -eq 60 ]]; then
        echo "ERROR: Node $node master did not become reachable" >&2
        exit 1
      fi
    done
  done

  # Build cluster create command: master on each node, then replica on each node
  MASTER_NODES=()
  REPLICA_NODES=()
  for node in $(echo "$CLUSTER_NODES" | jq -r '.[]'); do
    MASTER_NODES+=("${node}:${MASTER_PORT}")
    REPLICA_NODES+=("${node}:${REPLICA_PORT}")
  done

  # Only create cluster if not already part of one
  CLUSTER_INFO=$(redis-cli -h "$SELF_IP" -p "$MASTER_PORT" -a "$REDIS_PASSWORD" cluster info 2>/dev/null || true)
  if echo "$CLUSTER_INFO" | grep -q "cluster_state:ok"; then
    echo "Redis Cluster already formed and healthy"
  else
    echo "Creating Redis Cluster with ${#MASTER_NODES[@]} masters and ${#REPLICA_NODES[@]} replicas..."
    yes yes | redis-cli --cluster create \
      "${MASTER_NODES[@]}" \
      "${REPLICA_NODES[@]}" \
      --cluster-replicas 1 \
      -a "$REDIS_PASSWORD"
  fi
fi

echo "Redis Cluster node ${NODE_NAME} setup complete"
