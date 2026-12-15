#!/usr/bin/env bash
# Archive the GeoServer data directory volume and prune old archives.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage() {
    cat <<'EOF'
Usage: scripts/backup.sh

Writes BACKUP_DIR/geoserver-data-<UTC timestamp>.tar.gz containing the
GeoServer data directory (configuration, styles, security settings and any
data stored inside it), then deletes archives older than
BACKUP_RETENTION_DAYS. Both settings are read from the environment or .env:

  BACKUP_DIR             Default: ./backups (relative to the repository)
  BACKUP_RETENTION_DAYS  Default: 14. 0 keeps all archives.

The tile cache (gwc/) and temp/ are excluded; GeoServer regenerates them.
GeoServer keeps running while the backup is taken.
EOF
}

case "${1-}" in
    "") ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
esac

require_docker

retention="$(env_get BACKUP_RETENTION_DAYS 14)"
[[ "$retention" =~ ^[0-9]+$ ]] || die "BACKUP_RETENTION_DAYS must be a whole number of days (got '$retention')."

backup_dir="$(env_get BACKUP_DIR ./backups)"
mkdir -p "$backup_dir"
backup_dir="$(cd "$backup_dir" && pwd)"

archive="geoserver-data-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
log "Backing up the GeoServer data directory to $backup_dir/$archive"

# Read the volume through a one-off container of the geoserver service, so
# the volume name never has to be hard-coded. Write to a temporary name and
# rename only after the archive passes an integrity check.
docker compose run --rm --no-deps -T \
    --entrypoint /bin/sh \
    -v "$backup_dir:/backup" \
    geoserver -s "$archive" "$(id -u):$(id -g)" <<'SH'
set -e
tar -czf "/backup/$1.partial" -C /opt/geoserver_data \
    --exclude=./gwc --exclude=./temp .
gzip -t "/backup/$1.partial"
chown "$2" "/backup/$1.partial"
mv "/backup/$1.partial" "/backup/$1"
SH

log "Created $backup_dir/$archive ($(du -h "$backup_dir/$archive" | cut -f1))"

if [ "$retention" -gt 0 ]; then
    find "$backup_dir" -maxdepth 1 -type f -name 'geoserver-data-*.tar.gz' \
        -mmin +$((retention * 24 * 60)) -print -delete |
        while read -r old; do log "Deleted $old (older than $retention days)"; done
fi
