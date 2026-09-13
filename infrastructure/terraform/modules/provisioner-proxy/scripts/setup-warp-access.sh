#!/bin/bash
#
# Setup WARP Access Configuration
# With insecure:false, the dashboard is only accessible via the
# traefik.<domain> router (CF Access protected). Direct IP access
# to the Traefik instance returns a 404 (no matching router).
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

BLUE='\033[0;34m'
GREEN='\033[0;32m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') $*"; }

PROXY_HOST="${PROXY_HOST:-}"
TRAEFIK_CONFIG_DIR="/etc/traefik"

# Validate optional proxy host (kept for backward compatibility, not used operationally)
if [[ -n "$PROXY_HOST" ]]; then
  if ! [[ "$PROXY_HOST" =~ ^[a-zA-Z0-9.-]+$ ]]; then
    echo "ERROR: Invalid proxy host: $PROXY_HOST" >&2
    exit 1
  fi
fi

# Remove old warp-access config if it exists (security: it used to proxy IP access to the dashboard)
rm -f "$TRAEFIK_CONFIG_DIR/dynamic/warp-access.yml"

log_success "WARP access configuration cleaned up (direct IP access blocked by default)"
