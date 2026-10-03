#!/bin/bash
set -euo pipefail

# Wait for a VM to become reachable via SSH.
# Inputs are passed through environment variables so that no user-controlled
# values are interpolated into shell command strings.

SSH_USER="${SSH_USER:?SSH_USER is required}"
VM_IP="${VM_IP:?VM_IP is required}"
SSH_PRIVATE_KEY_PATH="${SSH_PRIVATE_KEY_PATH:?SSH_PRIVATE_KEY_PATH is required}"
SSH_JUMP_HOST="${SSH_JUMP_HOST:-}"
SSH_BASTION_USER="${SSH_BASTION_USER:-root}"
SSH_BASTION_KEY_PATH="${SSH_BASTION_KEY_PATH:-$SSH_PRIVATE_KEY_PATH}"
SSH_WAIT_ATTEMPTS="${SSH_WAIT_ATTEMPTS:-60}"
[[ "$SSH_WAIT_ATTEMPTS" =~ ^[0-9]+$ ]] || { echo "Invalid SSH_WAIT_ATTEMPTS" >&2; exit 1; }

# Validate inputs before use. The IP regex is semantic (0-255 octets),
# not just shape: a malformed IP would otherwise send ssh into its
# 60-attempt retry loop and stall the terraform apply for ~10 minutes.
if [[ ! "$VM_IP" =~ ^(([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])\.){3}([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])$ ]]; then
  echo "Invalid VM_IP: $VM_IP" >&2
  exit 1
fi
if [[ ! "$SSH_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "Invalid SSH_USER: $SSH_USER" >&2
  exit 1
fi
if [[ -n "$SSH_JUMP_HOST" && ! "$SSH_JUMP_HOST" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "Invalid SSH_JUMP_HOST: $SSH_JUMP_HOST" >&2
  exit 1
fi
if [[ ! "$SSH_BASTION_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "Invalid SSH_BASTION_USER: $SSH_BASTION_USER" >&2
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

for i in $(seq 1 "$SSH_WAIT_ATTEMPTS"); do
  if ssh "${SSH_OPTS[@]}" "$SSH_USER@$VM_IP" 'echo ready' 2>/dev/null; then
    echo "VM is ready!"
    exit 0
  fi
  if [[ $i -ge 55 ]]; then
    echo "Attempt $i/60 - showing SSH errors:"
    ssh "${SSH_OPTS[@]}" "$SSH_USER@$VM_IP" 'echo ready' 2>&1 || true
  else
    echo "Attempt $i/60 - VM not ready yet, waiting..."
  fi
  sleep 10
done

echo "Timeout waiting for VM"
exit 1
