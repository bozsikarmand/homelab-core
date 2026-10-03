#!/bin/bash
set -euo pipefail

# host-ensure-iso.sh — idempotently ensure an ISO exists on the Proxmox host
# ISO datastore (downloads + checksum-verifies on first use). The bpg
# provider's download_file has no visible progress and stalled silently on
# the Oracle CDN (observed 2026-10-03), so the download lives here where
# curl/sha256sum errors are loud.
ISO_NAME="${ISO_NAME:?ISO_NAME is required (file name on the datastore)}"
ISO_URL="${ISO_URL:?ISO_URL is required}"
ISO_SHA256="${ISO_SHA256:?ISO_SHA256 is required}"
ISO_DIR="${ISO_DIR:-/var/lib/vz/template/iso}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

[[ "$ISO_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Invalid ISO_NAME" >&2; exit 1; }
[[ "$ISO_SHA256" =~ ^[0-9a-f]{64}$ ]] || { echo "Invalid ISO_SHA256" >&2; exit 1; }
[[ "$PROXMOX_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Invalid PROXMOX_USER" >&2; exit 1; }
[[ "$PROXMOX_HOST" =~ ^[a-zA-Z0-9_.-]+$ ]] || { echo "Invalid PROXMOX_HOST" >&2; exit 1; }

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10
  -o BatchMode=yes
  -o IdentitiesOnly=yes
  -i "$PROXMOX_KEY_PATH"
)

REMOTE=$(cat <<'EOS'
set -euo pipefail
ISO_DIR="$1"; ISO_NAME="$2"; ISO_URL="$3"; ISO_SHA256="$4"
TARGET="$ISO_DIR/$ISO_NAME"
if [[ -f "$TARGET" ]]; then
  echo "host-ensure-iso: $ISO_NAME already present"
  exit 0
fi
TMP="$TARGET.part"
trap 'rm -f "$TMP"' EXIT
echo "host-ensure-iso: downloading $ISO_URL"
curl -fSL --connect-timeout 15 --retry 3 -o "$TMP" "$ISO_URL"
echo "$ISO_SHA256  $TMP" | sha256sum -c - >/dev/null \
  || { echo "host-ensure-iso: CHECKSUM MISMATCH for $ISO_NAME" >&2; exit 1; }
mv "$TMP" "$TARGET"
echo "host-ensure-iso: $ISO_NAME ready ($(du -h "$TARGET" | cut -f1))"
EOS
)

ok=0
for attempt in 1 2 3 4 5 6; do
  if ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" \
  "bash -s -- '$ISO_DIR' '$ISO_NAME' '$ISO_URL' '$ISO_SHA256'" <<<"$REMOTE"; then
    ok=1
    break
  fi
  echo "host-ensure-iso: attempt $attempt/6 failed, waiting 20s"
  sleep 20
done
[[ "$ok" == "1" ]] || { echo "host-ensure-iso: giving up" >&2; exit 1; }
