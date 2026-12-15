#!/bin/sh
# Entrypoint wrapper for the GeoServer container.
#
# Refuses to start GeoServer with missing, default or unsafe admin
# credentials, then hands over to the image's own startup script, which
# writes the credentials into the data directory on every start.
set -eu

fail() {
    echo "FATAL: $*" >&2
    echo "FATAL: fix GEOSERVER_ADMIN_USER / GEOSERVER_ADMIN_PASSWORD in .env and run 'docker compose up -d' again." >&2
    exit 1
}

user="${GEOSERVER_ADMIN_USER:-}"
pass="${GEOSERVER_ADMIN_PASSWORD:-}"

[ -n "$user" ] || fail "GEOSERVER_ADMIN_USER is empty."
[ -n "$pass" ] || fail "GEOSERVER_ADMIN_PASSWORD is empty."

# The image substitutes the username into XML with sed; keep it simple.
case "$user" in
    *[!A-Za-z0-9._-]*) fail "GEOSERVER_ADMIN_USER may only contain letters, digits, '.', '_' and '-'." ;;
esac

case "$pass" in
    geoserver | change-me) fail "GEOSERVER_ADMIN_PASSWORD is still set to a default value." ;;
esac

[ "${#pass}" -ge 12 ] || fail "GEOSERVER_ADMIN_PASSWORD must be at least 12 characters long."

# The image passes the password through an unquoted shell expansion, so
# whitespace and glob characters would corrupt the stored hash.
case "$pass" in
    *[[:space:]]* | *[*?]* | *[][]*) fail "GEOSERVER_ADMIN_PASSWORD must not contain whitespace or any of * ? [ ]." ;;
esac

exec /bin/bash /opt/startup.sh "$@"
