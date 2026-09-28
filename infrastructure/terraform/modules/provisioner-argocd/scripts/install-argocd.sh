#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

# Ensure k3s/kubectl binaries are found in non-interactive remote-exec shells
export PATH="/usr/local/bin:${PATH}"

ARGOCD_ADMIN_PASSWORD_B64="${ARGOCD_ADMIN_PASSWORD_B64:-}"

if [[ -z "$ARGOCD_ADMIN_PASSWORD_B64" ]]; then
  echo "ERROR: ARGOCD_ADMIN_PASSWORD is required" >&2
  exit 1
fi

ARGOCD_ADMIN_PASSWORD=$(printf '%s' "$ARGOCD_ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode ARGOCD_ADMIN_PASSWORD" >&2
  exit 1
}

# Load required kernel modules for k3s networking
K3S_MODULES="br_netfilter overlay iptable_filter iptable_nat ip_tables xt_multiport xt_comment xt_conntrack xt_addrtype xt_mark xt_tcpudp ipt_REJECT ip_vs ip_vs_rr ip_vs_wrr ip_vs_sh nf_conntrack nf_conntrack_netlink nf_nat"
for mod in ${K3S_MODULES}; do
  sudo modprobe "${mod}" 2>/dev/null || true
done
sudo tee /etc/modules-load.d/k3s.conf >/dev/null <<EOF
br_netfilter
overlay
iptable_filter
iptable_nat
ip_tables
xt_multiport
xt_comment
xt_conntrack
xt_addrtype
xt_mark
xt_tcpudp
ipt_REJECT
ip_vs
ip_vs_rr
ip_vs_wrr
ip_vs_sh
nf_conntrack
nf_conntrack_netlink
nf_nat
EOF

# Oracle Linux 9 UEK does not ship several iptables matches that k3s kube-proxy
# requires (e.g. nfacct). Install the Red Hat Compatible Kernel and reboot once
# if the multiport match is not available.
if ! sudo modprobe xt_multiport 2>/dev/null; then
  echo "RHCK kernel required for k3s iptables mode; installing and rebooting..."
  sudo dnf install -y kernel
  sudo grubby --set-default "/boot/vmlinuz-$(rpm -q kernel --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')"
  sudo grub2-mkconfig -o /boot/grub2/grub.cfg
  echo "Rebooting to activate RHCK kernel. Re-run terraform apply after the VM is back."
  sudo reboot
  exit 0
fi

# Install k3s if not present — checksum-verified binary from the GitHub
# release assets. F-P4-002: the previous `curl get.k3s.io | sh` piped an
# unverified installer script to a root shell; the version pin alone does
# not protect the script's integrity.
K3S_VERSION="v1.36.3+k3s1"
if [[ ! -x /usr/local/bin/k3s ]]; then
  echo "Installing k3s ${K3S_VERSION} (sha256-verified)..."
  TMP_DIR="$(mktemp -d)"
  curl -fsSL "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}/k3s" -o "$TMP_DIR/k3s"
  curl -fsSL "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}/sha256sum-amd64.txt" -o "$TMP_DIR/sha256sums"
  (cd "$TMP_DIR" && awk '$2 == "k3s"' sha256sums | sha256sum -c -)
  sudo install -m 0755 "$TMP_DIR/k3s" /usr/local/bin/k3s
  rm -rf "$TMP_DIR"

  sudo tee /etc/systemd/system/k3s.service >/dev/null <<'UNIT'
[Unit]
Description=Lightweight Kubernetes (k3s)
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
Environment="K3S_KUBECONFIG_MODE=644"
ExecStart=/usr/local/bin/k3s server --disable traefik --disable-network-policy
KillMode=process
Delegate=yes
Restart=always
RestartSec=5
LimitNOFILE=1048576
LimitNPROC=infinity
LimitCORE=infinity

[Install]
WantedBy=multi-user.target
UNIT
  sudo ln -sf /usr/local/bin/k3s /usr/local/bin/kubectl
  sudo systemctl daemon-reload
  sudo systemctl enable --now k3s
fi

# Ensure the kubeconfig is readable by the deploy user after restarts
sudo chmod 644 /etc/rancher/k3s/k3s.yaml 2>/dev/null || true

# Wait for k3s
mkdir -p /root/.kube 2>/dev/null || true
ln -sf /etc/rancher/k3s/k3s.yaml /root/.kube/config 2>/dev/null || true
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

for i in {1..60}; do
  if kubectl get nodes >/dev/null 2>&1; then
    echo "k3s is ready"
    break
  fi
  sleep 5
  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: k3s did not become ready" >&2
    exit 1
  fi
done

# Install ArgoCD
ARGOCD_VERSION="v3.5.1"
if ! kubectl get namespace argocd >/dev/null 2>&1; then
  echo "Installing ArgoCD ${ARGOCD_VERSION}..."
  kubectl create namespace argocd
  # Server-side apply avoids "metadata.annotations: Too long" errors on CRDs
  kubectl apply --server-side --force-conflicts -n argocd -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
fi

# Patch ArgoCD server to NodePort
kubectl patch svc argocd-server -n argocd -p '{"spec": {"type": "NodePort", "ports": [{"name": "http", "port": 80, "targetPort": 8080, "nodePort": 30080}, {"name": "https", "port": 443, "targetPort": 8080, "nodePort": 30443}]}}' || true

# Wait for all ArgoCD core pods to be Ready
for i in {1..120}; do
  pod_status=$(kubectl get pods -n argocd --no-headers 2>/dev/null || true)
  if [[ -n "$pod_status" ]]; then
    not_ready=$(echo "$pod_status" | awk '{print $2}' | { grep -vE '^([0-9]+)/\1$' || true; } | wc -l)
    if [[ "$not_ready" -eq 0 ]]; then
      echo "ArgoCD core pods are ready"
      break
    fi
  fi
  sleep 5
  if [[ "$i" -eq 120 ]]; then
    echo "ERROR: ArgoCD did not become ready" >&2
    kubectl get pods -n argocd >&2 || true
    exit 1
  fi
done

# Update admin password (ArgoCD v3 stores it in argocd-secret as a bcrypt hash)
if ! python3 -c "import bcrypt" 2>/dev/null; then
  sudo dnf install -y python3-pip
  python3 -m pip install --user bcrypt
fi
ADMIN_PASSWORD_BCRYPT=$(python3 -c "import bcrypt; print(bcrypt.hashpw(b'${ARGOCD_ADMIN_PASSWORD}', bcrypt.gensalt(rounds=10)).decode())")
ADMIN_PASSWORD_MTIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
kubectl patch secret argocd-secret -n argocd -p "{\"stringData\":{\"admin.password\":\"${ADMIN_PASSWORD_BCRYPT}\",\"admin.passwordMtime\":\"${ADMIN_PASSWORD_MTIME}\"}}" || true

# Allow insecure mode for NodePort HTTP
kubectl patch configmap argocd-cmd-params-cm -n argocd -p '{"data": {"server.insecure": "true"}}' || true
kubectl rollout restart deployment argocd-server -n argocd || true

# Wait for the rollout to complete before returning
kubectl rollout status deployment argocd-server -n argocd --timeout=300s || true

# Falco — runtime threat detection as the first ArgoCD-managed Application.
# Chart version is pinned inside the manifest (F-P4-001); modern-bpf driver
# needs no kernel-module download. Applying here (not via Helm directly)
# keeps the cluster self-healing through ArgoCD.
kubectl apply --server-side --force-conflicts -f /opt/install/manifests/falco-application.yaml

echo "ArgoCD installation complete"
echo "  HTTP NodePort:  http://<vm-ip>:30080"
echo "  HTTPS NodePort: https://<vm-ip>:30443"
