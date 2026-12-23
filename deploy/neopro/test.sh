#!/usr/bin/env bash
# Runs claper-update.sh against stubbed docker and curl commands.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fail() { echo "FAIL: $*"; exit 1; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/app"
  printf 'services:\n  app:\n    image: ghcr.io/progideo/claper:3.3.0-neopro.8\n  db:\n    image: postgres:16-alpine\n' > "$T/app/compose.yaml"
  cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >> "$T/calls"
case "$*" in
  "compose ps -q db") echo dbid ;;
  inspect*) echo healthy ;;
  "compose exec"*) echo dump ;;
esac
STUB
  cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *api.github.com*) echo "{\"tag_name\": \"v$LATEST\"}" ;;
  *) if grep -q "claper:$BROKEN" "$T/app/compose.yaml"; then printf 500; else printf 200; fi ;;
esac
STUB
  chmod +x "$T/bin/docker" "$T/bin/curl"
  export T PATH="$T/bin:$PATH" CLAPER_DIR="$T/app" CLAPER_LOCK_FILE="$T/lock" \
    CLAPER_BACKUP_DIR="$T/backups" CLAPER_WAIT_SECONDS=2 CLAPER_POLL_SECONDS=1 BROKEN=none
}
image() { grep -c "claper:$1" "$T/app/compose.yaml" || true; }
ORIG_PATH="$PATH"
run() { "$here/claper-update.sh" > "$T/out" 2>&1; }

setup; LATEST=3.3.0-neopro.9 run || fail "deploy exits non-zero: $(cat "$T/out")"
[ "$(image 3.3.0-neopro.9)" = 1 ] || fail "image not switched"
grep -q "OK, 3.3.0-neopro.9 is running" "$T/out" || fail "no success summary"
grep -q "postgres:16-alpine" "$T/app/compose.yaml" || fail "db image touched"
grep -q "docker pull ghcr.io/progideo/claper:3.3.0-neopro.9" "$T/calls" || fail "no pull"
[ -s "$T"/backups/auto-*/db.dump ] || fail "no backup"
: > "$T/calls"; LATEST=3.3.0-neopro.9 run || fail "up-to-date run fails"
grep -q "pull\|up -d" "$T/calls" && fail "second run should change nothing"
grep -q "nothing to do" "$T/out" || fail "no up-to-date message"
PATH="$ORIG_PATH"

setup; LATEST=3.3.0-neopro.7 run && fail "downgrade accepted"
[ "$(image 3.3.0-neopro.8)" = 1 ] || fail "downgraded"
grep -q "pull\|up -d" "$T/calls" && fail "downgrade touched docker"
PATH="$ORIG_PATH"

setup; LATEST='9.9.9; rm -rf /' run && fail "bad version accepted"
[ "$(image 3.3.0-neopro.8)" = 1 ] || fail "bad version changed compose"
PATH="$ORIG_PATH"

setup; export BROKEN=3.3.0-neopro.10
LATEST=3.3.0-neopro.10 run && fail "broken deploy reported success"
[ "$(image 3.3.0-neopro.8)" = 1 ] || fail "no rollback"
grep -q "rolled back to 3.3.0-neopro.8" "$T/out" || fail "rollback not reported"
PATH="$ORIG_PATH"

setup; "$here/claper-update.sh" 3.3.0-neopro.11 > "$T/out" 2>&1 || fail "explicit version fails"
[ "$(image 3.3.0-neopro.11)" = 1 ] || fail "explicit version not deployed"
cat "$T/out"
echo "all claper-update tests passed"
