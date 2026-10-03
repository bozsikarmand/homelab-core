#!/bin/bash
# convert.sh — convert a running OL9 VM to a TPM-bound LUKS root (ADR-005).
#
# Runs INSIDE the guest as root, driven by provisioner-fde. All inputs come
# from the environment (sourced from a 0600 env file); the recovery key is
# piped via stdin to cryptsetup and never appears on a command line.
#
# Layout written to the FDE disk:
#   part1  ESP (vfat, 512M)   — GRUB, unencrypted (GRUB cannot do TPM unlock)
#   part2  /boot (xfs, 1G)    — kernels + initramfs, unencrypted
#   part3  LUKS2              — XFS root, unlocked in the initramfs via the
#                               vTPM (systemd-tpm2 token) or recovery key
set -euo pipefail

log()  { echo "[fde-convert] $*"; }
fail() { echo "[fde-convert] ERROR: $*" >&2; exit 1; }

TARGET_DISK="${FDE_TARGET_DISK:?FDE_TARGET_DISK is required}"
ENV_FILE="${FDE_ENV_FILE:-/tmp/fde.env}"
ESP_SIZE_MB="${FDE_ESP_SIZE_MB:-512}"
BOOT_SIZE_MB="${FDE_BOOT_SIZE_MB:-1024}"
# IMPORTANT: no :- fallback here — an empty FDE_TPM2_PCRS must stay empty
# (no PCR binding is the default; see variables.tf and ADR-005)
PCR_LIST="${FDE_TPM2_PCRS-}"
MAP_NAME="fde-root"
MNT=/mnt/fde

[[ $EUID -eq 0 ]] || fail "must run as root"

# Idempotency: already running from OUR encrypted mapper — nothing to do.
# (The stock OL9 cloud image boots from an LVM mapper — vg_main/lv_root — so
# a generic /dev/mapper/ check would false-positive there.)
if [[ "$(findmnt -n -o SOURCE /)" == "/dev/mapper/$MAP_NAME" ]]; then
  log "root is already on $MAP_NAME — nothing to do"
  exit 0
fi

# --- preflight ----------------------------------------------------------------
[[ -e /dev/tpmrm0 || -e /dev/tpm0 ]] || fail "no TPM device — is the vTPM attached?"
[[ -b "$TARGET_DISK" ]] || fail "target disk $TARGET_DISK not found"
if lsblk -nr "$TARGET_DISK" | awk '$6=="part"{found=1} END{exit !found}'; then
  fail "$TARGET_DISK already has partitions — refusing to overwrite"
fi
[[ -r "$ENV_FILE" ]] || fail "env file $ENV_FILE missing"

# clean up stale state from an aborted previous run so a retry starts fresh
umount -R "$MNT" >/dev/null 2>&1 || true
cryptsetup close "$MAP_NAME" >/dev/null 2>&1 || true

SRC_ROOT_SRC=$(findmnt -n -o SOURCE /)
SRC_BOOT_MNT=$(findmnt -n -o TARGET /boot)
SRC_EFI_MNT=$(findmnt -n -o TARGET /boot/efi)
[[ -n "$SRC_ROOT_SRC" && -n "$SRC_BOOT_MNT" && -n "$SRC_EFI_MNT" ]] \
  || fail "unexpected source layout: root=$SRC_ROOT_SRC boot=$SRC_BOOT_MNT efi=$SRC_EFI_MNT"
log "source layout: root=$SRC_ROOT_SRC boot=$SRC_BOOT_MNT efi=$SRC_EFI_MNT"

# --- packages -----------------------------------------------------------------
if ! rpm -q cryptsetup gdisk dosfstools rsync tpm2-tss grub2-efi-x64-modules >/dev/null 2>&1; then
  log "installing cryptsetup/gdisk/dosfstools/rsync/tpm2-tss/grub2-efi-x64-modules"
  dnf install -y -q cryptsetup gdisk dosfstools rsync tpm2-tss tpm2-tools grub2-efi-x64-modules
fi

# --- partition the FDE disk ----------------------------------------------------
log "partitioning $TARGET_DISK"
sgdisk --zap-all "$TARGET_DISK" >/dev/null 2>&1 || true
sgdisk -n1:1M:+${ESP_SIZE_MB}M -t1:EF00 "$TARGET_DISK" >/dev/null
sgdisk -n2:0:+${BOOT_SIZE_MB}M -t2:8300 "$TARGET_DISK" >/dev/null
sgdisk -n3:0:0      -t3:8300 "$TARGET_DISK" >/dev/null
partprobe "$TARGET_DISK" >/dev/null 2>&1 || true
sleep 2

ESP_DEV="${TARGET_DISK}1"
BOOT_DEV="${TARGET_DISK}2"
LUKS_DEV="${TARGET_DISK}3"
[[ -b "$LUKS_DEV" ]] || fail "partitioning produced no $LUKS_DEV"

mkfs.vfat -F32 -n FDE_EFI "$ESP_DEV" >/dev/null
mkfs.xfs -f -L fde-boot "$BOOT_DEV" >/dev/null

# --- LUKS (key via stdin, never argv) ------------------------------------------
log "creating LUKS2 container on $LUKS_DEV"
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
RECOVERY_KEY_B64="${FDE_RECOVERY_KEY_B64:?FDE_RECOVERY_KEY_B64 missing in env file}"
[[ ${#RECOVERY_KEY_B64} -ge 43 ]] || fail "recovery key looks too short (base64 length ${#RECOVERY_KEY_B64})"

printf '%s' "$RECOVERY_KEY_B64" | base64 -d | cryptsetup luksFormat --type luks2 --key-file - "$LUKS_DEV"
printf '%s' "$RECOVERY_KEY_B64" | base64 -d | cryptsetup open --key-file - "$LUKS_DEV" "$MAP_NAME"
unset FDE_RECOVERY_KEY_B64 RECOVERY_KEY_B64

LUKS_UUID=$(cryptsetup luksUUID "$LUKS_DEV")
[[ -n "$LUKS_UUID" ]] || fail "could not read LUKS UUID"
log "LUKS UUID: $LUKS_UUID"

ROOT_DEV=/dev/mapper/$MAP_NAME
mkfs.xfs -f -L fde-root "$ROOT_DEV" >/dev/null

# --- copy rootfs ----------------------------------------------------------------
log "copying root filesystem (rsync, this can take a while)"
# Live services churn files during the copy (observed on the orchestrator VM:
# rootless podman overlay tmp files vanished mid-rsync, exit 24). Run TWO
# passes — the second re-syncs what changed — and accept exit 24 (vanished
# files are by definition gone on the source too); every other rsync error
# stays fatal.
rsync_pass() {
  rsync -aAXH -x --exclude=/mnt/fde --exclude=/tmp/fde.env / "$MNT/" || {
    local rc=$?
    [[ $rc -eq 24 ]] || return "$rc"
  }
}
rsync_pass || fail "root rsync failed"
rsync_pass || fail "root rsync second pass failed"

log "copying /boot and ESP"
mkdir -p "$MNT/boot"
mount "$BOOT_DEV" "$MNT/boot"
# the ESP dir must be created ON the new /boot filesystem, after it is
# mounted (creating it earlier hides it under the mount)
mkdir -p "$MNT/boot/efi"
mount "$ESP_DEV" "$MNT/boot/efi"
rsync -aAXH -x "$SRC_BOOT_MNT"/ "$MNT/boot/"
# vfat has no user xattrs — copy the ESP without -X
rsync -aH -x "$SRC_EFI_MNT"/ "$MNT/boot/efi/"

# --- fstab ----------------------------------------------------------------------
NEW_ROOT_UUID=$(blkid -s UUID -o value "$ROOT_DEV")
NEW_BOOT_UUID=$(blkid -s UUID -o value "$BOOT_DEV")
NEW_EFI_UUID=$(blkid -s UUID -o value "$ESP_DEV")
# the stock OL9 image carries swap on the old VG — drop it too (the FDE layout
# has no swap; leaving the line would break boot after the old disk is wiped)
OLD_VG=$(lvs --noheadings -o vg_name "$SRC_ROOT_SRC" 2>/dev/null | tr -d ' ' || true)
FSTAB_TMP=$(mktemp)
grep -vE '[[:space:]]/[[:space:]]|[[:space:]]/boot[[:space:]]|[[:space:]]/boot/efi[[:space:]]' "$MNT/etc/fstab" > "$FSTAB_TMP" || true
if [[ -n "$OLD_VG" ]]; then
  grep -v "$OLD_VG" "$FSTAB_TMP" > "$FSTAB_TMP.2" || true
  mv "$FSTAB_TMP.2" "$FSTAB_TMP"
fi
{
  grep -v '^[[:space:]]*$' "$FSTAB_TMP" || true
  # Root entry MUST use the same device spec as the kernel cmdline
  # (root=/dev/mapper/fde-root): a UUID= entry generates a SECOND mount unit
  # for /sysroot during initrd-parse-etc's daemon-reload, the two units race,
  # and sysroot can be left unmounted ('Can't mount root filesystem') —
  # timing-dependent (observed: identical builds booting both ways).
  echo "$ROOT_DEV / xfs defaults 0 0"
  echo "UUID=$NEW_BOOT_UUID /boot xfs defaults 0 0"
  echo "UUID=$NEW_EFI_UUID /boot/efi vfat umask=0077,shortname=winnt 0 2"
} > "$MNT/etc/fstab.new"
rm -f "$FSTAB_TMP"
mv "$MNT/etc/fstab.new" "$MNT/etc/fstab"

# --- crypttab: token-based unlock (systemd-tpm2) in the initramfs ---------------
# tpm2-device=auto is required: systemd-cryptsetup only attempts the
# systemd-tpm2 token when explicitly told the TPM is available.
echo "$MAP_NAME UUID=$LUKS_UUID none tpm2-device=auto" > "$MNT/etc/crypttab"

# --- kernel cmdline --------------------------------------------------------------
CUR_CMDLINE=$(cat /proc/cmdline)
# strip old root=/resume=/rd.lvm.lv/BOOT_IMAGE args (they reference the old
# LVM layout and would make later boots wait for volumes that no longer exist
# after the wipe). Line-filtering is deliberate: a global sed with a
# "(^| )... ( |$)" pattern consumes the trailing space and silently misses
# every second occurrence.
NEW_OPTS=$(echo "$CUR_CMDLINE" | tr ' ' '\n' \
  | grep -vE '^(root=|resume=|rd\.lvm\.lv=|BOOT_IMAGE=)' | tr '\n' ' ' | sed 's/ $//')
# root= names the crypttab mapper; do NOT add rd.luks.uuid/rd.luks.options
# here: a second rd.luks-generated unit (named luks-<uuid>) races the
# crypttab unit (named fde-root) for the same device, wins, and leaves
# root=/dev/mapper/fde-root unsatisfied (measured: boot lands in dracut
# emergency with luks-<uuid> active but fde-root missing). The crypttab
# entry carries tpm2-device=auto, which is all the unlock needs.
NEW_OPTS="root=/dev/mapper/$MAP_NAME ro $NEW_OPTS"
echo "$NEW_OPTS" > "$MNT/etc/kernel/cmdline"

# keep GRUB_CMDLINE_LINUX consistent for any future grub2-mkconfig run
if [[ -f "$MNT/etc/default/grub" ]]; then
  sed -i -E "s|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"$(echo "$NEW_OPTS" | sed 's/"/\\"/g')\"|" "$MNT/etc/default/grub"
fi

# --- BLS entries -----------------------------------------------------------------
mkdir -p "$MNT/boot/loader/entries"
rm -f "$MNT/boot/loader/entries/"*.conf
shopt -s nullglob
entries=0
for k in "$MNT"/boot/vmlinuz-*; do
  kver=${k##*/vmlinuz-}
  [[ -f "$MNT/boot/initramfs-$kver.img" ]] || continue
  {
    printf 'title Oracle Linux 9 (FDE) %s\n' "$kver"
    printf 'version %s\n' "$kver"
    printf 'linux /vmlinuz-%s\n' "$kver"
    printf 'initrd /initramfs-%s.img\n' "$kver"
    printf 'options %s\n' "$NEW_OPTS"
  } > "$MNT/boot/loader/entries/$kver.conf"
  entries=$((entries + 1))
done
shopt -u nullglob
[[ $entries -gt 0 ]] || fail "no kernel/initramfs pairs found on /boot"

# --- initramfs with crypt + tpm2-tss + the crypttab ---------------------------
# install_items is REQUIRED: without /etc/crypttab in the initramfs no
# cryptsetup unit is generated at all (rd.luks.* is intentionally absent from
# the cmdline — it races the crypttab unit, see below), and the boot lands in
# dracut emergency with the root device never opened.
printf 'add_dracutmodules+=" crypt tpm2-tss "\nforce_drivers+=" tpm_crb tpm_tis "\ninstall_items+=" /etc/crypttab "\n' > "$MNT/etc/dracut.conf.d/90-fde.conf"

# Pre-pivot guard: the initrd-cleanup isolate can drop sysroot.mount from the
# switch-root transaction (observed intermittently with crypttab-based TPM
# unlock on OL9/systemd 252 — 'sysroot.mount: Deactivated successfully' right
# before dracut-mount, then 'Can't mount root filesystem'). The pre-pivot
# hook re-mounts /sysroot at the last moment, making the boot deterministic.
DRACUT_MOD="$MNT/usr/lib/dracut/modules.d/99fderoot"
mkdir -p "$DRACUT_MOD"
cat > "$DRACUT_MOD/module-setup.sh" <<'EOF'
#!/bin/bash
# FDE root guard: ensure /sysroot is mounted before the pivot. The mount
# stage covers the drop that coincides with dracut-mount starting (the boot
# never reaches pre-pivot in that case); pre-pivot covers drops during the
# final isolate.
install() {
    inst_hook mount 99 "$moddir/fde-sysroot.sh"
    inst_hook pre-pivot 99 "$moddir/fde-sysroot.sh"
}
EOF
cat > "$DRACUT_MOD/fde-sysroot.sh" <<'EOF'
#!/bin/sh
# If the initramfs unit graph dropped /sysroot before switch-root, re-mount
# it — the LUKS data is verified intact at this point (unlock + fsck ran).
if ! findmnt -n /sysroot >/dev/null 2>&1; then
    echo "fde-root: /sysroot not mounted before pivot, re-mounting"
    mount -o ro /dev/mapper/fde-root /sysroot
fi
EOF
chmod 755 "$DRACUT_MOD/module-setup.sh" "$DRACUT_MOD/fde-sysroot.sh"
mount --bind /dev  "$MNT/dev"
mount --bind /proc "$MNT/proc"
mount --bind /sys  "$MNT/sys"
log "regenerating initramfs (all kernels)"
chroot "$MNT" dracut -f --regenerate-all >/dev/null

# --- GRUB on the new ESP -----------------------------------------------------------
log "installing GRUB on the FDE disk ESP"
# OL9's grub2-install refuses EFI without --force ("does not support UEFI
# Secure Boot"); the fleet boots OVMF with Secure Boot disabled, so --force
# is the vendor-documented path here.
chroot "$MNT" grub2-install --force --target=x86_64-efi --efi-directory=/boot/efi \
  --bootloader-id=OL9-FDE --no-nvram >/dev/null
# RHEL-style stub that finds the real grub.cfg on /boot by UUID
cat > "$MNT/boot/efi/EFI/OL9-FDE/grub.cfg" <<EOF
search --no-floppy --fs-uuid --set=dev $NEW_BOOT_UUID
set prefix=(\$dev)/grub2
export prefix
configfile \$prefix/grub.cfg
EOF
# fallback path (removable-media loader): if the NVRAM entry is ever lost,
# OVMF falls back to \EFI\BOOT\BOOTX64.EFI — keep it pointing at our GRUB.
# No Secure Boot in this fleet, so GRUB directly (no shim) is correct.
cp "$MNT/boot/efi/EFI/OL9-FDE/grubx64.efi" "$MNT/boot/efi/EFI/BOOT/BOOTX64.EFI"
cp "$MNT/boot/efi/EFI/OL9-FDE/grub.cfg" "$MNT/boot/efi/EFI/BOOT/grub.cfg"
chroot "$MNT" grub2-mkconfig -o /boot/grub2/grub.cfg >/dev/null

# SELinux: force a relabel on first boot from the new root
touch "$MNT/.autorelabel"

# --- vTPM enrollment ---------------------------------------------------------------
# Non-interactive: cryptenroll would otherwise prompt for the current
# passphrase on /dev/tty and hang a remote-exec provisioner forever.
log "enrolling vTPM (PCRs: ${PCR_LIST:-none})"
# the env file still holds the recovery key (it is removed only after the
# whole conversion succeeds) — re-read it; the var was unset after luksOpen
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
KEYF=$(mktemp); chmod 600 "$KEYF"
printf '%s' "${FDE_RECOVERY_KEY_B64:?FDE_RECOVERY_KEY_B64 missing in env file}" | base64 -d > "$KEYF"
# --tpm2-pcrs must be passed EXPLICITLY: systemd-cryptenroll defaults to PCR 7
# when the flag is omitted, and PCR 7 is unstable on this stack (OVMF measures
# boot-entry state into it). An explicitly empty list = no PCR binding —
# the seal reduces to vTPM possession (see ADR-005).
systemd-cryptenroll --unlock-key-file="$KEYF" --tpm2-device=auto \
  --tpm2-pcrs="$PCR_LIST" "$LUKS_DEV"
rm -f "$KEYF"
unset FDE_RECOVERY_KEY_B64
systemd-cryptenroll "$LUKS_DEV" | grep -q "tpm2" \
  || fail "TPM token not visible after enrollment"

# --- NVRAM boot entry (from the running system; NVRAM lives on the EFI disk) -------
log "registering EFI boot entry for the FDE disk"
efibootmgr --create --disk "$TARGET_DISK" --part 1 --label "OL9-FDE" \
  --loader '\EFI\OL9-FDE\grubx64.efi' >/dev/null
NEW_HEX=$(efibootmgr | awk -F'[* ]' '/OL9-FDE/{print $1}' | grep -oE '[0-9A-F]{4}' | tail -1)
[[ -n "$NEW_HEX" ]] || fail "could not determine new Boot#### entry"
OLD_ORDER=$(efibootmgr | awk -F': ' '/^BootOrder:/{print $2}')
if [[ -n "$OLD_ORDER" ]]; then
  efibootmgr -o "$NEW_HEX,$OLD_ORDER" >/dev/null
else
  efibootmgr -o "$NEW_HEX" >/dev/null
fi

# --- unmount ------------------------------------------------------------------------
# Best-effort, recursive first: on some VMs the copy target can be detached
# before the epilogue runs (observed live: 'umount: /mnt/fde: not mounted',
# exit 32, after an otherwise fully successful conversion). A leftover mapper
# is harmless (the upcoming reboot clears it); a still-MOUNTED root is not.
if findmnt -n "$MNT" >/dev/null 2>&1; then
  umount -R "$MNT" >/dev/null 2>&1 || true
  umount "$MNT" >/dev/null 2>&1 || true
fi
if findmnt -n "$MNT" >/dev/null 2>&1; then
  fail "$MNT is still mounted after unmount attempts"
fi
cryptsetup close "$MAP_NAME" 2>/dev/null || true

# the keyslot is enrolled and the env file is no longer needed
rm -f "$ENV_FILE"

log "conversion complete — reboot to boot from the encrypted disk (rollback: pick the old entry in the OVMF Boot Manager)"
