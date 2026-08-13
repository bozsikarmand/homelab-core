#!/bin/bash
# Install documentation site (VitePress + nginx)
set -euo pipefail

DOCS_REPO="${DOCS_REPO_URL:-}"
DOCS_BRANCH="${DOCS_BRANCH:-main}"
NODE_VERSION="${NODE_VERSION:-22}"
DOCS_DOMAIN="${DOCS_DOMAIN:-}"

# Strict input validators
validate_non_empty() {
  local val="$1" desc="$2"
  if [[ -z "$val" ]]; then
    log_error "$desc is required"
    exit 1
  fi
}

validate_regex() {
  local val="$1" regex="$2" desc="$3"
  if [[ ! "$val" =~ $regex ]]; then
    log_error "Invalid $desc: $val"
    exit 1
  fi
}

validate_url() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^https?://[a-zA-Z0-9.-]+(:[0-9]+)?(/.*)?$' "$desc"
}

validate_branch() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[a-zA-Z0-9._/-]+$' "$desc"
}

validate_node_version() {
  local val="$1" desc="$2"
  validate_non_empty "$val" "$desc"
  validate_regex "$val" '^[0-9]+$' "$desc"
}

validate_domain_optional() {
  local val="$1" desc="$2"
  [[ -z "$val" ]] && return 0
  validate_regex "$val" '^[a-z0-9][a-z0-9.-]*$' "$desc"
}

validate_url "$DOCS_REPO" "Docs repo URL"
validate_branch "$DOCS_BRANCH" "Docs branch"
validate_node_version "$NODE_VERSION" "Node.js version"
validate_domain_optional "$DOCS_DOMAIN" "Docs domain"

log_info()  { echo -e "\033[0;34m[INFO]\033[0m $(date +%H:%M:%S) $*"; }
log_ok()    { echo -e "\033[0;32m[OK]\033[0m $(date +%H:%M:%S) $*"; }
log_warn()  { echo -e "\033[1;33m[WARN]\033[0m $(date +%H:%M:%S) $*"; }
log_error() { echo -e "\033[0;31m[ERROR]\033[0m $(date +%H:%M:%S) $*"; }

# ─── Node.js ────────────────────────────────────────────────────────
log_info "Installing Node.js ${NODE_VERSION}..."
curl -fsSL https://rpm.nodesource.com/setup_${NODE_VERSION}.x -o /tmp/nodesource_setup.sh
sudo bash /tmp/nodesource_setup.sh
rm /tmp/nodesource_setup.sh
sudo dnf install -y nodejs
node --version

# ─── pnpm ───────────────────────────────────────────────────────────
log_info "Installing pnpm..."
sudo npm install -g pnpm@9
pnpm --version

# ─── Clone docs repo ────────────────────────────────────────────────
log_info "Cloning docs from ${DOCS_REPO} (branch: ${DOCS_BRANCH})..."
if [ -d /opt/docs/.git ]; then
  cd /opt/docs && git fetch origin && git reset --hard origin/${DOCS_BRANCH}
else
  git clone -b "${DOCS_BRANCH}" "${DOCS_REPO}" /opt/docs
fi
cd /opt/docs

# ─── Build VitePress ────────────────────────────────────────────────
log_info "Installing dependencies..."
pnpm install --frozen-lockfile 2>/dev/null || pnpm install

log_info "Building documentation site..."
pnpm build

# ─── Deploy to nginx ────────────────────────────────────────────────
log_info "Deploying to nginx..."
sudo rm -rf /var/www/docs/*
sudo cp -r .vitepress/dist/* /var/www/docs/
sudo chown -R nginx:nginx /var/www/docs

# ─── nginx config ───────────────────────────────────────────────────
log_info "Configuring nginx..."
sudo tee /etc/nginx/conf.d/docs.conf > /dev/null << 'NGINX'
server {
    listen 80 default_server;
    server_name _;
    root /var/www/docs;
    index index.html;

    # Security headers
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "camera=(), microphone=(), geolocation=()" always;

    # Gzip
    gzip on;
    gzip_types text/plain text/css application/json application/javascript text/xml;
    gzip_min_length 256;

    # SPA fallback
    location / {
        try_files $uri $uri/ $uri.html /index.html;
    }

    # Cache static assets
    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff2?)$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
    }
}
NGINX

# Remove default nginx config
sudo rm -f /etc/nginx/conf.d/default.conf

# Test and start nginx
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx

# ─── Auto-update cron ───────────────────────────────────────────────
log_info "Setting up auto-update cron (every 15 minutes)..."
cat > /home/deploy/update-docs.sh << 'UPDATER'
#!/bin/bash
cd /opt/docs
git fetch origin 2>/dev/null
LOCAL=$(git rev-parse HEAD)
REMOTE=$(git rev-parse origin/main)
if [ "$LOCAL" != "$REMOTE" ]; then
  git reset --hard origin/main
  pnpm install --frozen-lockfile 2>/dev/null || pnpm install
  pnpm build
  sudo rm -rf /var/www/docs/*
  sudo cp -r .vitepress/dist/* /var/www/docs/
  sudo chown -R nginx:nginx /var/www/docs
  sudo systemctl reload nginx
  echo "$(date): Docs updated to $(git rev-parse --short HEAD)" >> /home/deploy/docs-update.log
fi
UPDATER
chmod +x /home/deploy/update-docs.sh

(crontab -l 2>/dev/null; echo "*/15 * * * * /home/deploy/update-docs.sh >> /home/deploy/docs-update.log 2>&1") | sort -u | crontab -

log_ok "Documentation site installed!"
log_info "  URL: http://$(hostname -I | awk '{print $1}')"
log_info "  Auto-update: every 15 minutes via cron"
