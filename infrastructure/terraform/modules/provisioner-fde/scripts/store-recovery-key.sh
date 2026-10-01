#!/bin/bash
set -euo pipefail

# store-recovery-key.sh — persist an FDE VM's recovery passphrase into
# OpenBao (orchestrator/infra/fde/<vm-name>) after a successful conversion.
#
# Runs where terraform runs (the orchestrator). Auth follows the
# post-deploy.sh pattern: the root token is read ON the OpenBao VM over SSH
# (never leaves the host, never hits argv) and the write is a local curl
# with the token sent via a header FILE (per the vault transport rules).
#
# Only the key's sha256 + length are printed — never the value.
FDE_VM_NAME="${FDE_VM_NAME:?FDE_VM_NAME is required}"
FDE_RECOVERY_KEY_B64="${FDE_RECOVERY_KEY_B64:?FDE_RECOVERY_KEY_B64 is required}"
OPENBAO_ADDR="${OPENBAO_ADDR:?OPENBAO_ADDR is required (e.g. https://192.168.100.101:8200)}"
OPENBAO_TOKEN_SSH_TARGET="${OPENBAO_TOKEN_SSH_TARGET:?OPENBAO_TOKEN_SSH_TARGET is required (e.g. deploy@192.168.100.101)}"
SSH_PRIVATE_KEY_PATH="${SSH_PRIVATE_KEY_PATH:?SSH_PRIVATE_KEY_PATH is required}"
SSH_JUMP_HOST="${SSH_JUMP_HOST:-}"
SSH_BASTION_USER="${SSH_BASTION_USER:-root}"
SSH_BASTION_KEY_PATH="${SSH_BASTION_KEY_PATH:-$SSH_PRIVATE_KEY_PATH}"

if [[ ! "$FDE_VM_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
  echo "Invalid FDE_VM_NAME: $FDE_VM_NAME" >&2
  exit 1
fi
if [[ ${#FDE_RECOVERY_KEY_B64} -lt 43 ]]; then
  echo "FDE_RECOVERY_KEY_B64 looks too short (base64 length ${#FDE_RECOVERY_KEY_B64})" >&2
  exit 1
fi
if [[ ! "$OPENBAO_TOKEN_SSH_TARGET" =~ ^[a-z_][a-z0-9_-]*@[a-zA-Z0-9_.-]+$ ]]; then
  echo "Invalid OPENBAO_TOKEN_SSH_TARGET: $OPENBAO_TOKEN_SSH_TARGET" >&2
  exit 1
fi

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10
  -o BatchMode=yes
  -o IdentitiesOnly=yes
  -i "$SSH_PRIVATE_KEY_PATH"
)
if [[ -n "$SSH_JUMP_HOST" ]]; then
  SSH_OPTS+=(-o "ProxyCommand=ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -i $SSH_BASTION_KEY_PATH -W %h:%p $SSH_BASTION_USER@$SSH_JUMP_HOST")
fi

# Root token read on the OpenBao VM only; captured into a variable (not argv,
# not stdout). The init-output.json path matches post-deploy.sh.
ROOT_TOKEN=$(ssh "${SSH_OPTS[@]}" "$OPENBAO_TOKEN_SSH_TARGET" \
  'jq -r .root_token /home/deploy/.openbao/init-output.json' 2>/dev/null)
[[ -n "$ROOT_TOKEN" && "$ROOT_TOKEN" != "null" ]] || { echo "Could not read OpenBao root token" >&2; exit 1; }

KEY=$(printf '%s' "$FDE_RECOVERY_KEY_B64" | base64 -d)
unset FDE_RECOVERY_KEY_B64

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"
printf 'X-Vault-Token: %s' "$ROOT_TOKEN" > "$WORK/hdr"
unset ROOT_TOKEN
python3 - "$KEY" > "$WORK/body" <<'PY'
import json, sys
print(json.dumps({"data": {"value": sys.argv[1]}}))
PY
unset KEY

# KV v2 write; the path is per-VM so a write never clobbers other keys.
# Retry with backoff: on freshly converted VMs the vault service itself may
# still be starting when this runs (observed on the OpenBao VM: connection
# refused right after its first encrypted boot). The key is valid from
# enrollment onward, so a delayed store is harmless.
stored=0
for attempt in $(seq 1 40); do
  if curl -fsSk --connect-timeout 10 --max-time 30 -X POST -H @"$WORK/hdr" -H "Content-Type: application/json" \
    -d @"$WORK/body" \
    "$OPENBAO_ADDR/v1/secret/data/orchestrator/infra/fde/$FDE_VM_NAME" >/dev/null 2>&1; then
    stored=1
    break
  fi
  echo "store-recovery-key: OpenBao not ready (attempt $attempt/40), waiting 15s..."
  sleep 15
done
[[ "$stored" == "1" ]] || { echo "store-recovery-key: OpenBao did not become ready in time" >&2; exit 1; }

# verify with a masked read (length check only)
LEN=$(curl -fsSk --connect-timeout 10 --max-time 30 -H @"$WORK/hdr" \
  "$OPENBAO_ADDR/v1/secret/data/orchestrator/infra/fde/$FDE_VM_NAME" \
  | python3 -c "import sys,json; print(len(json.load(sys.stdin)['data']['data']['value']))")
echo "store-recovery-key: orchestrator/infra/fde/$FDE_VM_NAME stored (length $LEN, verified)"
