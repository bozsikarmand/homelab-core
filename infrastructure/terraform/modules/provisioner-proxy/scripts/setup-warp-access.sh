#!/bin/bash
#
# Setup WARP Access Configuration
# With insecure:false, the dashboard is only accessible via the
# traefik.<domain> router (CF Access protected). Direct IP access
# to the Traefik instance returns a 404 (no matching router).
#
set -euo pipefail

BLUE='\033[0;34m'
GREEN='\033[0;32m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }

TRAEFIK_CONFIG_DIR="/etc/traefik"

# Remove old warp-access config if it exists (security: it used to proxy IP access to the dashboard)
rm -f "$TRAEFIK_CONFIG_DIR/dynamic/warp-access.yml"

log_success "WARP access configuration cleaned up (direct IP access blocked by default)"
