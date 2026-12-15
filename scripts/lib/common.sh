# Shared helpers for the scripts in scripts/. Source this file; do not run it.
# shellcheck shell=bash

# Run everything from the repository root so docker compose finds
# docker-compose.yml and .env regardless of the caller's working directory.
# CALLER_PWD keeps the original directory for resolving user-supplied paths.
# shellcheck disable=SC2034  # used by the scripts that source this file
CALLER_PWD="$PWD"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1

log() {
    printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

require_docker() {
    command -v docker >/dev/null 2>&1 || die "docker is not installed or not on PATH."
    docker compose version >/dev/null 2>&1 || die "the Docker Compose v2 plugin ('docker compose') is required."
}

# env_get KEY [DEFAULT]
# Prints the value of KEY. A variable already set in the environment wins
# (same precedence as docker compose); otherwise the last KEY=value line in
# .env is used. .env is parsed, never sourced, so secrets in it are not
# evaluated by the shell.
env_get() {
    local key="$1" default="${2-}" line value
    if [ -n "${!key+x}" ]; then
        printf '%s' "${!key}"
        return
    fi
    [ -f .env ] || die ".env not found in $REPO_ROOT; copy .env.example to .env and edit it."
    line="$(grep -E "^[[:space:]]*(export[[:space:]]+)?${key}=" .env | tail -n 1 || true)"
    if [ -z "$line" ]; then
        printf '%s' "$default"
        return
    fi
    value="${line#*=}"
    value="${value%$'\r'}"
    case "$value" in
        \"*\") value="${value#\"}"; value="${value%\"}" ;;
        \'*\') value="${value#\'}"; value="${value%\'}" ;;
    esac
    printf '%s' "$value"
}
