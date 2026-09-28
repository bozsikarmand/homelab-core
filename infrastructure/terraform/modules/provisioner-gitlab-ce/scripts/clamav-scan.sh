#!/bin/bash
# Weekly ClamAV scan of GitLab CE backup and upload content.
#
# Runs after the daily backup window (cron 02:00). Updates virus definitions
# with freshclam, then scans:
#   - the live backup drop       (/opt/gitlab-ce/data/backups)
#   - the local backup archive   (/opt/gitlab-ce/backups)
#   - user uploads incl. LFS     (/opt/gitlab-ce/data/gitlab-rails/uploads)
#
# Exit codes: 0 = clean, 1 = infection found or scan error (both are
# alerting conditions), 2 = definitions update failed but scan ran.
set -u

LOG_FILE="/var/log/clamav-gitlab-scan.log"
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*" | tee -a "$LOG_FILE"; }

log "=== clamav-gitlab-scan start ==="

if ! command -v clamscan >/dev/null 2>&1; then
  log "ERROR: clamscan not installed"
  exit 1
fi

log "Updating virus definitions (freshclam)..."
if ! freshclam --quiet >>"$LOG_FILE" 2>&1; then
  log "WARNING: freshclam failed — scanning with existing definitions"
fi

TARGETS=(
  /opt/gitlab-ce/data/backups
  /opt/gitlab-ce/backups
  /opt/gitlab-ce/data/gitlab-rails/uploads
)
existing=()
for t in "${TARGETS[@]}"; do
  [[ -d "$t" ]] && existing+=("$t")
done
if [[ ${#existing[@]} -eq 0 ]]; then
  log "ERROR: none of the scan targets exist"
  exit 1
fi

log "Scanning: ${existing[*]}"
clamscan --recursive --infected \
  --log="$LOG_FILE" \
  --exclude-dir='^/sys|^/proc' \
  "${existing[@]}"
rc=$?

if [[ $rc -eq 0 ]]; then
  log "=== scan clean ==="
else
  log "=== ALERT: clamscan exited $rc (1=infection, 2=error) — investigate $LOG_FILE ==="
fi
exit "$rc"
