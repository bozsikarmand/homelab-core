#!/bin/bash
set -euo pipefail

# host-flip-boot.sh — flip the Proxmox boot order to the FDE disk, on the
# Proxmox host, after a successful conversion and before the first reboot.
#
# This step is REQUIRED, not optional: OVMF garbage-collects EFI boot entries
# whose disk is not connected at boot. With the cloud-image disk first in the
# PVE boot order, OVMF never connects the FDE disk, so the freshly created
# "OL9-FDE" NVRAM entry is deleted on the first reboot and the VM silently
# boots the old plaintext disk forever.
FDE_VM_ID="${FDE_VM_ID:?FDE_VM_ID is required}"
FDE_BOOT_IFACE="${FDE_BOOT_IFACE:?FDE_BOOT_IFACE is required}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

if [[ ! "$FDE_VM_ID" =~ ^[0-9]+$ ]]; then
  echo "Invalid FDE_VM_ID: $FDE_VM_ID" >&2
  exit 1
fi
if [[ ! "$FDE_BOOT_IFACE" =~ ^[a-z]+[0-9]+$ ]]; then
  echo "Invalid FDE_BOOT_IFACE: $FDE_BOOT_IFACE" >&2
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

# keep net0 in the order as a last-resort boot device
ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" \
  "qm set '$FDE_VM_ID' --boot 'order=${FDE_BOOT_IFACE};net0'"
echo "host-flip-boot: VM $FDE_VM_ID now boots $FDE_BOOT_IFACE first"
