#!/bin/bash
set -euo pipefail

# Install OpenBao Agent binary on a VM
# Usage: install-agent.sh --version <version>

LOG_FILE="/var/log/openbao-agent-install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

OPENBAO_VERSION="${OPENBAO_VERSION:-2.1.0}"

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

validate_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_version "$OPENBAO_VERSION" "OpenBao version"

echo "=== Installing OpenBao Agent v${OPENBAO_VERSION} ==="

# Check if already installed with correct version
if command -v bao &>/dev/null; then
  INSTALLED_VERSION=$(bao version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' || echo "unknown")
  if [[ "$INSTALLED_VERSION" == "$OPENBAO_VERSION" ]]; then
    echo "OpenBao v${OPENBAO_VERSION} already installed"
    exit 0
  fi
  echo "Upgrading from v${INSTALLED_VERSION} to v${OPENBAO_VERSION}"
fi

# Detect architecture
ARCH=$(uname -m)
case "$ARCH" in
  x86_64)  BAO_ARCH="amd64" ;;
  aarch64) BAO_ARCH="arm64" ;;
  *) echo "ERROR: Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

# Download and install
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

BAO_URL="https://github.com/openbao/openbao/releases/download/v${OPENBAO_VERSION}/bao_${OPENBAO_VERSION}_linux_${BAO_ARCH}.tar.gz"
echo "Downloading from: ${BAO_URL}"

curl -fSL -o "$TMPDIR/bao.tar.gz" "$BAO_URL"
tar xzf "$TMPDIR/bao.tar.gz" -C "$TMPDIR"

sudo install -o root -g root -m 0755 "$TMPDIR/bao" /usr/local/bin/bao

# Create agent user and directories
if ! id openbao-agent &>/dev/null; then
  sudo useradd --system --home-dir /etc/openbao-agent --shell /usr/sbin/nologin openbao-agent
fi

sudo mkdir -p /etc/openbao-agent /var/lib/openbao-agent /var/log/openbao-agent
sudo chown openbao-agent:openbao-agent /etc/openbao-agent /var/lib/openbao-agent /var/log/openbao-agent
sudo chmod 750 /etc/openbao-agent /var/lib/openbao-agent

echo "OpenBao Agent v${OPENBAO_VERSION} installed"
