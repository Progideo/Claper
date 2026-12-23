#!/usr/bin/env bash
# Pull-based deployment of the NeoPro Claper image.
#
# Run as root by claper-autodeploy.timer. It reads the latest GitHub release
# of the fork and, when that release is newer than the image named in
# compose.yaml, backs up the database, switches the image and checks that the
# application answers. A failed switch puts the previous image back.
#
# Nothing is sent to GitHub and no credential is needed: the repository and
# the image are public. The compose project, its .env and its volumes are
# never rewritten, apart from the image line of the app service.
set -euo pipefail

DIR="${CLAPER_DIR:-/opt/claper-neopro-pilot}"
REPO="${CLAPER_REPO:-Progideo/Claper}"
IMAGE="${CLAPER_IMAGE:-ghcr.io/progideo/claper}"
HEALTH_URL="${CLAPER_HEALTH_URL:-http://127.0.0.1:4000/}"
STATE_DIR="${CLAPER_STATE_DIR:-/var/lib/claper-autodeploy}"
BACKUP_DIR="${CLAPER_BACKUP_DIR:-/root/claper-backups}"
WAIT_SECONDS="${CLAPER_WAIT_SECONDS:-240}"
KEEP_BACKUPS="${CLAPER_KEEP_BACKUPS:-5}"
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+-neopro\.[0-9]+$'
COMPOSE_FILE="$DIR/compose.yaml"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "ERROR: $*"; exit 1; }
compose() { (cd "$DIR" && docker compose "$@"); }

image_line_count() {
  grep -cE "^[[:space:]]*image:[[:space:]]*[\"']?${IMAGE}:" "$COMPOSE_FILE" || true
}

current_version() {
  sed -nE "s#^[[:space:]]*image:[[:space:]]*[\"']?${IMAGE}:([^\"'[:space:]]+).*#\1#p" "$COMPOSE_FILE"
}

latest_version() {
  curl -fsS --max-time 20 -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/${REPO}/releases/latest" |
    sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v([^"]+)".*/\1/p' | head -n 1
}

set_image() {
  sed -E -i "s#^([[:space:]]*image:[[:space:]]*[\"']?)${IMAGE}:[^\"'[:space:]]+#\1${IMAGE}:$1#" "$COMPOSE_FILE"
}

wait_healthy() {
  local deadline=$((SECONDS + WAIT_SECONDS)) db health code
  while [ "$SECONDS" -lt "$deadline" ]; do
    db="$(compose ps -q db 2>/dev/null | head -n 1)"
    health="$(docker inspect -f '{{.State.Health.Status}}' "$db" 2>/dev/null || true)"
    if [ "$health" = "healthy" ]; then
      code="$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "$HEALTH_URL" || true)"
      case "$code" in 2??|3??) return 0 ;; esac
    fi
    sleep "${CLAPER_POLL_SECONDS:-5}"
  done
  return 1
}

backup() {
  local dest="$BACKUP_DIR/$1"
  mkdir -p "$dest"
  chmod 700 "$BACKUP_DIR" "$dest"
  compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > "$dest/db.dump"
  [ -s "$dest/db.dump" ] || die "database dump is empty, nothing changed"
  cp -p "$COMPOSE_FILE" "$dest/compose.yaml"
  # Keep the most recent backups made by this script only.
  find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'auto-*' | sort -r |
    tail -n +"$((KEEP_BACKUPS + 1))" | while read -r old; do rm -rf -- "$old"; done
}

main() {
  mkdir -p "$STATE_DIR"
  exec 9> "$STATE_DIR/lock"
  flock -n 9 || exit 0

  if [ -e "$STATE_DIR/hold" ]; then exit 0; fi
  [ -f "$COMPOSE_FILE" ] || die "$COMPOSE_FILE not found"
  [ "$(image_line_count)" = "1" ] || die "expected exactly one '${IMAGE}' image line in compose.yaml"

  local current latest
  current="$(current_version)"
  latest="${1:-$(latest_version)}"
  [[ "$latest" =~ $VERSION_RE ]] || die "latest release has no usable version: '${latest}'"
  [ "$latest" != "$current" ] || exit 0
  if [ "$(printf '%s\n%s\n' "$current" "$latest" | sort -V | tail -n 1)" != "$latest" ]; then
    exit 0 # never downgrade automatically
  fi
  if [ -f "$STATE_DIR/failed" ] && [ "$(cat "$STATE_DIR/failed")" = "$latest" ]; then
    exit 0 # this version already failed here; wait for a newer one
  fi

  log "Deploying ${latest} (current: ${current})"
  docker pull "${IMAGE}:${latest}" > /dev/null
  wait_healthy || die "the current version is not healthy, nothing changed"
  backup "auto-$(date -u +%Y%m%d-%H%M%S)-before-${latest}"
  cp -p "$COMPOSE_FILE" "$COMPOSE_FILE.previous"

  set_image "$latest"
  [ "$(current_version)" = "$latest" ] || { cp -p "$COMPOSE_FILE.previous" "$COMPOSE_FILE"; die "could not edit the image line"; }

  if compose up -d app > /dev/null 2>&1 && wait_healthy; then
    printf '%s\n' "$latest" > "$STATE_DIR/deployed"
    log "OK: ${latest} is running"
    return 0
  fi

  log "ERROR: ${latest} did not become healthy, going back to ${current}"
  printf '%s\n' "$latest" > "$STATE_DIR/failed"
  cp -p "$COMPOSE_FILE.previous" "$COMPOSE_FILE"
  compose up -d app > /dev/null 2>&1 || true
  if wait_healthy; then
    log "Rolled back to ${current}. If ${latest} migrated the database, the dump taken before the switch is in ${BACKUP_DIR}"
  else
    log "ERROR: ${current} is not healthy after the rollback, manual action needed"
  fi
  exit 1
}

main "$@"
