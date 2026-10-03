#!/bin/bash
set -euo pipefail

# host-reboot-vm.sh — reboot a VM from the Proxmox host and wait for SSH.
# Host-side reboot (instead of in-guest `systemctl reboot`) because the
# guest approach races the dying terraform SSH session and sometimes never
# reboots at all.
FDE_VM_ID="${FDE_VM_ID:?FDE_VM_ID is required}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

if [[ ! "$FDE_VM_ID" =~ ^[0-9]+$ ]]; then
  echo "Invalid FDE_VM_ID: $FDE_VM_ID" >&2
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

# qm reboot falls back to stop/start when the guest agent cannot confirm
ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" \
  "qm reboot '$FDE_VM_ID' >/dev/null 2>&1 || { qm stop '$FDE_VM_ID' --timeout 15 >/dev/null 2>&1 || true; qm start '$FDE_VM_ID' >/dev/null; }"
echo "host-reboot-vm: VM $FDE_VM_ID reboot triggered"

# the actual SSH wait is done by the terraform local-exec in fde_wait_*
