#!/bin/bash
#
# Finalize Headscale Installation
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

LOG_FILE="/var/log/finalize-headscale.log"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info "Finalizing Headscale installation..."

# Ensure services are enabled
systemctl enable headscale
systemctl enable headscale-ui 2>/dev/null || true

# Restart services
systemctl restart headscale
systemctl restart headscale-ui 2>/dev/null || true

# Verify
log_info "Verifying services..."

if systemctl is-active --quiet headscale; then
    log_success "Headscale is running"
    /usr/local/bin/headscale version
else
    log_warn "Headscale is not running"
fi

if systemctl is-active --quiet headplane; then
    log_success "Headplane UI is running on http://127.0.0.1:3000"
else
    log_warn "Headplane UI is not running (optional)"
fi

# Security checks
SELINUX_STATUS=$(getenforce 2>/dev/null || echo "Disabled")
if [[ "$SELINUX_STATUS" == "Enforcing" ]]; then
    log_success "SELinux is enforcing"
else
    log_warn "SELinux is $SELINUX_STATUS"
fi

if systemctl is-active --quiet firewalld; then
    log_success "Firewall is active"
else
    log_warn "Firewall is not active"
fi

# Create status script
cat > /usr/local/bin/headscale-status << 'STATUSEOF'
#!/bin/bash
HEADSCALE=/usr/local/bin/headscale
echo "=== Headscale Status ==="
$HEADSCALE version
echo ""

echo "=== Service Status ==="
for svc in headscale headscale-ui; do
    if systemctl list-unit-files | grep -q "^${svc}"; then
        status=$(systemctl is-active "$svc" 2>/dev/null)
        printf "%-20s %s\n" "$svc:" "$status"
    fi
done

echo ""
echo "=== Users ==="
$HEADSCALE users list 2>/dev/null || echo "Unable to list users"

echo ""
echo "=== Nodes ==="
$HEADSCALE nodes list 2>/dev/null || echo "No nodes registered"

echo ""
echo "=== Resource Usage ==="
printf "%-20s %s\n" "Memory:" "$(free -h | awk '/^Mem:/ {print $3 "/" $2}')"
printf "%-20s %s\n" "Disk:" "$(df -h / | awk 'NR==2 {print $3 "/" $2 " (" $5 " used)"}')"
STATUSEOF
chmod +x /usr/local/bin/headscale-status

echo ""
echo "============================================================"
log_success "Headscale Installation Complete!"
echo "============================================================"
echo ""
echo "Quick commands:"
echo "  headscale-status           - Show overall status"
echo "  headscale users list       - List users"
echo "  headscale users create X   - Create user X"
echo "  headscale nodes list       - List connected nodes"
echo "  headscale preauthkeys create --user X - Generate auth key"
echo ""
echo "Connect a device:"
echo "  tailscale up --login-server <your-server-url> --authkey <key>"
echo ""
echo "============================================================"
