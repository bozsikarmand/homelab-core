#!/bin/bash
set -euo pipefail

# host-build-oemdrv.sh — build the per-VM OEMDRV ISO (ks.cfg) on the Proxmox
# host. Anaconda automatically searches for media labeled OEMDRV and uses
# ks.cfg from it — this is how the installer is driven non-interactively
# without remastering the boot ISO.
#
# All values travel in a script on ssh stdin (values embedded as base64 where
# secret); the passphrase never appears in any argv. The ISO is rebuilt
# whenever the ks-relevant inputs change (terraform triggers).
FDE_VM_NAME="${FDE_VM_NAME:?FDE_VM_NAME is required}"
FDE_IP_CIDR="${FDE_IP_CIDR:?FDE_IP_CIDR is required}"
FDE_GATEWAY="${FDE_GATEWAY:?FDE_GATEWAY is required (may be empty for dhcp)}"
FDE_DNS="${FDE_DNS:?FDE_DNS is required}"
FDE_ISO_NAME="${FDE_ISO_NAME:?FDE_ISO_NAME is required}"
FDE_PASSPHRASE_B64="${FDE_PASSPHRASE_B64:?FDE_PASSPHRASE_B64 is required}"
PROXMOX_HOST="${PROXMOX_HOST:?PROXMOX_HOST is required}"
PROXMOX_USER="${PROXMOX_USER:-root}"
PROXMOX_KEY_PATH="${PROXMOX_KEY_PATH:?PROXMOX_KEY_PATH is required}"

[[ "$FDE_VM_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || { echo "Invalid FDE_VM_NAME" >&2; exit 1; }
[[ "$FDE_ISO_NAME" =~ ^[a-z0-9._-]+\.iso$ ]] || { echo "Invalid FDE_ISO_NAME" >&2; exit 1; }
[[ ${#FDE_PASSPHRASE_B64} -ge 43 ]] || { echo "FDE_PASSPHRASE_B64 too short" >&2; exit 1; }

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10
  -o BatchMode=yes
  -o IdentitiesOnly=yes
  -i "$PROXMOX_KEY_PATH"
)

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"
{
  printf 'VM_NAME=%q\n' "$FDE_VM_NAME"
  printf 'IP_CIDR=%q\n' "$FDE_IP_CIDR"
  printf 'GATEWAY=%q\n' "$FDE_GATEWAY"
  printf 'DNS=%q\n' "$FDE_DNS"
  printf 'ISO_NAME=%q\n' "$FDE_ISO_NAME"
  printf 'PW_B64=%q\n' "$FDE_PASSPHRASE_B64"
  cat <<'REMOTE'
set -euo pipefail
umask 077
TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
PW=$(printf '%s' "$PW_B64" | base64 -d)
unset PW_B64
PW_ESC=${PW//\'/\'\\\'\'}

IP="${IP_CIDR%%/*}"
PREFIX="${IP_CIDR##*/}"
case "$PREFIX" in
  24) NM="255.255.255.0" ;;
  16) NM="255.255.0.0" ;;
  *)  echo "unsupported prefix /$PREFIX (extend host-build-oemdrv.sh)" >&2; exit 1 ;;
esac
GW_LINE=""
if [[ -n "$GATEWAY" ]]; then
  GW_LINE="network --bootproto=static --device=link --activate --ip=${IP} --netmask=${NM} --gateway=${GATEWAY} --nameserver=${DNS} --hostname=${VM_NAME}"
else
  GW_LINE="network --bootproto=dhcp --device=link --activate --hostname=${VM_NAME}"
fi

cat > "$TMPD/ks.cfg" <<EOF
# OL9 kickstart — LUKS install with TPM enrollment (ADR-005 install-time model)
# The boot ISO is kernel-only; the full DVD carries the package repo (cdrom).
# fde-passphrase: ${PW_ESC}
lang en_US.UTF-8
keyboard us
timezone UTC
cdrom
${GW_LINE}
rootpw --lock
clearpart --all --initlabel
part /boot/efi --fstype=efi --size=512 --fsoptions="umask=0077,shortname=winnt"
part /boot --fstype=xfs --size=1024
part pv.01 --size=1 --grow --encrypted --passphrase='${PW_ESC}' --luks-version=luks2
volgroup vg_main pv.01
logvol / --vgname=vg_main --name=lv_root --fstype=xfs --size=4096 --grow
%packages
@^minimal-environment
cloud-init
qemu-guest-agent
rsync
cryptsetup
tpm2-tss
tpm2-tools
%end
%post --nochroot
# TPM2 enrollment: explicitly empty PCR list (vTPM-possession binding; see ADR-005).
# NOTE: --unlock-key-file is resolved INSIDE the chroot — the keyfile must be
# copied to the installed system's /tmp first (observed live: the prompt for a
# passphrase at first boot = the enrollment had failed on the missing path).
PW=\$(sed -n 's/^# fde-passphrase: //p' /run/install/ks.cfg)
printf '%s' "\$PW" > /tmp/fde-pw; chmod 600 /tmp/fde-pw; unset PW
cp /tmp/fde-pw /mnt/sysroot/tmp/fde-pw && chmod 600 /mnt/sysroot/tmp/fde-pw
LUKS=\$(blkid -t TYPE=crypto_LUKS -o device | head -1)
ok=0
if chroot /mnt/sysroot systemd-cryptenroll --unlock-key-file=/tmp/fde-pw --tpm2-device=auto --tpm2-pcrs= "\$LUKS"; then
  ok=1
fi
rm -f /tmp/fde-pw /mnt/sysroot/tmp/fde-pw
if [ "\$ok" = 1 ]; then
  # initramfs: ensure the crypt + tpm2-tss stack is present (the stock
  # anaconda dracut does not pull it in reliably), tag the crypttab, and add
  # the TPM2 token attempt to the current BLS entries + future kernel installs
  printf 'add_dracutmodules+=" crypt tpm2-tss "\n' > /mnt/sysroot/etc/dracut.conf.d/90-fde.conf
  sed -i 's|^\(luks-[^[:space:]]*[[:space:]]\+UUID=[^[:space:]]*\)[[:space:]]\+none|\1 none tpm2-device=auto|' /mnt/sysroot/etc/crypttab
  grep -q rd.luks.options /mnt/sysroot/etc/kernel/cmdline 2>/dev/null || echo "rd.luks.options=tpm2-device=auto" >> /mnt/sysroot/etc/kernel/cmdline
  if [ -f /mnt/sysroot/etc/default/grub ] && ! grep -q rd.luks.options /mnt/sysroot/etc/default/grub; then
    sed -i 's|^GRUB_CMDLINE_LINUX="\(.*\)"|GRUB_CMDLINE_LINUX="\1 rd.luks.options=tpm2-device=auto"|' /mnt/sysroot/etc/default/grub
  fi
  for f in /mnt/sysroot/boot/loader/entries/*.conf; do
    [ -f "\$f" ] && ! grep -q rd.luks.options "\$f" && sed -i 's|^options |options rd.luks.options=tpm2-device=auto |' "\$f"
  done
  chroot /mnt/sysroot dracut -f --regenerate-all
  chroot /mnt/sysroot grub2-mkconfig -o /boot/grub2/grub.cfg >/dev/null 2>&1 || true
  echo "fde: TPM2 token enrolled on \$LUKS; initramfs rebuilt"
else
  echo "fde: TPM2 enrollment FAILED" | tee /mnt/sysroot/root/FDE-ENROLL-FAILED
fi
%end
reboot --eject
EOF
unset PW

OUT="/var/lib/vz/template/iso/${ISO_NAME}"
genisoimage -quiet -V OEMDRV -volset OEMDRV -J -R -o "$OUT" "$TMPD/ks.cfg" 2>/dev/null \
  || genisoimage -quiet -V OEMDRV -J -R -o "$OUT" "$TMPD"
chmod 644 "$OUT"
echo "host-build-oemdrv: ${ISO_NAME} built ($(wc -c < "$OUT") bytes, volume OEMDRV)"
REMOTE
} > "$WORK/remote.sh"
chmod 600 "$WORK/remote.sh"

# Retry: the temporary bastion key may only be authorized seconds before this
# step runs (observed first-live ambiguity), and ssh gives no cheap pre-check.
ok=0
for attempt in 1 2 3 4 5 6; do
  if ssh "${SSH_OPTS[@]}" "$PROXMOX_USER@$PROXMOX_HOST" 'bash -s' < "$WORK/remote.sh"; then
    ok=1
    break
  fi
  echo "host-build-oemdrv: attempt $attempt/6 failed, waiting 20s (bastion key authorization race?)"
  sleep 20
done
[[ "$ok" == "1" ]] || { echo "host-build-oemdrv: giving up" >&2; exit 1; }
