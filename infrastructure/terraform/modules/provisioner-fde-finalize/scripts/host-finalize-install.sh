#!/bin/bash
set -euo pipefail

# host-finalize-install.sh — after a successful kickstart install:
#   1. flip the boot order back to the disk (removes the install ISO from the
#      boot path)
#   2. eject the installer ISO (ide2) and the OEMDRV ISO (ide3) — the OEMDRV
#      contains the LUKS passphrase and must not linger on the datastore
#   3. free the per-VM OEMDRV ISO from the ISO datastore
FDE_VM_ID="${FDE_VM_ID:?FDE_VM_ID is required}"
OEMDRV_ISO="${OEMDRV_ISO:?OEMDRV_ISO is required (e.g. local:iso/<vm>-oemdrv.iso)}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

if [[ ! "$FDE_VM_ID" =~ ^[0-9]+$ ]]; then
  echo "Invalid FDE_VM_ID: $FDE_VM_ID" >&2
  exit 1
fi
if [[ ! "$OEMDRV_ISO" =~ ^[a-z0-9_-]+:iso/[A-Za-z0-9._-]+$ ]]; then
  echo "Invalid OEMDRV_ISO: $OEMDRV_ISO" >&2
  exit 1
fi
if [[ ! "$PROXMOX_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "Invalid PROXMOX_USER: $PROXMOX_USER" >&2
  exit 1
fi
if [[ ! "$PROXMOX_HOST" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "Invalid PROXMOX_HOST: $PROXMOX_HOST" >&2
  exit 1
fi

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
VM_ID="$1"
OEMDRV="$2"
qm set "$VM_ID" --boot 'order=virtio0;net0' >/dev/null
qm set "$VM_ID" --delete ide2 >/dev/null 2>&1 || true
qm set "$VM_ID" --delete ide3 >/dev/null 2>&1 || true
pvesm free "$OEMDRV" >/dev/null 2>&1 || true
echo "host-finalize-install: VM $VM_ID boots disk-only; installer + OEMDRV ejected, $OEMDRV freed"
EOS
)

ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" \
  "bash -s -- '$FDE_VM_ID' '$OEMDRV_ISO'" <<<"$REMOTE"
