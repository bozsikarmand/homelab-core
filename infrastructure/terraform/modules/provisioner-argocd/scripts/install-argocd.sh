#!/bin/bash
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  . "$ENV_FILE"
  set +a
fi

ARGOCD_ADMIN_PASSWORD_B64="${ARGOCD_ADMIN_PASSWORD_B64:-}"

if [[ -z "$ARGOCD_ADMIN_PASSWORD_B64" ]]; then
  echo "ERROR: ARGOCD_ADMIN_PASSWORD is required" >&2
  exit 1
fi

ARGOCD_ADMIN_PASSWORD=$(printf '%s' "$ARGOCD_ADMIN_PASSWORD_B64" | base64 -d 2>/dev/null) || {
  echo "ERROR: Failed to decode ARGOCD_ADMIN_PASSWORD" >&2
  exit 1
}

# Install k3s if not present
if [[ ! -x /usr/local/bin/k3s ]]; then
  echo "Installing k3s..."
  curl -fsSL https://get.k3s.io | INSTALL_K3S_EXEC="server --disable traefik --node-name argocd" sh -
fi

# Wait for k3s
mkdir -p /root/.kube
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
if ! kubectl get namespace argocd >/dev/null 2>&1; then
  echo "Installing ArgoCD..."
  kubectl create namespace argocd
  kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
fi

# Patch ArgoCD server to NodePort
kubectl patch svc argocd-server -n argocd -p '{"spec": {"type": "NodePort", "ports": [{"name": "http", "port": 80, "targetPort": 8080, "nodePort": 30080}, {"name": "https", "port": 443, "targetPort": 8080, "nodePort": 30443}]}}' || true

# Wait for ArgoCD
for i in {1..60}; do
  if kubectl get pods -n argocd -l app.kubernetes.io/name=argocd-server -o jsonpath='{.items[0].status.phase}' 2>/dev/null | grep -q Running; then
    echo "ArgoCD server is running"
    break
  fi
  sleep 5
  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: ArgoCD did not become ready" >&2
    exit 1
  fi
done

# Update admin password
kubectl patch secret argocd-initial-admin-secret -n argocd -p "{\"stringData\":{\"password\":\"${ARGOCD_ADMIN_PASSWORD}\"}}" || true

# Allow insecure mode for NodePort HTTP
kubectl patch configmap argocd-cmd-params-cm -n argocd -p '{"data": {"server.insecure": "true"}}' || true
kubectl rollout restart deployment argocd-server -n argocd || true

echo "ArgoCD installation complete"
echo "  HTTP NodePort:  http://<vm-ip>:30080"
echo "  HTTPS NodePort: https://<vm-ip>:30443"
