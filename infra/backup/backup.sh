#!/bin/bash
# Nightly Postgres dump to Cloudflare R2.
#
#   backup.sh          run forever, one dump a day at BACKUP_HOUR_UTC
#   backup.sh now      one dump, then exit (manual / testing)
#   backup.sh list     show what's in the bucket
#
# Dumps stream straight to R2 (no local disk needed), land as *.partial and
# are renamed only once pg_dump succeeded, so a half-written file is never
# mistaken for a good backup.
set -euo pipefail

: "${BACKUP_HOUR_UTC:=3}"
: "${BACKUP_KEEP_DAYS:=7}"
export PGPASSWORD="$POSTGRES_PASSWORD"
DEST="r2:${R2_BUCKET}/backups"

log() { echo "[backup $(date -u +%FT%TZ)] $*"; }

dump() {
  local name="wellness-$(date -u +%Y%m%dT%H%M%SZ).dump"
  log "dumping ${POSTGRES_DB} -> ${DEST}/${name}"
  if pg_dump -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" --format=custom --compress=6 \
      | rclone rcat "${DEST}/${name}.partial"; then
    rclone moveto "${DEST}/${name}.partial" "${DEST}/${name}"
    log "done: $(rclone size "${DEST}/${name}" | tail -1)"
    # Prune only after a good dump, so a run of failures never deletes the last good copy.
    rclone delete --min-age "${BACKUP_KEEP_DAYS}d" --include "wellness-*.dump" "$DEST"
  else
    log "FAILED; previous backups left untouched"
    rclone deletefile "${DEST}/${name}.partial" 2>/dev/null || true
    return 1
  fi
}

case "${1:-loop}" in
  now) dump ;;
  list) rclone lsl "$DEST" ;;
  loop)
    log "scheduled daily at ${BACKUP_HOUR_UTC}:00 UTC, keeping ${BACKUP_KEEP_DAYS} days"
    while true; do
      now=$(date -u +%s)
      next=$(date -u -d "today ${BACKUP_HOUR_UTC}:00" +%s)
      [ "$next" -le "$now" ] && next=$(date -u -d "tomorrow ${BACKUP_HOUR_UTC}:00" +%s)
      sleep $((next - now))
      dump || true
    done
    ;;
  *) echo "usage: backup.sh [now|list]" >&2; exit 2 ;;
esac
