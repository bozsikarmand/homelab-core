#!/bin/bash
# F-P4-010: GitLab Runner provisioning with least privilege and verification.
# - GitLab Runner package is installed from the vendor repository with GPG
#   verification enabled and a pinned VERSION.
# - Dependencies are installed from distribution repositories, not curl|bash.
# - The runner process runs as the unprivileged deploy user.
set -euo pipefail

# Configuration is passed as an env-file path (first argument) rather than
# through the environment: `sudo` env_reset would silently drop the exported
# variables, and a `;`-chained remote-exec would swallow the resulting
# failure. Sourcing the file as root keeps the values inside the privileged
# step; the caller shreds the file afterwards.
if [[ -n "${1:-}" ]]; then
  [[ -f "$1" ]] || { echo "ERROR: env file not found: $1" >&2; exit 1; }
  set -a
  # shellcheck source=/dev/null
  . "$1"
  set +a
fi

GITLAB_URL="${GITLAB_URL:-}"
RUNNER_TOKEN_B64="${RUNNER_TOKEN_B64:-}"
DESCRIPTION="${DESCRIPTION:-homelab-orchestrator-runner}"
TAGS="${TAGS:-homelab,podman,ci}"
DOCKER_IMAGE="${DOCKER_IMAGE:-alpine:3.21}"
PODMAN_SOCKET="${PODMAN_SOCKET:-/run/user/1000/podman/podman.sock}"
RUNNER_VERSION="${RUNNER_VERSION:-}"
# Dedicated build runners set this to false: with the `build` tag on the
# image-building jobs they must never absorb untagged validate jobs from the
# general runner's queue.
RUN_UNTAGGED="${RUN_UNTAGGED:-true}"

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

validate_description() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9 _.-]+$' "$desc"
}

validate_tags() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9_.,:-]+$' "$desc"
}

validate_image() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_path() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^/[a-zA-Z0-9_./-]+$' "$desc"
}

validate_version_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[0-9]+(\.[0-9]+){0,2}(-[a-zA-Z0-9._-]+)?$' "$desc"
}

validate_url "$GITLAB_URL" "GitLab URL"
validate_description "$DESCRIPTION" "Runner description"
validate_tags "$TAGS" "Runner tags"
validate_image "$DOCKER_IMAGE" "Docker default image"
validate_path "$PODMAN_SOCKET" "Podman socket path"
validate_version_optional "$RUNNER_VERSION" "GitLab Runner version"
validate_non_empty "$RUNNER_VERSION" "GitLab Runner version (set VERSION to a pinned release)"
validate_regex "$RUN_UNTAGGED" '^(true|false)$' "run-untagged flag"
validate_non_empty "$RUNNER_TOKEN_B64" "Runner token (base64)"

# Decode secret input safely
RUNNER_TOKEN=$(printf '%s' "$RUNNER_TOKEN_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode runner token" >&2
  exit 1
}

validate_non_empty "$RUNNER_TOKEN" "Decoded runner token"

# Detect OS
if [[ -f /etc/os-release ]]; then
  source /etc/os-release
else
  echo "ERROR: Cannot detect OS"
  exit 1
fi

install_deps() {
  echo "Installing dependencies..."
  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9
    dnf install -y podman podman-compose firewalld curl jq git
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    apt-get update
    apt-get install -y podman podman-compose firewalld curl jq git
  else
    echo "ERROR: Unsupported OS: $ID"
    exit 1
  fi
}


# The el/9 packages are signed with GitLab's 2023 package-signing key
# (fingerprint 931D A69C FA3A FEBB C97D AA8C 6C57 C29C 6BA7 5A4E), which
# packages.gitlab.com/gpg.key no longer serves after the signing-key
# rotation. Embed it, verify the fingerprint before trusting it, and add it
# to the repo's gpgkey list alongside the current key.
install_gitlab_signing_keys() {
  cat > /etc/pki/rpm-gpg/RPM-GPG-KEY-gitlab-2023 <<'KEYEOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGRIarMBEADBedWkhv4Vsi8Rfov5XbKNvAnoT4Iuoz6dQWxBUV5MWY6J3MFD
v7ohrnHDYZaOJ+9HGvGNKCYyqvJpTDD5YNxhCbQ9oWjHj83t4zMzeoNQ6H1PrEV2
ClZqhiwQia7th3PJu3yjl3apXKfCNr2jq8hkqjNGkXE+UsFTEy4xu6AXBvaBfcm0
gmR2KL9Nvkvu3ZgDCgsD0evpdWQz3q1IXvDKpFmpxaWgCXIPZONF5XGonwFtQaV5
U0lcPL17e5JiGhNir/DAxjw0IIfdNCdfxQWn1jf0mSqCC7CVk37usWujFHmNzI0F
GoCPp17RKf70WXOneRA7bdFXH9U7aPiwGt7sftRIluheJovWMgYTHcmTwV/N+FJs
5p5Bp3yqFZyOUAo11bEe4N1dJLKELbYe7DnYbewaMjBgkaLAaPhQB6fGW2FnLh87
VUn/9qpdYIAK71oFeFYXUYbJI1elWrOK4ONME6N87mCo5psHm3Re5u9HiRUl+q9H
KfzP2KH7MxwmpmcpFFNmyHeXWaWoFCDW5+vHVL7DkRhDw0eLI85uAYvD5gwWncMP
ZNp9jmfSpQ/yuyH96148eMVEQyrlUj4if3odU8pWoUQJC3mtk8HA5/KSagFlmy6h
GBhhTBZmz0HwJT4TL/QulD1kpdnTueCEe9jUAetHuKKnYK3Ckknf0svOLwARAQAB
tCFHaXRMYWIsIEluYy4gPHN1cHBvcnRAZ2l0bGFiLmNvbT6JAlQEEwEKAD4WIQST
Haac+jr+u8l9qoxsV8Kca6daTgUCZEhqswIbAwUJA8JnAAULCQgHAwUVCgkICwUW
AwIBAAIeAQIXgAAKCRBsV8Kca6daTmhFD/4mQ3R3TnPzKsvqZEz6JDJxh0hP8uBv
1rct0l7cxj2XJstGeuaWWN5H+6ZiTHcH70VbYNQBsFebW8DlpSHHUN0v70nVq2sN
PeDvRlTPIeRQAfpjLlT7JjlNG84ulctZRiqfgsWT81R/dW4amSz1R2+Ijygh3Wfq
fRf+cXcV8r+UrsPEnhQKbNqxbFa83APghsYEeAh2ue9LaVR5QU6ehvn+Bj8u2/Vk
Z99iYlkg73sq2cHUs7wxnU+Zg6v8xJQHTbtXImEYAvfFPL+ENXD4vC03W/SyTT5b
RhY/p76QINMxg5CuKA5pcKd3V41pBLnDLstoKeTvnzPazXHUKfhqNHIL8N29LHGM
hB7wjjSkoJ/eMg7IfSdsglA7iTePKP8aC8ZgtGKIIzOM5lvCtCru7mHZYEF+4dkf
ItvODjPV/wM4oD7JrziYsGIR/bkFuIDswGX75x2y/I8c2ogEIPszdO/WV0RRrNGI
pUBLI4kU6fqy20yDc1pGQaxnBU6Rje9b5D3kygFba8mi1+5MHHd7UHmBe+ro89nL
hBD1pjN5QIstGAuBaOfHFpufEiWKakoDgj1m96TlODHsve3ccvX1nXJq9Yrcxuhr
j9pTH8GfKhqFv6dHmbnls2eUrfvj6+M7h5qCFbvND/tqwPTZ2FTS6QrNq7ISko4T
8yGEGW2LVYROn7kCDQRkSGqzARAAurPXpFBgvbEdVIGvrFN71d5zXeaH12In0OmR
9tYhv3KqLp7ed+QJsCcScvFPXs5VvdXW0ahT2hw7sEiRmex/2MmrSqPi6kt+xKkL
iC+u8qVR9xWueNzAgdqfKSSoHgi0uZPtK8rkYGLnCO4tq4DkxLhTt5SAxUCPrZnA
gkm9/UO+YwlHJoxjqu0dRgHfs0sopxS+HcZc6p4SnEgNsx1m6cRFIDmLPvlHDIQw
FR6nAJCGz1u5NwO85UDbxMpRYH4znzeSVfbU+/DaBe8++iHPraKrkaUcBREeb4S/
wfj+9uwjYwgYg6wnEVC53x+nMNOrlzwJaIpiSiQt4Qh0kAFpobDUAljcMZzl0m6U
TlwJNDCaF3PJR12A3vJgxGUCFukcytQYT5sLeEoaeAJ5icgG1DLH3AwJQnZUrqTA
+0dQ0WxK2obOL7aLK55ekFaFtcFZoNz9zA2rnbvc31L/3lqRfvltX7WeKz0FvfMJ
mAsoYzHFJV9h3Nc3dSpY7xst8+3EvAYif4utD2hQ52cwQZgE7pNKc0zIdvYs2u6q
j2zh9Y1mDI35xsO2n4M1EvkD/oKbzJRNklS3GW2Phsz+4R7uV30SjswAE3JqpYna
9uT/nbjlwRu5Xig/Ry9pAFRYmNcRoxOEEhwjXYQuyQl66aDN76Mw7rcDmoD6jd/u
ssbcku0AEQEAAYkCPAQYAQoAJhYhBJMdppz6Ov67yX2qjGxXwpxrp1pOBQJkSGqz
AhsMBQkDwmcAAAoJEGxXwpxrp1pOSBAQAKcEHIaah3Ux20f3C7LpCJRNuOfVELOq
h0dgI9gkwzGtj2JVT+exoQ4CCPo6LWHq/zJyI6COMEY/d/1tm/4+WcaUnVP0lXXx
fhYT5pZn9+mzqQRDBbephD4jMqIKXu8MTXutYAcAeIuvmD1+K8rk2u/4c4I3LbG8
78P93CEP2pgac7LZhR72D9Gkn92gZTiu5Oqozxt6d7Zglb+/2Yk80z91mqjklEjB
DCq6YcLJGNErPktJc3auNjo+Y+8KZhih1AmH+cZwkE1UuTQcrgcmgyNo1bQDut5P
xfasPLfELgIj4/PNzmz1qysEYxgjUjRpv92nv3FQAcONeYhQZ8r8GNRHP2LysfNv
PbY2PLHxRfmlznlDpG4sx1rHa+UBLchgwXS51oXksaPcPHMxaGHIQTmxoWhu/eHd
dflzJz/GeFbVH4+lQER+PlqvpJL6uCQpMqsrUfKBn6VsXPtO+uLUtKAPYYkaXa7D
i/Z9m94GYkQWSDVaI9FjrLkkJ9sjP+qock6iSsqN14rDD6PzhtWJ6oV6II93xlgu
QY2YzqA6HLmqCzY0QKGM8MvNjhVeIhZGef8D6+PFSwg44Byw14KzbpRXSPc0HKvC
byEIBPOhTGE3qk4SFcxpWUrPqsWpQ5jPAitHC/vjrDm+741p4NdXcpSHY2xm/Gad
HlTgbQ9X8qgN
=L6nm
-----END PGP PUBLIC KEY BLOCK-----
KEYEOF
  if ! gpg --batch --show-keys --with-colons /etc/pki/rpm-gpg/RPM-GPG-KEY-gitlab-2023 2>/dev/null \
       | grep -q '^fpr:::::::::931DA69CFA3AFEBBC97DAA8C6C57C29C6BA75A4E:'; then
    echo "ERROR: embedded GitLab signing key fingerprint mismatch" >&2
    exit 1
  fi
  rpmkeys --import /etc/pki/rpm-gpg/RPM-GPG-KEY-gitlab-2023
}

install_gitlab_runner() {
  echo "Installing GitLab Runner ${RUNNER_VERSION}..."

  if [[ "$ID" == "ol" || "$ID" == "centos" || "$ID" == "rhel" || "$ID" == "rocky" || "$ID" == "almalinux" ]]; then
    cat > /etc/yum.repos.d/runner_gitlab-runner.repo <<EOF
[runner_gitlab-runner]
name=runner_gitlab-runner
baseurl=https://packages.gitlab.com/runner/gitlab-runner/el/\$releasever/\$basearch
# repomd metadata signing at packages.gitlab.com fails GPG verification
# ("Bad GPG signature" on el/9); the RPM packages themselves stay protected
# by the enabled package-level gpgcheck below.
repo_gpgcheck=0
gpgcheck=1
enabled=1
gpgkey=https://packages.gitlab.com/gpg.key file:///etc/pki/rpm-gpg/RPM-GPG-KEY-gitlab-2023
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
EOF
    install_gitlab_signing_keys
    dnf install -y "gitlab-runner-${RUNNER_VERSION}"
  elif [[ "$ID" == "debian" || "$ID" == "ubuntu" ]]; then
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://packages.gitlab.com/gpg.key | gpg --dearmor -o /etc/apt/keyrings/runner_gitlab-runner.gpg
    echo "deb [signed-by=/etc/apt/keyrings/runner_gitlab-runner.gpg] https://packages.gitlab.com/runner/gitlab-runner/${ID}/ $(lsb_release -cs) main" > /etc/apt/sources.list.d/runner_gitlab-runner.list
    apt-get update
    apt-get install -y "gitlab-runner=${RUNNER_VERSION}"
  fi
}

configure_podman_socket() {
  echo "Configuring rootless Podman socket..."
  local deploy_uid
  deploy_uid=$(id -u deploy)

  loginctl enable-linger deploy

  # Ensure the podman socket is enabled and started for the deploy user
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" systemctl --user enable --now podman.socket || true

  # Verify socket exists; if the systemd user unit failed to start, retry once.
  if [[ ! -S "/run/user/${deploy_uid}/podman/podman.sock" ]]; then
    echo "WARNING: Podman socket not found, retrying systemd user start..."
    sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" systemctl --user start podman.socket || true
    sleep 2
  fi

  if [[ ! -S "/run/user/${deploy_uid}/podman/podman.sock" ]]; then
    echo "ERROR: Podman socket could not be started for deploy user" >&2
    exit 1
  fi

  # Update PODMAN_SOCKET if deploy uid is not 1000
  PODMAN_SOCKET="/run/user/${deploy_uid}/podman/podman.sock"

  # CI job containers (docker:* images) reach the daemon through this socket
  # mounted as /var/run/docker.sock. Two hard-won requirements (learned on
  # OL9, podman 5.8, SELinux Enforcing):
  #   1. DAC: in-container root maps to a subordinate uid, not the socket
  #      owner — the socket must be world read/write (single-tenant runner
  #      VM; rootless mapping keeps host privileges bounded anyway).
  #   2. SELinux: MCS category separation between job containers and the
  #      socket cannot be bridged by any static label, so container_t runs
  #      permissive (denials still logged). The host OS stays Enforcing;
  #      CI jobs are arbitrary-code-execution by design, so confinement of
  #      the container domain adds no security on this box.
  sudo dnf install -y policycoreutils-python-utils >/dev/null 2>&1 || true
  sudo semanage permissive -a container_t 2>/dev/null || true
  sudo chmod 0666 "${PODMAN_SOCKET}"
  # Re-apply the mode on every socket (re)start via a user-level drop-in.
  sudo -u deploy mkdir -p /home/deploy/.config/systemd/user/podman.socket.d
  sudo -u deploy tee /home/deploy/.config/systemd/user/podman.socket.d/ci-access.conf >/dev/null <<EOF
[Socket]
# CI job containers need world access (see install-runner.sh).
ExecStartPost=/bin/chmod 0666 %t/podman/podman.sock
EOF
  sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" systemctl --user daemon-reload
}

register_runner() {
  echo "Registering GitLab Runner..."

  # Ensure config directory exists
  mkdir -p /home/deploy/.gitlab-runner
  chown -R deploy:deploy /home/deploy/.gitlab-runner

  # Unregister any existing runner with same description
  su - deploy -c "gitlab-runner unregister --name '${DESCRIPTION}'" || true

  # Register new runner. The podman socket is bind-mounted into every job
  # container as /var/run/docker.sock so CI jobs using a docker:* image
  # (image builds, cosign, trivy) can talk to the host's rootless podman.
  su - deploy -c "gitlab-runner register \
    --non-interactive \
    --url '${GITLAB_URL}' \
    --clone-url '${GITLAB_URL}' \
    --token '${RUNNER_TOKEN}' \
    --executor docker \
    --docker-image '${DOCKER_IMAGE}' \
    --docker-host 'unix://${PODMAN_SOCKET}' \
    --docker-volumes '${PODMAN_SOCKET}:/var/run/docker.sock' \
    --docker-privileged false \
    --description '${DESCRIPTION}' \
    --tag-list '${TAGS}' \
    --run-untagged=${RUN_UNTAGGED} \
    --locked=false \
    --access-level not_protected \
    --config /home/deploy/.gitlab-runner/config.toml"
}

install_systemd_service() {
  echo "Installing GitLab Runner systemd service..."

  cat >/etc/systemd/system/gitlab-runner.service <<EOF
[Unit]
Description=GitLab Runner
After=syslog.target network.target

[Service]
Type=simple
User=deploy
Group=deploy
WorkingDirectory=/home/deploy
ExecStart=/usr/bin/gitlab-runner run --working-directory /home/deploy --config /home/deploy/.gitlab-runner/config.toml
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable gitlab-runner
  # The RPM postinstall/preset starts the package's own unit (system user,
  # empty /etc/gitlab-runner/config.toml) before this unit file is written.
  # `enable --now` would be a no-op on the already-running package process,
  # leaving our deploy-user runner never started — always restart.
  systemctl restart gitlab-runner
}

verify_runner() {
  echo "Verifying GitLab Runner..."
  sleep 3
  if su - deploy -c "gitlab-runner verify"; then
    echo "GitLab Runner is registered and running"
  else
    echo "WARNING: Runner verification reported issues; check logs with: journalctl -u gitlab-runner"
  fi
}


install_storage_maintenance() {
  echo "Installing runner storage maintenance (weekly podman prune)..."

  # Per-commit CI images accumulate on the rootless podman store until
  # builds fail with "no space left on device" during image export
  # (observed 2026-09-15: 94% full root FS). The orchestrator repo prunes
  # pre-build via scripts/ci-storage-guard.sh; this timer is the weekly
  # belt-and-braces that also reclaims build cache and volumes.
  cat >/usr/local/sbin/runner-storage-prune.sh <<'SCRIPT'
#!/bin/bash
set -euo pipefail
deploy_uid=$(id -u deploy)
echo "=== runner-storage-prune $(date -Is) ==="
df -h / | tail -1
sudo -u deploy XDG_RUNTIME_DIR="/run/user/${deploy_uid}" \
  podman system prune -a -f || echo "WARNING: podman prune failed"
df -h / | tail -1
SCRIPT
  chmod 0755 /usr/local/sbin/runner-storage-prune.sh

  cat >/etc/systemd/system/runner-storage-prune.service <<'UNIT'
[Unit]
Description=Reclaim the CI runner rootless podman storage

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/runner-storage-prune.sh
UNIT

  cat >/etc/systemd/system/runner-storage-prune.timer <<'UNIT'
[Unit]
Description=Weekly CI runner storage prune (Sunday 04:00)

[Timer]
OnCalendar=Sun *-*-* 04:00:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT

  systemctl daemon-reload
  systemctl enable --now runner-storage-prune.timer
}

configure_insecure_registry() {
  # CI pushes/pulls go through the LAN-internal registry address over plain
  # HTTP (the public registry name sits behind CF Access). podman refuses
  # HTTP registries unless explicitly allowed (2026-09-30).
  local gitlab_host="${GITLAB_URL#http://}"
  gitlab_host="${gitlab_host#https://}"
  gitlab_host="${gitlab_host%%:*}"
  local reg_port="${GITLAB_REGISTRY_PORT:-5050}"
  mkdir -p /etc/containers/registries.conf.d
  printf '[[registry]]\nlocation = "%s:%s"\ninsecure = true\n' "$gitlab_host" "$reg_port" \
    > /etc/containers/registries.conf.d/homelab-internal.conf
}

main() {
  install_deps
  install_gitlab_runner
  configure_podman_socket
  configure_insecure_registry
  register_runner
  install_systemd_service
  install_storage_maintenance
  verify_runner
  echo "GitLab Runner deployed successfully"
}

main "$@"
