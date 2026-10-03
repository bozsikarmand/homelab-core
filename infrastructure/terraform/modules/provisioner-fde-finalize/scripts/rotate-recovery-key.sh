#!/bin/bash
set -euo pipefail

# rotate-recovery-key.sh — replace the LUKS recovery passphrase of an
# already-converted FDE VM. Runs ON the VM as root (SSH/noVNC console).
#
# The new key is printed base64-encoded ONCE on stdout (the operator stores
# it in OpenBao/BWS immediately) together with its sha256; nothing else
# echoes key material. Keys live only in mktemp files (600, trap-cleaned)
# and are piped to cryptsetup — never on a command line.
#
# Env contract:
#   FDE_LUKS_DEVICE    LUKS partition (default /dev/vdb3)
#   FDE_OLD_KEY_B64    current recovery passphrase (base64)
#   FDE_NEW_KEY_B64    optional replacement; generated when unset
#   FDE_PRINT_NEW_KEY  "false" suppresses the new-key print (default true)
FDE_LUKS_DEVICE="${FDE_LUKS_DEVICE:-/dev/vdb3}"
FDE_OLD_KEY_B64="${FDE_OLD_KEY_B64:?FDE_OLD_KEY_B64 is required}"
FDE_NEW_KEY_B64="${FDE_NEW_KEY_B64:-}"
FDE_PRINT_NEW_KEY="${FDE_PRINT_NEW_KEY:-true}"

[[ -b "$FDE_LUKS_DEVICE" ]] || { echo "rotate: $FDE_LUKS_DEVICE not found" >&2; exit 1; }
[[ ${#FDE_OLD_KEY_B64} -ge 43 ]] || { echo "rotate: FDE_OLD_KEY_B64 too short" >&2; exit 1; }

if [[ -z "$FDE_NEW_KEY_B64" ]]; then
  FDE_NEW_KEY_B64=$(openssl rand -base64 33 | tr -d '\n')
fi
[[ ${#FDE_NEW_KEY_B64} -ge 43 ]] || { echo "rotate: FDE_NEW_KEY_B64 too short" >&2; exit 1; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"
OLDK="$WORK/old.key"; NEWK="$WORK/new.key"
printf '%s' "$FDE_OLD_KEY_B64" | base64 -d > "$OLDK"
printf '%s' "$FDE_NEW_KEY_B64" | base64 -d > "$NEWK"
chmod 600 "$OLDK" "$NEWK"
unset FDE_OLD_KEY_B64

# sanity: the old key must actually unlock the device before we touch anything
cryptsetup open --test-passphrase --key-file "$OLDK" "$FDE_LUKS_DEVICE" \
  || { echo "rotate: FDE_OLD_KEY_B64 does not unlock $FDE_LUKS_DEVICE — refusing" >&2; exit 1; }

# add the new key first; only remove the old one after it is in place
cryptsetup luksAddKey "$FDE_LUKS_DEVICE" "$NEWK" --key-file "$OLDK"
cryptsetup luksRemoveKey "$FDE_LUKS_DEVICE" "$OLDK"

NEWSHA=$(sha256sum "$NEWK" | awk '{print $1}')
NEWLEN=$(wc -c < "$NEWK")
echo "rotate: recovery key replaced on $FDE_LUKS_DEVICE (new length $NEWLEN, sha256 $NEWSHA)"
if [[ "$FDE_PRINT_NEW_KEY" == "true" ]]; then
  echo "rotate: store this value in OpenBao (orchestrator/infra/fde/<vm>) and BWS now:"
  cat "$NEWK"; echo
fi
