#!/usr/bin/env bash
set -euo pipefail

# --- Configuration ---
# Set these as environment variables or fill in directly (gitignored)
RESTIC_REPOSITORY="${RESTIC_REPOSITORY:-s3:s3.amazonaws.com/your-backup-bucket}"
RESTIC_PASSWORD="${RESTIC_PASSWORD:-}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-}"

BACKUP_DIR="/tmp/homelab-backup-$$"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)

echo "=== Homelab backup started: $TIMESTAMP ==="

mkdir -p "$BACKUP_DIR"

# Volumes to back up — add/remove as needed
VOLUMES=(
  "crowdsec-db"
  "crowdsec-config"
  "wg-easy-data"
  "jellyfin-config"
  "nextcloud-db"
  "nextcloud-data"
  "vaultwarden-data"
)

for VOLUME in "${VOLUMES[@]}"; do
  if docker volume inspect "$VOLUME" > /dev/null 2>&1; then
    echo "Backing up volume: $VOLUME"
    mkdir -p "$BACKUP_DIR/$VOLUME"
    docker run --rm \
      -v "${VOLUME}:/source:ro" \
      -v "${BACKUP_DIR}/${VOLUME}:/dest" \
      alpine \
      sh -c "cp -a /source/. /dest/"
  else
    echo "Skipping $VOLUME (not found)"
  fi
done

# Run restic backup
export RESTIC_REPOSITORY RESTIC_PASSWORD
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

restic backup "$BACKUP_DIR" \
  --tag "homelab" \
  --tag "$TIMESTAMP" \
  --verbose

# Keep last 30 daily, 12 monthly snapshots
restic forget \
  --keep-daily 30 \
  --keep-monthly 12 \
  --prune

# Cleanup
rm -rf "$BACKUP_DIR"

echo "=== Backup completed: $(date +%Y%m%d-%H%M%S) ==="
