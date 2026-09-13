#!/bin/bash
#
# Finalize Proxy VM Installation
#
set -euo pipefail

# Source env file if provided (avoids losing vars through sudo env_reset)
if [[ -n "${ENV_FILE:-}" && -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }

LOG_FILE="/var/log/finalize-proxy.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info "Finalizing Proxy VM installation..."

# Only enable/start services whose unit files are actually installed on this VM.
# cloudflared, wg-easy and wstunnel-server now live on dedicated VMs, so the
# proxy VM only runs Traefik by default.
for svc in traefik cloudflared wg-easy wstunnel-server; do
    if systemctl list-unit-files --quiet "${svc}.service" 2>/dev/null | grep -q "^${svc}.service"; then
        systemctl enable "${svc}" 2>/dev/null || true
        systemctl start "${svc}" 2>/dev/null || true
    fi
done

log_info "Verifying services..."

for svc in traefik cloudflared wg-easy wstunnel-server; do
    if systemctl list-unit-files --quiet "${svc}.service" 2>/dev/null | grep -q "^${svc}.service"; then
        if systemctl is-active --quiet "${svc}"; then
            log_success "${svc} is running"
        else
            log_warn "${svc} is not running"
        fi
    fi
done

log_info "Running security checks..."

SELINUX_STATUS=$(getenforce 2>/dev/null || echo "Disabled")
if [[ "$SELINUX_STATUS" == "Enforcing" ]]; then
    log_success "SELinux is enforcing"
else
    log_warn "SELinux is $SELINUX_STATUS"
fi

if systemctl is-active --quiet firewalld; then
    log_success "Firewall is active"
    log_info "Trusting WireGuard interface wg0 in firewalld..."
    firewall-cmd --permanent --zone=trusted --add-interface=wg0 || true
    firewall-cmd --reload || true
else
    log_warn "Firewall is not active"
fi

if systemctl list-unit-files --quiet fail2ban.service 2>/dev/null | grep -q "^fail2ban.service"; then
    if systemctl is-active --quiet fail2ban; then
        log_success "fail2ban is active"
    else
        log_warn "fail2ban is not active"
    fi
else
    log_info "fail2ban is not installed on this VM"
fi

log_info "Cleaning up..."
rm -rf /tmp/traefik*.tar.gz 2>/dev/null || true
rm -f /tmp/cloudflared*.rpm 2>/dev/null || true

cat > /usr/local/bin/proxy-status << 'STATUSEOF'
#!/bin/bash
echo "=== Service Status ==="
for svc in traefik cloudflared wg-easy wstunnel-server; do
    if systemctl list-unit-files --quiet "${svc}.service" 2>/dev/null | grep -q "^${svc}.service"; then
        status=$(systemctl is-active "$svc" 2>/dev/null)
        printf "%-20s %s\n" "$svc:" "$status"
    fi
done

echo ""
echo "=== Traefik Dashboard ==="
echo "Access via SSH tunnel:"
echo "  ssh -L 8081:localhost:8081 deploy@$(hostname -I | awk '{print $1}')"
echo "  Then open: http://localhost:8081/dashboard/"

echo ""
echo "=== Resource Usage ==="
printf "%-20s %s\n" "Memory:" "$(free -h | awk '/^Mem:/ {print $3 "/" $2}')"
printf "%-20s %s\n" "Disk:" "$(df -h / | awk 'NR==2 {print $3 "/" $2 " (" $5 " used)"}')"
STATUSEOF
chmod +x /usr/local/bin/proxy-status

echo ""
echo "============================================================"
log_success "Proxy VM Installation Complete!"
echo "============================================================"
echo ""
echo "Quick status: proxy-status"
echo ""
