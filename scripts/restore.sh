#!/usr/bin/env bash
# Replace the GeoServer data directory with the contents of a backup archive.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage() {
    cat <<'EOF'
Usage: scripts/restore.sh [--yes] <archive.tar.gz>

Restores an archive created by scripts/backup.sh:
  1. checks the archive,
  2. takes a safety backup of the current data directory,
  3. stops GeoServer, replaces the data directory and starts it again,
  4. waits until GeoServer reports healthy.

GeoServer returns 502 errors through NGINX while it is stopped.

Options:
  -y, --yes   Do not ask for confirmation.
  -h, --help  Show this help.
EOF
}

assume_yes=0
archive=""
while [ $# -gt 0 ]; do
    case "$1" in
        -y | --yes) assume_yes=1 ;;
        -h | --help) usage; exit 0 ;;
        -*) usage >&2; die "unknown option: $1" ;;
        *) [ -z "$archive" ] || die "only one archive can be restored at a time."; archive="$1" ;;
    esac
    shift
done
[ -n "$archive" ] || { usage >&2; exit 1; }

# Relative paths are relative to where the script was called from.
case "$archive" in
    /*) ;;
    *) archive="$CALLER_PWD/$archive" ;;
esac
[ -f "$archive" ] || die "archive not found: $archive"
archive_dir="$(cd "$(dirname "$archive")" && pwd)"
archive_name="$(basename "$archive")"

require_docker

log "Checking $archive_dir/$archive_name"
gzip -t "$archive_dir/$archive_name" || die "archive is corrupt."
tar -tzf "$archive_dir/$archive_name" | grep -xE '(\./)?global\.xml' >/dev/null \
    || die "archive does not contain global.xml; it does not look like a GeoServer data directory."

if [ "$assume_yes" -ne 1 ]; then
    [ -t 0 ] || die "refusing to restore without confirmation; pass --yes when running non-interactively."
    printf 'This replaces the current GeoServer data directory with %s. Continue? [y/N] ' "$archive_name"
    read -r answer
    case "$answer" in
        y | Y | yes | YES) ;;
        *) die "aborted." ;;
    esac
fi

log "Taking a safety backup of the current data directory."
"$REPO_ROOT/scripts/backup.sh"

log "Stopping GeoServer."
docker compose stop geoserver

log "Restoring $archive_name"
docker compose run --rm --no-deps -T \
    --entrypoint /bin/sh \
    -v "$archive_dir:/backup:ro" \
    geoserver -s "$archive_name" <<'SH'
set -e
find /opt/geoserver_data -mindepth 1 -maxdepth 1 -exec rm -rf {} +
tar -xzf "/backup/$1" -C /opt/geoserver_data
SH

log "Starting GeoServer and waiting for it to become healthy."
docker compose up -d --wait --wait-timeout 600 geoserver
log "Restore complete."
