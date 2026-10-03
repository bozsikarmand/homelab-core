#!/bin/bash
# verify.sh — post-install assertions for a kickstart-installed FDE VM.
# Runs INSIDE the guest as root. The LUKS layout is Anaconda-generated:
# mapper name luks-<uuid> (rd.luks.uuid on the cmdline, standard RHEL path).
set -euo pipefail

ok=true

# 1. root must be on a /dev/mapper device
ROOT_SRC=$(findmnt -n -o SOURCE /)
case "$ROOT_SRC" in
  /dev/mapper/*) echo "[fde-verify] OK: root is on an encrypted mapper ($ROOT_SRC)" ;;
  *) echo "[fde-verify] FAIL: root is not on /dev/mapper ($ROOT_SRC)"; ok=false ;;
esac

# 2. crypttab must carry the LUKS root
if grep -qE '^luks-[^[:space:]]+[[:space:]]+UUID=' /etc/crypttab 2>/dev/null; then
  echo "[fde-verify] OK: crypttab has a luks- UUID entry"
else
  echo "[fde-verify] FAIL: no luks- UUID entry in /etc/crypttab"
  ok=false
fi

# 3. the TPM2 token must be enrolled on the root's LUKS device
LUKS_UUID=$(awk '/^luks-/{gsub("UUID=","",$2); print $2}' /etc/crypttab | head -1)
if [[ -n "$LUKS_UUID" && -e "/dev/disk/by-uuid/$LUKS_UUID" ]]; then
  LUKS_DEV=$(readlink -f "/dev/disk/by-uuid/$LUKS_UUID")
  if cryptsetup luksDump "$LUKS_DEV" | grep -qi "systemd-tpm2"; then
    echo "[fde-verify] OK: systemd-tpm2 token present on $LUKS_DEV"
  else
    echo "[fde-verify] FAIL: no systemd-tpm2 token on $LUKS_DEV"
    ok=false
  fi
else
  echo "[fde-verify] FAIL: could not resolve crypttab LUKS UUID ($LUKS_UUID)"
  ok=false
fi

# 4. the install-time enrollment must not have failed
if [[ -e /root/FDE-ENROLL-FAILED ]]; then
  echo "[fde-verify] FAIL: /root/FDE-ENROLL-FAILED exists (TPM enrollment failed at install)"
  ok=false
else
  echo "[fde-verify] OK: no enrollment-failure marker"
fi

# 5. scrub the kickstart passphrase comment from the anaconda copy, if present
if [[ -f /root/anaconda-ks.cfg ]] && grep -q '^# fde-passphrase:' /root/anaconda-ks.cfg; then
  sed -i '/^# fde-passphrase:/d' /root/anaconda-ks.cfg
  echo "[fde-verify] OK: scrubbed passphrase comment from /root/anaconda-ks.cfg"
fi

# 6. TPM device present
if [[ -e /dev/tpmrm0 || -e /dev/tpm0 ]]; then
  echo "[fde-verify] OK: TPM device present"
else
  echo "[fde-verify] FAIL: no TPM device"
  ok=false
fi

$ok && { echo "[fde-verify] all checks passed"; exit 0; }
echo "[fde-verify] FAILED"
exit 1
