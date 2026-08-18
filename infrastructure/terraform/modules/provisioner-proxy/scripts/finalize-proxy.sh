#!/bin/bash
#
# Finalize Proxy VM Installation
#
set -euo pipefail

RED='\033[0;31m'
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

systemctl enable traefik
systemctl enable cloudflared 2>/dev/null || true
systemctl enable wg-quick@wg0 2>/dev/null || true
systemctl enable wstunnel-server 2>/dev/null || true
systemctl enable wg-easy 2>/dev/null || true

systemctl start traefik || true
systemctl start cloudflared 2>/dev/null || true
systemctl start wg-quick@wg0 2>/dev/null || true
systemctl start wstunnel-server 2>/dev/null || true
systemctl start wg-easy 2>/dev/null || true

log_info "Verifying services..."

if systemctl is-active --quiet traefik; then
    log_success "Traefik is running"
else
    log_warn "Traefik is not running"
fi

if systemctl is-active --quiet cloudflared; then
    log_success "cloudflared is running"
else
    log_warn "cloudflared is not running"
fi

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

if systemctl is-active --quiet fail2ban; then
    log_success "fail2ban is active"
else
    log_warn "fail2ban is not active"
fi

log_info "Cleaning up..."
rm -rf /tmp/traefik*.tar.gz 2>/dev/null || true
rm -f /tmp/cloudflared*.rpm 2>/dev/null || true

cat > /usr/local/bin/proxy-status << 'STATUSEOF'
#!/bin/bash
echo "=== Service Status ==="
for svc in traefik cloudflared wg-easy wstunnel-server; do
    if systemctl list-unit-files | grep -q "^${svc}"; then
        status=$(systemctl is-active "$svc" 2>/dev/null)
        printf "%-20s %s\n" "$svc:" "$status"
    fi
done

echo ""
echo "=== Traefik Dashboard ==="
echo "Access via SSH tunnel:"
echo "  ssh -L 8080:localhost:8080 deploy@$(hostname -I | awk '{print $1}')"
echo "  Then open: http://localhost:8080/dashboard/"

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
