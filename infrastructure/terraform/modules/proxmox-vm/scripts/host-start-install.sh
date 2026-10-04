#!/bin/bash
set -euo pipefail

# host-start-install.sh — kickstart mode: attach the installer ISO (ide2) and
# the OEMDRV ISO (ide1). Boot order is DISK-FIRST on purpose: the empty
# disk has no bootloader so OVMF falls through to the DVD; after the install
# the disk wins and the reinstall loop is impossible (reboot --eject alone
# proved unreliable on PVE — observed live as a second anaconda pass).
# Runs on the Proxmox host via SSH. The bpg provider exposes only one cdrom,
# so the second media is attached here (the VM is created stopped).
FDE_VM_ID="${FDE_VM_ID:?FDE_VM_ID is required}"
BOOT_ISO_PATH="${BOOT_ISO_PATH:?BOOT_ISO_PATH is required (e.g. local:iso/OL9U6-x86_64-boot-uek.iso)}"
OEMDRV_PATH="${OEMDRV_PATH:?OEMDRV_PATH is required (e.g. local:iso/<vm>-oemdrv.iso)}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

[[ "$FDE_VM_ID" =~ ^[0-9]+$ ]] || { echo "Invalid FDE_VM_ID" >&2; exit 1; }
[[ "$BOOT_ISO_PATH" =~ ^[a-z0-9_-]+:iso/[A-Za-z0-9._-]+$ ]] || { echo "Invalid BOOT_ISO_PATH" >&2; exit 1; }
[[ "$OEMDRV_PATH" =~ ^[a-z0-9_-]+:iso/[A-Za-z0-9._-]+$ ]] || { echo "Invalid OEMDRV_PATH" >&2; exit 1; }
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
VM_ID="$1"
BOOT_ISO="$2"
OEMDRV="$3"
# ide2 is the cloud-init drive — installer media goes on ide0/ide1
qm set "$VM_ID" --ide0 "$BOOT_ISO,media=cdrom" >/dev/null
qm set "$VM_ID" --ide1 "$OEMDRV,media=cdrom" >/dev/null
qm set "$VM_ID" --boot order=virtio0\;ide0\;net0 >/dev/null
# The VM must see the installer media AT BOOT: if it is already running
# (provider started it, or a leftover from an interrupted run — observed
# live as a black screen booted from the empty disk), stop it first.
if qm status "$VM_ID" 2>/dev/null | grep -q running; then
  qm stop "$VM_ID" --timeout 10 >/dev/null 2>&1 || qm stop "$VM_ID" >/dev/null
  for i in $(seq 1 15); do
    qm status "$VM_ID" 2>/dev/null | grep -q stopped && break
    sleep 2
  done
fi
qm start "$VM_ID" >/dev/null
# Anaconda occasionally misses the OEMDRV media at first boot (observed live:
# the installer sits at the INSTALLATION SUMMARY waiting for manual input).
# A single early reboot re-rolls the detection BEFORE any disk writes (the ks
# run partitions early; at ~25s we are still in init/early-userspace), and a
# second independent draw makes the miss a ~1%-osztályú esemény.
sleep 25
qm reboot "$VM_ID" --timeout 5 >/dev/null 2>&1 || qm reset "$VM_ID" >/dev/null 2>&1 || true
echo "host-start-install: VM $VM_ID installing from $BOOT_ISO (ks: $OEMDRV; one early reboot applied)"
EOS
)

ok=0
for attempt in 1 2 3 4 5 6; do
  if ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" \
  "bash -s -- '$FDE_VM_ID' '$BOOT_ISO_PATH' '$OEMDRV_PATH'" <<<"$REMOTE"; then
    ok=1
    break
  fi
  echo "host-start-install: attempt $attempt/6 failed, waiting 20s"
  sleep 20
done
[[ "$ok" == "1" ]] || { echo "host-start-install: giving up" >&2; exit 1; }
