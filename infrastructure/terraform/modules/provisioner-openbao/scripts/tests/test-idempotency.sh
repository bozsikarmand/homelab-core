#!/bin/bash
set -euo pipefail

# Local idempotency test for install-openbao.sh.
# Mocks systemctl/podman/firewall-cmd so the script can run against a temp
# /opt/openbao without touching the host system.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SCRIPT="${SCRIPT_DIR}/../install-openbao.sh"

TEST_ROOT=$(mktemp -d)
trap 'rm -rf "${TEST_ROOT}"' EXIT

# Fake home directory for systemd user units.
FAKE_HOME="${TEST_ROOT}/home"
mkdir -p "${FAKE_HOME}/.config/systemd/user" "${FAKE_HOME}/.local/bin"

# Fake /opt/openbao mounted under TEST_ROOT.
FAKE_OPT="${TEST_ROOT}/opt/openbao"
mkdir -p "${FAKE_OPT}/config" "${FAKE_OPT}/data" "${FAKE_OPT}/logs" "${FAKE_OPT}/certs"

# Mock commands on PATH.
MOCK_BIN="${TEST_ROOT}/bin"
mkdir -p "${MOCK_BIN}"

cat > "${MOCK_BIN}/systemctl" <<'EOF'
#!/bin/bash
case "$1" in
  --user)
    shift
    case "$1" in
      is-active) exit 1 ;; # simulate not running for first run
      daemon-reload) exit 0 ;;
      enable) exit 0 ;;
      start) exit 0 ;;
      status) exit 0 ;;
    esac
    ;;
esac
exit 0
EOF

cat > "${MOCK_BIN}/podman" <<'EOF'
#!/bin/bash
exit 0
EOF

cat > "${MOCK_BIN}/firewall-cmd" <<'EOF'
#!/bin/bash
exit 0
EOF

cat > "${MOCK_BIN}/sudo" <<'EOF'
#!/bin/bash
exec "$@"
EOF

cat > "${MOCK_BIN}/openssl" <<'EOF'
#!/bin/bash
# Record the openssl subcommand that was invoked.
cmd="$1"
echo "$cmd" >> /tmp/openbao-openssl-called
# Parse arguments to find -out and -in files.
out_file=""
in_file=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -out) out_file="$2"; shift 2 ;;
    -in) in_file="$2"; shift 2 ;;
    -key) key_file="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$cmd" == "genrsa" ]]; then
  echo "fake-key" > "$out_file"
fi
if [[ "$cmd" == "req" ]]; then
  echo "fake-cert" > "$out_file"
fi
if [[ "$cmd" == "x509" ]]; then
  if [[ "${2:-}" == "-checkend" ]]; then
    # Pretend cert is valid.
    exit 0
  fi
  if [[ -n "$in_file" ]]; then
    echo "X509v3 Subject Alternative Name:
    IP:127.0.0.1, IP:10.0.0.1, DNS:openbao"
  fi
fi
EOF

chmod +x "${MOCK_BIN}"/*

# Run twice and capture whether openssl was invoked on the second run.
export PATH="${MOCK_BIN}:${PATH}"
export HOME="${FAKE_HOME}"
export XDG_RUNTIME_DIR="${TEST_ROOT}/run"
export API_ADDR="https://10.0.0.1:8200"
export CLUSTER_ADDR="https://10.0.0.1:8201"
export STORAGE="file"
export ENABLE_UI="true"

# Bind /opt/openbao in script to TEST_ROOT/opt/openbao by prefixing commands.
# Simpler approach: create a fake install script that substitutes paths.
FAKE_INSTALL="${TEST_ROOT}/install-openbao-test.sh"
# Create a fake install script that uses temp paths and exits after the
# service start, skipping the real wait-for-health loop.
sed -e "s|/opt/openbao|${FAKE_OPT}|g" \
    -e "s|~/.config/systemd/user|${FAKE_HOME}/.config/systemd/user|g" \
    -e "s|~/.local/bin|${FAKE_HOME}/.local/bin|g" \
    "$INSTALL_SCRIPT" > "$FAKE_INSTALL"

# Replace the final wait loop with an early exit.
awk '
  /# Wait for OpenBao to start/{ print; print "    echo \"Mock: skipping health wait in test\""; print "    exit 0"; exit }
  { print }
' "$FAKE_INSTALL" > "${FAKE_INSTALL}.tmp" && mv "${FAKE_INSTALL}.tmp" "$FAKE_INSTALL"
chmod +x "$FAKE_INSTALL"

# Helper: check whether openssl generated a cert/key (genrsa/req) vs just validated (x509).
is_generation() {
  grep -qE '^(genrsa|req)' /tmp/openbao-openssl-called 2>/dev/null
}

# First run.
rm -f /tmp/openbao-openssl-called
"$FAKE_INSTALL"
if ! is_generation; then
  echo "FAIL: openssl cert generation was not invoked on first run" >&2
  exit 1
fi

# Second run: simulate running service.
cat > "${MOCK_BIN}/systemctl" <<'EOF'
#!/bin/bash
case "$1" in
  --user)
    shift
    case "$1" in
      is-active) exit 0 ;;
      daemon-reload) exit 0 ;;
      enable) exit 0 ;;
      start) exit 0 ;;
      status) exit 0 ;;
    esac
    ;;
esac
exit 0
EOF

rm -f /tmp/openbao-openssl-called
"$FAKE_INSTALL"
if is_generation; then
  echo "FAIL: openssl cert generation was invoked on second run" >&2
  exit 1
fi

echo "PASS: install-openbao.sh is idempotent in local mock test"
