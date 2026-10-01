#!/bin/bash
# verify.sh — post-reboot assertions for the FDE conversion (ADR-005).
# Runs INSIDE the guest as root; exits non-zero on any failed check.
set -euo pipefail

ok=true

ROOT_SRC=$(findmnt -n -o SOURCE /)
if [[ "$ROOT_SRC" == "/dev/mapper/fde-root" ]]; then
  echo "[fde-verify] OK: root is on the FDE mapper ($ROOT_SRC)"
else
  echo "[fde-verify] FAIL: root is not on /dev/mapper/fde-root ($ROOT_SRC)"
  ok=false
fi

if cryptsetup status fde-root 2>/dev/null | grep -q "is active"; then
  echo "[fde-verify] OK: fde-root mapper is active"
else
  echo "[fde-verify] FAIL: fde-root mapper is not active"
  ok=false
fi

LUKS_UUID=$(awk '$1=="fde-root"{gsub("UUID=","",$2); print $2}' /etc/crypttab || true)
if [[ -n "$LUKS_UUID" && -e "/dev/disk/by-uuid/$LUKS_UUID" ]]; then
  LUKS_DEV=$(readlink -f "/dev/disk/by-uuid/$LUKS_UUID")
  if cryptsetup luksDump "$LUKS_DEV" | grep -qi "systemd-tpm2"; then
    echo "[fde-verify] OK: systemd-tpm2 token present on $LUKS_DEV"
  else
    echo "[fde-verify] FAIL: no systemd-tpm2 token on $LUKS_DEV"
    ok=false
  fi
else
  echo "[fde-verify] FAIL: could not resolve fde-root crypttab UUID ($LUKS_UUID)"
  ok=false
fi

if [[ -e /dev/tpmrm0 || -e /dev/tpm0 ]]; then
  echo "[fde-verify] OK: TPM device present"
else
  echo "[fde-verify] FAIL: no TPM device"
  ok=false
fi

$ok && { echo "[fde-verify] all checks passed"; exit 0; }
echo "[fde-verify] FAILED"
exit 1
