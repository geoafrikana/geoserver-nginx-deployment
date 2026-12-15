#!/usr/bin/env bash
# Obtain the first TLS certificate for DOMAIN and load it into NGINX.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh
. "$(dirname "$0")/lib/common.sh"

usage() {
    cat <<'EOF'
Usage: scripts/init-cert.sh [options]

Obtains the first Let's Encrypt certificate for DOMAIN (read from .env) with
the HTTP-01 webroot challenge, served by the nginx container. Run it once on
a new server, then start the stack with 'docker compose up -d'. Renewals are
handled afterwards by the certbot service.

Options:
  --staging         Use the Let's Encrypt staging CA (untrusted certificate,
                    higher rate limits). Same as LETSENCRYPT_STAGING=1.
  --self-signed     Install a self-signed certificate only. For local testing
                    and CI, where DOMAIN is not publicly reachable.
  --force           Replace an existing certificate.
  --skip-preflight  Do not check that http://DOMAIN/.well-known/acme-challenge/
                    is reachable from this host before contacting Let's Encrypt.
  -h, --help        Show this help.
EOF
}

staging="$(env_get LETSENCRYPT_STAGING 0)"
self_signed=0
force=0
preflight=1

while [ $# -gt 0 ]; do
    case "$1" in
        --staging) staging=1 ;;
        --self-signed) self_signed=1 ;;
        --force) force=1 ;;
        --skip-preflight) preflight=0 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

case "$staging" in
    1 | true | yes) staging=1 ;;
    *) staging=0 ;;
esac

require_docker

domain="$(env_get DOMAIN)"
email="$(env_get LETSENCRYPT_EMAIL)"

hostname_re='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$'
[[ "$domain" =~ $hostname_re ]] || die "DOMAIN '$domain' is not a valid host name."

if [ "$self_signed" -eq 0 ]; then
    [ "$domain" != "geoserver.example.com" ] || die "DOMAIN in .env is still the example value."
    [[ "$email" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] \
        || die "LETSENCRYPT_EMAIL in .env must be a valid email address."
    [[ "$email" != *@example.com ]] || die "LETSENCRYPT_EMAIL in .env is still the example value."
fi

# certbot_sh [ARGS...] < SCRIPT
# Runs a POSIX shell script from stdin in a one-off certbot container, which
# has the certificate and webroot volumes mounted read-write. DOMAIN is set in
# the container by docker-compose.yml.
certbot_sh() {
    docker compose run --rm --no-deps -T --entrypoint /bin/sh certbot -s "$@"
}

cert_managed_by_certbot() {
    certbot_sh <<'SH'
test -f "/etc/letsencrypt/renewal/$DOMAIN.conf"
SH
}

cert_exists() {
    certbot_sh <<'SH'
test -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
SH
}

remove_cert() {
    certbot_sh <<'SH'
rm -rf "/etc/letsencrypt/live/$DOMAIN" "/etc/letsencrypt/archive/$DOMAIN" \
       "/etc/letsencrypt/renewal/$DOMAIN.conf"
SH
}

# install_self_signed DAYS
install_self_signed() {
    certbot_sh "$1" <<'SH'
set -e
dir="/etc/letsencrypt/live/$DOMAIN"
rm -rf "$dir" "/etc/letsencrypt/archive/$DOMAIN" "/etc/letsencrypt/renewal/$DOMAIN.conf"
mkdir -p "$dir"
openssl req -x509 -nodes -newkey rsa:2048 -days "$1" \
    -subj "/CN=$DOMAIN" -addext "subjectAltName=DNS:$DOMAIN" \
    -keyout "$dir/privkey.pem" -out "$dir/fullchain.pem" 2>/dev/null
chmod 600 "$dir/privkey.pem"
SH
}

# write_probe TOKEN / remove_probe TOKEN
# A file in the ACME webroot, used to confirm NGINX serves the challenge path.
write_probe() {
    certbot_sh "$1" <<'SH'
mkdir -p /var/www/certbot/.well-known/acme-challenge
echo ok > "/var/www/certbot/.well-known/acme-challenge/$1"
SH
}

remove_probe() {
    certbot_sh "$1" <<'SH'
rm -f "/var/www/certbot/.well-known/acme-challenge/$1"
SH
}

if [ "$force" -eq 0 ]; then
    if cert_managed_by_certbot; then
        log "A certificate for $domain is already managed by certbot; nothing to do (use --force to replace it)."
        exit 0
    fi
    if [ "$self_signed" -eq 1 ] && cert_exists; then
        log "A certificate for $domain already exists; nothing to do (use --force to replace it)."
        exit 0
    fi
fi

if [ "$self_signed" -eq 1 ]; then
    log "Installing a self-signed certificate for $domain (valid 365 days)."
    install_self_signed 365
    log "Done. Start the stack with: docker compose up -d"
    exit 0
fi

# NGINX refuses to start while the certificate files it references are
# missing, but Let's Encrypt needs NGINX running to answer the challenge.
# Break the cycle with a short-lived placeholder certificate.
log "Installing a temporary self-signed certificate so NGINX can start."
install_self_signed 30

log "Starting NGINX."
docker compose up -d --no-deps nginx

token="preflight-$(date +%s)-$RANDOM"
write_probe "$token"

ready=0
for _ in $(seq 1 30); do
    if docker compose exec -T nginx curl -fsS -o /dev/null \
        "http://127.0.0.1/.well-known/acme-challenge/$token" 2>/dev/null; then
        ready=1
        break
    fi
    sleep 2
done
if [ "$ready" -ne 1 ]; then
    remove_probe "$token"
    die "NGINX did not start or does not serve the ACME webroot; see 'docker compose logs nginx'."
fi
# In case NGINX was already running, make it load the placeholder.
docker compose exec -T nginx nginx -s reload

if [ "$preflight" -eq 1 ]; then
    if command -v curl >/dev/null 2>&1; then
        log "Checking that http://$domain/.well-known/acme-challenge/ is reachable."
        if ! curl -fsS --max-time 15 -o /dev/null \
            "http://$domain/.well-known/acme-challenge/$token"; then
            remove_probe "$token"
            die "http://$domain/ is not reachable from this host. Check that the DNS record for $domain points at this server and that ports 80 and 443 are open in every firewall (host and provider). Use --skip-preflight to bypass this check."
        fi
    else
        log "curl is not installed on the host; skipping the reachability check."
    fi
fi
remove_probe "$token"

certbot_args=(
    certonly --webroot --webroot-path /var/www/certbot
    --cert-name "$domain" -d "$domain"
    --email "$email" --agree-tos --no-eff-email --non-interactive
)
if [ "$staging" -eq 1 ]; then
    certbot_args+=(--staging)
    log "Requesting a certificate for $domain from the Let's Encrypt STAGING CA."
else
    log "Requesting a certificate for $domain from Let's Encrypt."
fi

remove_cert
if ! docker compose run --rm --no-deps -T --entrypoint certbot certbot "${certbot_args[@]}"; then
    log "Certificate request failed; reinstalling the temporary certificate so NGINX can still start."
    install_self_signed 30
    die "certbot could not obtain a certificate; see the output above."
fi

docker compose exec -T nginx nginx -s reload
log "Certificate for $domain installed. Start the full stack with: docker compose up -d"
