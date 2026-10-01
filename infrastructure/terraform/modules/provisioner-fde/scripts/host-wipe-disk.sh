#!/bin/bash
set -euo pipefail

# host-wipe-disk.sh — detach and free the ORIGINAL plaintext boot disk of a
# converted FDE VM. Runs from the machine executing terraform, SSH-ing into
# the Proxmox host. Only invoke after provisioner-fde's two verified reboots.
# Env contract (validated, never interpolated unescaped):
FDE_VM_ID="${FDE_VM_ID:?FDE_VM_ID is required}"
FDE_ORIG_BOOT_IFACE="${FDE_ORIG_BOOT_IFACE:?FDE_ORIG_BOOT_IFACE is required}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

if [[ ! "$FDE_VM_ID" =~ ^[0-9]+$ ]]; then
  echo "Invalid FDE_VM_ID: $FDE_VM_ID" >&2
  exit 1
fi
if [[ ! "$FDE_ORIG_BOOT_IFACE" =~ ^[a-z]+[0-9]+$ ]]; then
  echo "Invalid FDE_ORIG_BOOT_IFACE: $FDE_ORIG_BOOT_IFACE" >&2
  exit 1
fi
if [[ ! "$PROXMOX_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "Invalid PROXMOX_USER: $PROXMOX_USER" >&2
  exit 1
fi
if [[ -n "$PROXMOX_HOST" && ! "$PROXMOX_HOST" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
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
IFACE="$2"
LINE=$(qm config "$VM_ID" | grep -E "^${IFACE}:" | head -1 || true)
if [[ -z "$LINE" ]]; then
  echo "host-wipe: ${IFACE} not attached to VM ${VM_ID} — already wiped"
  exit 0
fi
# line shape: virtio0: local-lvm:vm-198-disk-1,iothread=1,size=40G
VOLREF=$(echo "$LINE" | sed -E 's/^[^:]*:[[:space:]]*//' | cut -d, -f1 | tr -d ' ')
case "$VOLREF" in
  *:vm-*) ;;
  *) echo "host-wipe: refusing unexpected volume reference: $VOLREF" >&2; exit 1 ;;
esac
qm set "$VM_ID" --delete "$IFACE"
pvesm free "$VOLREF"
echo "host-wipe: detached ${IFACE} and freed ${VOLREF} on VM ${VM_ID}"
EOS
)

ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" "bash -s -- '$FDE_VM_ID' '$FDE_ORIG_BOOT_IFACE'" <<<"$REMOTE"
