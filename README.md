# GeoServer behind NGINX with Let's Encrypt

A Docker Compose deployment of [GeoServer](https://geoserver.org/) behind an
NGINX reverse proxy with automatically issued and renewed Let's Encrypt
certificates. All configuration comes from a single `.env` file; no manual
steps in the GeoServer web interface are required.

## Architecture

```
                 +--------------------------- Docker host ----------------------------+
                 |                                                                     |
 Internet ------>|  nginx :80  ACME challenges, redirect to HTTPS                      |
  (80, 443)      |  nginx :443 TLS termination --- backend network ---> geoserver:8080 |
                 |      ^                                              (not published) |
                 |      | certificates + ACME webroot (shared volumes)                 |
                 |  certbot  (renewal attempt every 12 hours)                          |
                 +---------------------------------------------------------------------+
```

| Service     | Image                                  | Role                                                       |
|-------------|----------------------------------------|------------------------------------------------------------|
| `nginx`     | `nginx:1.30.9-alpine`                  | Publishes ports 80 and 443, terminates TLS, proxies `/geoserver/` |
| `geoserver` | `docker.osgeo.org/geoserver:2.28.6.1`  | GeoServer; reachable only from NGINX                       |
| `certbot`   | `certbot/certbot:v5.11.0`              | Issues and renews certificates (HTTP-01 webroot)           |

Persistent data lives in named volumes: `geoserver_data` (GeoServer data
directory), `certbot_certs` (`/etc/letsencrypt`) and `certbot_www` (ACME
webroot).

## Requirements

- A Linux VM running Ubuntu 22.04/24.04 or Debian 12/13, from any provider.
  At least 2 GB RAM; 4 GB or more for real workloads.
- Docker Engine 25 or later with the Compose v2 plugin (`docker compose`).
  Install it from the [official instructions](https://docs.docker.com/engine/install/).
  Either run the commands below as root or add your user to the `docker` group.
- A DNS `A` record (and `AAAA` if the server has IPv6) for your domain that
  points at the server.
- Inbound TCP ports 80 and 443 open in the host firewall and in any
  provider-level firewall or security group.

## Quick start

```bash
git clone https://github.com/geoafrikana/geoserver-nginx-deployment.git
cd geoserver-nginx-deployment

cp .env.example .env
chmod 600 .env
nano .env                       # set DOMAIN, LETSENCRYPT_EMAIL, GEOSERVER_ADMIN_PASSWORD

./scripts/init-cert.sh          # obtain the first certificate
docker compose up -d
```

GeoServer takes one to three minutes to start. When `docker compose ps` lists
all three services as `healthy`, open `https://DOMAIN/geoserver/web/` and log
in with the credentials from `.env`.

`init-cert.sh` checks that `http://DOMAIN/.well-known/acme-challenge/` is
reachable before contacting Let's Encrypt, so DNS or firewall problems are
reported without using up the Let's Encrypt rate limits. Add `--staging` to
test the whole flow against the Let's Encrypt staging CA first; run
`./scripts/init-cert.sh --force` afterwards to replace the staging
certificate with a trusted one.

## Configuration

All settings are read from `.env`. After changing a value, run
`docker compose up -d`; Compose recreates the affected containers.

| Variable                   | Required | Default            | Description |
|----------------------------|----------|--------------------|-------------|
| `DOMAIN`                   | yes      |                    | Public host name, e.g. `maps.example.org`. Used for the certificate, the NGINX `server_name`, GeoServer's proxy base URL (`https://DOMAIN/geoserver`) and its CSRF whitelist. |
| `LETSENCRYPT_EMAIL`        | yes      |                    | Contact address for the Let's Encrypt account. |
| `GEOSERVER_ADMIN_USER`     | yes      |                    | GeoServer administrator name. Letters, digits, `.`, `_` and `-`. |
| `GEOSERVER_ADMIN_PASSWORD` | yes      |                    | Administrator password. At least 12 characters, no whitespace and none of `* ? [ ]`. GeoServer refuses to start while it is `geoserver` or `change-me`. |
| `BACKUP_RETENTION_DAYS`    | yes      | `14`               | Archives older than this are deleted by `scripts/backup.sh`. `0` keeps everything. |
| `BACKUP_DIR`               | no       | `./backups`        | Where `scripts/backup.sh` writes archives. |
| `LETSENCRYPT_STAGING`      | no       | `0`                | `1` makes `init-cert.sh` use the Let's Encrypt staging CA. |
| `GEOSERVER_JAVA_OPTS`      | no       | `-Xms256m -Xmx1g`  | JVM options. Set `-Xmx` to about half of the server's memory. |

Notes:

- The administrator credentials are applied on every GeoServer start, so
  `.env` is the place to change them. The image regenerates the default user
  and role files from `.env` when it starts, so users and roles created in the
  web UI in the default user group service are lost on restart. For
  additional accounts, configure a separate user group service or an external
  authentication provider.
- If you change `DOMAIN`, run `./scripts/init-cert.sh` again to obtain a
  certificate for the new name, then `docker compose up -d`.
- Settings that are not exposed as variables live in
  `nginx/templates/default.conf.template` (for example
  `client_max_body_size`) and `docker-compose.yml`.

## Backups and restore

`scripts/backup.sh` writes a timestamped archive of the GeoServer data
directory volume, for example `backups/geoserver-data-20260101T023000Z.tar.gz`,
checks its integrity, and deletes archives older than `BACKUP_RETENTION_DAYS`.
The data directory holds workspaces, stores, layers, styles and security
settings, plus any raster or vector files you copied into it. The tile cache
(`gwc/`) and `temp/` are excluded because GeoServer regenerates them. Data in
external databases such as PostGIS is not included; back it up separately.

```bash
./scripts/backup.sh
```

Schedule a nightly backup with cron (`sudo crontab -e`), adjusting the path to
your checkout:

```cron
30 2 * * * /opt/geoserver-nginx-deployment/scripts/backup.sh >> /var/log/geoserver-backup.log 2>&1
```

Copy the archives off the server (object storage, another host) so that a lost
VM does not take the backups with it.

To restore an archive:

```bash
./scripts/restore.sh backups/geoserver-data-20260101T023000Z.tar.gz
```

The script verifies the archive, takes a safety backup of the current data
directory, stops GeoServer, replaces the data directory, starts GeoServer
again and waits until it is healthy. Pass `--yes` to skip the confirmation
prompt. NGINX answers with `502 Bad Gateway` while GeoServer is down.

## Certificate renewal

Renewal needs no manual action:

- The `certbot` service runs `certbot renew` every 12 hours. certbot renews a
  certificate once it is close to expiry, using the webroot challenge
  configured by `init-cert.sh`.
- NGINX reloads its configuration every 6 hours and picks up renewed
  certificates without dropping connections.
- The `certbot` healthcheck turns `unhealthy` when the certificate expires in
  less than 7 days, which means renewal has been failing for weeks. Monitor
  `docker compose ps` or the container health status.

Useful commands:

```bash
docker compose exec certbot certbot certificates           # show expiry dates
docker compose exec certbot certbot renew --dry-run        # test renewal end to end
docker compose exec nginx nginx -s reload                  # load a renewed certificate now
```

## Security notes

- **Single entry point.** Only NGINX publishes ports (80 and 443). GeoServer
  has no host port and is reachable only over the internal `backend` network,
  so every request goes through TLS and the proxy. Port 80 serves ACME
  challenges and redirects everything else to HTTPS.
- **TLS.** TLS 1.2 and 1.3 only, with the Mozilla "intermediate" cipher list
  and session tickets disabled. HSTS is set for one year. `includeSubDomains`
  is left out so other hosts under the same domain are not forced to HTTPS.
- **Response headers.** `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: SAMEORIGIN` and
  `Referrer-Policy: strict-origin-when-cross-origin` are added by NGINX.
  GeoServer's own copies are removed to avoid duplicates, and its
  Content-Security-Policy is passed through. The NGINX version is not
  disclosed.
- **Cookies and redirects.** Tomcat only sees plain HTTP behind the proxy, so
  NGINX marks its session cookie `Secure; SameSite=Lax` and rewrites absolute
  `http://` redirects to `https://`.
- **Forwarded headers.** NGINX sets `Host`, `X-Forwarded-Proto`,
  `X-Forwarded-Host` and `X-Forwarded-Port`, and overwrites
  `X-Forwarded-For` with the client address rather than appending to it, so
  clients cannot inject addresses.
- **Proxy base URL and CSRF.** `PROXY_BASE_URL` and `GEOSERVER_CSRF_WHITELIST`
  are set from `DOMAIN`, so capabilities documents and the web UI use the
  public HTTPS URL and form posts from the public domain are accepted.
- **Credentials.** The administrator account comes from `.env`, which git
  ignores. A wrapper around the image's entrypoint refuses to start GeoServer
  with a missing, default or short password. Keep `.env` readable only by its
  owner (`chmod 600 .env`).
- **Least privilege.** Tomcat runs as an unprivileged user inside the
  container (`RUN_UNPRIVILEGED=true`), the demo data is not installed, and the
  certificate and template mounts are read-only in NGINX.
- **Pinned images.** All images use explicit version tags, so a deployment
  does not change on its own. To update, take a backup, change the tag in
  `docker-compose.yml`, then run `docker compose pull && docker compose up -d`.
- **Outbound traffic.** The `backend` network is not marked `internal`, so
  GeoServer can reach remote WMS/WFS services and databases. If it does not
  need to, set `internal: true` on the network and attach NGINX to a second
  network for its published ports.
- **Not covered here.** Host-level hardening is the operator's job: SSH keys
  only, automatic security updates, and a host firewall that allows only SSH,
  80 and 443. Docker-published ports bypass `ufw` rules, which is why only
  NGINX publishes any.

## Troubleshooting

**`init-cert.sh` reports that the domain is not reachable.**
Check that DNS points at this server (`dig +short DOMAIN` should print the
server's public IP) and that ports 80 and 443 are open both on the host and in
the provider's firewall or security group. New DNS records can take a few
minutes to propagate.

**certbot fails with a rate-limit error.**
Let's Encrypt limits repeated failures and duplicate certificates. Test with
`./scripts/init-cert.sh --staging`, then use `--force` once it works.

**NGINX keeps restarting with `cannot load certificate`.**
No certificate exists yet for `DOMAIN`, for example after changing `DOMAIN`.
Run `./scripts/init-cert.sh`.

**GeoServer exits immediately.**
Run `docker compose logs geoserver`. A line starting with `FATAL:` explains
which credential rule in `.env` failed.

**`502 Bad Gateway`.**
GeoServer is not running or is still starting. `docker compose ps` shows
`health: starting` for up to three minutes after a start. If it does not
become healthy, check `docker compose logs geoserver` and memory usage; raise
the server's RAM or adjust `GEOSERVER_JAVA_OPTS`.

**`413 Request Entity Too Large` on upload.**
Raise `client_max_body_size` in `nginx/templates/default.conf.template` and run
`docker compose up -d --force-recreate nginx`.

**Links in capabilities documents use the wrong host.**
They are built from `DOMAIN`. Correct it in `.env` and run
`docker compose up -d`.

**`permission denied` when running a script or `docker`.**
Run as root or add your user to the `docker` group and log in again. If the
scripts lost their executable bit, run `chmod +x scripts/*.sh`.

**Logs.**
`docker compose logs -f nginx` (or `geoserver`, `certbot`). Container logs are
rotated at 10 MB, keeping 5 files per container.

## License and credits

Released under the MIT License.

- [GeoServer](https://geoserver.org/) and the
  [official GeoServer Docker image](https://github.com/geoserver/docker),
  maintained by the GeoServer project and OSGeo.
- [Kartoza](https://kartoza.com/), whose
  [docker-geoserver](https://github.com/kartoza/docker-geoserver) project is
  credited in the official image for its credential handling.
- [NGINX](https://nginx.org/) and [Certbot](https://certbot.eff.org/) by the
  EFF, with certificates from [Let's Encrypt](https://letsencrypt.org/).
