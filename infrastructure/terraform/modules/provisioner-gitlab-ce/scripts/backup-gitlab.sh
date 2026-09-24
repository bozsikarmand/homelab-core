#!/bin/bash
set -euo pipefail

# GitLab CE backup script.
# Creates a GitLab backup, prunes old local backups, and optionally syncs to Restic.

# Self-source the environment file. Required: a parent that runs
# `source backup.env && backup-gitlab.sh` does NOT export the vars into
# this process (no `set -a` on the parent side), so the restic sync was
# silently skipped on every nightly cron run. Sourcing here with `set -a`
# makes the restic step work for every caller (cron, manual, timer).
if [[ -f /opt/gitlab-ce/backup.env ]]; then
  set -a
  # shellcheck source=/dev/null
  . /opt/gitlab-ce/backup.env
  set +a
fi

BACKUP_DIR="/opt/gitlab-ce/backups/archive"
CONFIG_DIR="/opt/gitlab-ce/config"
LOG_FILE="/var/log/gitlab-backup.log"
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
CONTAINER_NAME="gitlab-ce"

log() {
  echo "$(date -Iseconds) $1" | tee -a "$LOG_FILE"
}

mkdir -p "$BACKUP_DIR"

log "Starting GitLab CE backup..."

# Create GitLab backup inside the container
podman exec "$CONTAINER_NAME" gitlab-backup create BACKUP=dump GZIP_RSYNCABLE=yes CRON=1 2>&1 | tee -a "$LOG_FILE"

# Copy the newly created backup to archive dir
LATEST_BACKUP=$(find "/opt/gitlab-ce/data/backups" -maxdepth 1 -name '*.tar' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-)
if [[ -n "$LATEST_BACKUP" ]]; then
  cp -a "$LATEST_BACKUP" "$BACKUP_DIR/"
  log "Archived backup: $LATEST_BACKUP"
else
  log "WARNING: No backup tar file found"
fi

# Copy critical config files (gitlab.rb, secrets) to archive
CONFIG_BACKUP_DIR="$BACKUP_DIR/config-$(date +%s)"
mkdir -p "$CONFIG_BACKUP_DIR"
cp "$CONFIG_DIR/gitlab.rb" "$CONFIG_BACKUP_DIR/" 2>/dev/null || true
cp "$CONFIG_DIR/gitlab-secrets.json" "$CONFIG_BACKUP_DIR/" 2>/dev/null || true

# Prune old local backups
find "$BACKUP_DIR" -maxdepth 1 -name '*.tar' -mtime +"$RETENTION_DAYS" -delete
find "$BACKUP_DIR" -maxdepth 1 -type d -name 'config-*' -mtime +"$RETENTION_DAYS" -exec rm -rf {} + 2>/dev/null || true
log "Pruned local backups older than $RETENTION_DAYS days"

# Optional Restic sync
if [[ -n "${RESTIC_REPOSITORY:-}" && -n "${RESTIC_PASSWORD:-}" ]]; then
  log "Syncing backups to Restic repository..."
  if restic snapshots >/dev/null 2>&1; then
    restic backup "$BACKUP_DIR" "$CONFIG_DIR" 2>&1 | tee -a "$LOG_FILE"
    restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune 2>&1 | tee -a "$LOG_FILE"
    log "Restic backup completed"
  else
    log "ERROR: Restic repository not accessible"
  fi
fi

log "GitLab CE backup finished"
