#!/bin/bash
set -euo pipefail

HEADSCALE_URL="${HEADSCALE_URL:-}"
AUTH_KEY_B64="${AUTH_KEY_B64:-}"
OPERATOR="${OPERATOR:-root}"
TAGS="${TAGS:-}"
ACCEPT_ROUTES="${ACCEPT_ROUTES:-false}"
ADVERTISE_ROUTES="${ADVERTISE_ROUTES:-}"
VERSION="${VERSION:-}"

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

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_username() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-z_][a-z0-9_-]*$' "$desc"
}

validate_bool() {
  local val="$1" desc="$2"
  validate_regex "$val" '^(true|false)$' "$desc"
}

validate_version_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_tags_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[a-zA-Z0-9_.,:-]*$' "$desc"
}

validate_routes_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  IFS=',' read -ra routes <<< "$val"
  for route in "${routes[@]}"; do
    route=$(echo "$route" | xargs)
    [[ -z "$route" ]] && continue
    local ip cidr
    ip="${route%/*}"
    cidr="${route#"$ip"}"
    if [[ -n "$cidr" && ! "$cidr" =~ ^/([0-9]|[12][0-9]|3[0-2])$ ]]; then
      echo "ERROR: Invalid CIDR suffix in $desc: $route" >&2
      exit 1
    fi
    if [[ ! "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
      echo "ERROR: Invalid IP address in $desc: $route" >&2
      exit 1
    fi
    local IFS='.'
    local -a octets
    read -ra octets <<< "$ip"
    for octet in "${octets[@]}"; do
      if (( 10#$octet > 255 )); then
        echo "ERROR: Invalid IP address in $desc: $route" >&2
        exit 1
      fi
    done
  done
}

validate_url "$HEADSCALE_URL" "Headscale URL"
validate_username "$OPERATOR" "Operator"
validate_bool "$ACCEPT_ROUTES" "accept-routes"
validate_version_optional "$VERSION" "Tailscale version"
validate_tags_optional "$TAGS" "Tags"
validate_routes_optional "$ADVERTISE_ROUTES" "Advertise routes"
validate_non_empty "$AUTH_KEY_B64" "Auth key (base64)"

# Decode secret input safely
AUTH_KEY=$(printf '%s' "$AUTH_KEY_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode auth key" >&2
  exit 1
}

validate_non_empty "$AUTH_KEY" "Decoded auth key"

# Detect OS
if [[ -f /etc/os-release ]]; then
  source /etc/os-release
else
  echo "ERROR: Cannot detect OS"
  exit 1
fi

install_tailscale() {
  echo "Installing Tailscale..."
  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    # Oracle Linux / RHEL family
    dnf config-manager --add-repo "https://pkgs.tailscale.com/stable/${ID}/${VERSION_ID:=9}/tailscale.repo" || \
      dnf config-manager --add-repo "https://pkgs.tailscale.com/stable/rhel/${VERSION_ID:=9}/tailscale.repo"
    if [[ -n "$VERSION" ]]; then
      dnf install -y "tailscale-${VERSION}"
    else
      dnf install -y tailscale
    fi
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    apt-get update
    apt-get install -y curl gnupg
    curl -fsSL "https://pkgs.tailscale.com/stable/${ID}/${VERSION_CODENAME}.noarmor.gpg" | tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null
    curl -fsSL "https://pkgs.tailscale.com/stable/${ID}/${VERSION_CODENAME}.tailscale-keyring.list" | tee /etc/apt/sources.list.d/tailscale.list
    apt-get update
    if [[ -n "$VERSION" ]]; then
      apt-get install -y "tailscale=${VERSION}"
    else
      apt-get install -y tailscale
    fi
  else
    echo "ERROR: Unsupported OS: $ID"
    exit 1
  fi
}

enable_ip_forwarding() {
  echo "Enabling IP forwarding..."
  sysctl -w net.ipv4.ip_forward=1
  sysctl -w net.ipv6.conf.all.forwarding=1
  cat >/etc/sysctl.d/99-tailscale-forwarding.conf <<EOF
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
}

configure_tailscale() {
  echo "Configuring Tailscale..."
  systemctl enable tailscaled
  systemctl start tailscaled

  local UP_ARGS="--login-server=${HEADSCALE_URL} --auth-key=${AUTH_KEY} --operator=${OPERATOR}"

  if [[ -n "$TAGS" ]]; then
    UP_ARGS="${UP_ARGS} --tags=${TAGS}"
  fi

  if [[ "$ACCEPT_ROUTES" == true ]]; then
    UP_ARGS="${UP_ARGS} --accept-routes"
  fi

  if [[ -n "$ADVERTISE_ROUTES" ]]; then
    UP_ARGS="${UP_ARGS} --advertise-routes=${ADVERTISE_ROUTES}"
  fi

  # Reset any existing tailscale state before registering
  tailscale down --accept-routes || true
  tailscale up ${UP_ARGS}
}

verify_connection() {
  echo "Verifying Tailscale connection..."
  sleep 3
  if tailscale status; then
    echo "Tailscale connected successfully"
  else
    echo "ERROR: Tailscale status check failed"
    exit 1
  fi
}

main() {
  install_tailscale
  enable_ip_forwarding
  configure_tailscale
  verify_connection
}

main "$@"
