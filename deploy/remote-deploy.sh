#!/usr/bin/env bash
# Runs ON THE HOSTING over SSH. Publishes a build artifact into the document root.
#
#   remote-deploy.sh plan     <artifact.tar.gz> [htaccess-env.conf]   show changes, touch nothing
#   remote-deploy.sh deploy   <artifact.tar.gz> [htaccess-env.conf]   back up, then publish
#   remote-deploy.sh rollback                                         undo the last deploy (files only)
#   remote-deploy.sh status
#   remote-deploy.sh backup-db                                        copy of the database (for cron)
#
# Environment:
#   DOCROOT       absolute path of the site root (where index.html lives)       required
#   DEPLOY_HOME   absolute path outside DOCROOT for releases/backups/state      required
#   AUTH_DB_PATH  absolute path of accounts.sqlite, backed up before deploy      optional
#   PHP_BIN       PHP CLI for the database copy when sqlite3 is missing, default php
#   KEEP_RELEASES / KEEP_BACKUPS / KEEP_DB_BACKUPS   retention, default 5 / 10 / 14
#
# Policy:
#   * Only files listed in the artifact MANIFEST are managed. Files the pipeline never
#     shipped (hosting files, .well-known, user uploads) are never touched.
#   * image/ holds content originals: existing files there are never overwritten or deleted.
#   * The database is backed up, never restored automatically (it holds live orders/accounts).
set -euo pipefail
umask 022

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo "==> $*"; }

cmd=${1:-}
[[ -n ${DOCROOT:-} && -n ${DEPLOY_HOME:-} ]] || die "DOCROOT and DEPLOY_HOME must be set"
[[ $DOCROOT == /* && $DEPLOY_HOME == /* ]] || die "DOCROOT and DEPLOY_HOME must be absolute"
[[ -d $DOCROOT ]] || die "DOCROOT $DOCROOT does not exist"
DOCROOT=$(cd "$DOCROOT" && pwd -P)
mkdir -p "$DEPLOY_HOME"/{releases,backups,state}
DEPLOY_HOME=$(cd "$DEPLOY_HOME" && pwd -P)
case "$DEPLOY_HOME/" in "$DOCROOT/"*) die "DEPLOY_HOME must be outside DOCROOT (it would be public)";; esac
case "$DOCROOT/" in "$DEPLOY_HOME/"*) die "DOCROOT must not be inside DEPLOY_HOME";; esac
KEEP_RELEASES=${KEEP_RELEASES:-5}
KEEP_BACKUPS=${KEEP_BACKUPS:-10}
KEEP_DB_BACKUPS=${KEEP_DB_BACKUPS:-14}
STATE=$DEPLOY_HOME/state

lock() {
  mkdir "$DEPLOY_HOME/.lock" 2>/dev/null ||
    die "another deploy is running (remove $DEPLOY_HOME/.lock only if you are sure it is stale)"
  trap 'rmdir "$DEPLOY_HOME/.lock" 2>/dev/null || true' EXIT
}

safe_path() { # relative, no traversal, no control chars
  [[ -n $1 && $1 != /* && $1 != -* && ! $1 =~ (^|/)\.\.(/|$) && ! $1 =~ [[:cntrl:]] ]]
}

state_get() {
  if [[ -f $STATE/$1 ]]; then cat "$STATE/$1"; fi
}

extract_release() { # <tarball> -> prints release dir
  local tarball=$1 tmp rev dir
  [[ -f $tarball ]] || die "artifact $tarball not found"
  tmp=$(mktemp -d "$DEPLOY_HOME/releases/.incoming.XXXXXX")
  tar -C "$tmp" -xzf "$tarball" --no-same-owner
  [[ -f $tmp/MANIFEST && -f $tmp/SHA256SUMS && -f $tmp/REVISION && -d $tmp/site ]] || die "artifact is incomplete"
  (cd "$tmp/site" && sha256sum --check --quiet --strict ../SHA256SUMS) || die "artifact checksum mismatch"
  diff <(cd "$tmp/site" && LC_ALL=C find . -type f | sed 's|^\./||' | LC_ALL=C sort) "$tmp/MANIFEST" >/dev/null ||
    die "artifact contains files missing from MANIFEST"
  while IFS= read -r f; do safe_path "$f" || die "unsafe path in MANIFEST: $f"; done < "$tmp/MANIFEST"
  rev=$(head -c 40 "$tmp/REVISION")
  [[ $rev =~ ^[0-9a-f]{7,40}$ ]] || die "bad REVISION"
  dir=$DEPLOY_HOME/releases/$(date -u +%Y%m%dT%H%M%SZ)-${rev:0:7}
  mv "$tmp" "$dir"
  echo "$dir"
}

apply_env_block() { # <release> <conf>: prepend managed SetEnv lines to the release's .htaccess
  local rel=$1 conf=$2 ht=$1/site/.htaccess
  [[ -n $conf ]] || return 0
  [[ -f $conf ]] || die "env config $conf not found"
  grep -qvE '^(SetEnv [A-Z_]+ "[^"\\]*"|php_value [a-z_.]+ [A-Za-z0-9]+)$' "$conf" && die "env config may only contain SetEnv/php_value lines"
  { echo "# BEGIN managed by CI: environment"; cat "$conf"; echo "# END managed by CI"; cat "$ht"; } > "$ht.new"
  mv "$ht.new" "$ht"
  chmod 644 "$ht"
}

compute_plan() { # <release> -> writes $PLAN/{new,prev,remove,update,add}
  local rel=$1 f
  cp "$rel/MANIFEST" "$PLAN/new"
  if [[ -f $STATE/current.MANIFEST ]]; then cp "$STATE/current.MANIFEST" "$PLAN/prev"; else : > "$PLAN/prev"; fi
  # Stale files: shipped before, gone now. image/ is content and never deleted.
  LC_ALL=C comm -23 "$PLAN/prev" "$PLAN/new" | grep -v '^image/' > "$PLAN/remove" || true
  : > "$PLAN/update"; : > "$PLAN/add"
  while IFS= read -r f; do
    if [[ -e $DOCROOT/$f ]]; then
      [[ $f == image/* ]] && continue                       # kept as is
      cmp -s "$rel/site/$f" "$DOCROOT/$f" || echo "$f" >> "$PLAN/update"
    else
      echo "$f" >> "$PLAN/add"
    fi
  done < "$PLAN/new"
}

print_plan() {
  local rel=$1
  log "release   $(cat "$rel/REVISION")"
  log "current   $(state_get current.REVISION || true)"
  log "changed   $(wc -l < "$PLAN/update") file(s)"; sed 's/^/    ~ /' "$PLAN/update"
  log "added     $(wc -l < "$PLAN/add") file(s)";    sed 's/^/    + /' "$PLAN/add"
  log "removed   $(wc -l < "$PLAN/remove") file(s)"; sed 's/^/    - /' "$PLAN/remove"
  if [[ ! -f $STATE/current.MANIFEST ]]; then
    log "first pipeline deploy: files not in the artifact stay untouched"
  fi
}

htaccess_settings() { # <file>: names set by SetEnv/PassEnv/php_value/php_flag/php_admin_*
  [[ -f $1 ]] || return 0
  grep -iE '^[[:space:]]*(SetEnv|PassEnv|php_value|php_flag|php_admin_value|php_admin_flag)[[:space:]]' "$1" |
    awk '{print tolower($1) " " $2}' | LC_ALL=C sort -u
}

guard_htaccess() { # <release>: refuse to silently drop server settings kept in .htaccess
  local lost
  lost=$(LC_ALL=C comm -23 <(htaccess_settings "$DOCROOT/.htaccess") <(htaccess_settings "$1/site/.htaccess"))
  [[ -z $lost ]] && return 0
  echo "ERROR: the live .htaccess sets values the new one does not:" >&2
  while IFS= read -r l; do echo "    $l"; done <<< "$lost" >&2
  echo "Losing AUTH_DB_PATH would switch the site to an empty database. Either set MANAGE_PHP_ENV=true" >&2
  echo "with the same values in the GitHub Environment, or move them to the hosting panel first." >&2
  return 1
}

copy_db() { # <dest>: consistent online copy of the SQLite database
  local dest=$1
  if command -v sqlite3 >/dev/null; then
    sqlite3 "$AUTH_DB_PATH" ".backup '$dest'"
  else
    # shellcheck disable=SC2016  # PHP code, not shell
    "${PHP_BIN:-php}" -r '$db=new PDO("sqlite:".$argv[1]); $db->exec("PRAGMA busy_timeout=5000"); $db->exec("VACUUM INTO ".$db->quote($argv[2]));' \
      "$AUTH_DB_PATH" "$dest"
  fi
  chmod 600 "$dest"
}

backup() { # <release> -> prints backup dir
  local rel=$1 b list f
  b=$DEPLOY_HOME/backups/$(basename "$rel")
  mkdir -p "$b"
  list=$(mktemp)
  # Everything this deploy overwrites or deletes.
  cat "$PLAN/update" "$PLAN/remove" | LC_ALL=C sort -u | while IFS= read -r f; do
    if [[ -f $DOCROOT/$f ]]; then printf '%s\0' "$f"; fi
  done > "$list"
  tar -C "$DOCROOT" --null -T "$list" -czf "$b/files.tar.gz"
  rm -f "$list"
  cp "$PLAN/add" "$b/added.list"
  cp "$PLAN/prev" "$b/prev.MANIFEST"
  state_get current.REVISION > "$b/prev.REVISION"
  state_get current.BACKUP > "$b/prev.BACKUP"

  if [[ -n ${AUTH_DB_PATH:-} && -f $AUTH_DB_PATH ]]; then
    copy_db "$b/accounts.sqlite"
  elif [[ -n ${AUTH_DB_PATH:-} ]]; then
    echo "note: $AUTH_DB_PATH does not exist yet, no DB backup" >&2
  fi
  echo "$b"
}

publish() { # <release>
  local src=$1/site f d
  if command -v rsync >/dev/null; then
    rsync -rt --chmod=D755,F644 --delay-updates --exclude=/image/ "$src/" "$DOCROOT/"
    if [[ -d $src/image ]]; then
      mkdir -p "$DOCROOT/image"
      rsync -rt --chmod=D755,F644 --ignore-existing "$src/image/" "$DOCROOT/image/"
    fi
  else
    (cd "$src" && tar --exclude=./image -cf - .) | tar -C "$DOCROOT" -xf - --no-same-owner
    while IFS= read -r f; do
      [[ $f == image/* && ! -e $DOCROOT/$f ]] || continue
      mkdir -p "$DOCROOT/$(dirname "$f")"; cp "$src/$f" "$DOCROOT/$f"
    done < "$1/MANIFEST"
  fi
  while IFS= read -r f; do
    safe_path "$f" || die "unsafe path: $f"
    if [[ -f $DOCROOT/$f ]]; then rm -f -- "$DOCROOT/$f"; fi
    d=$(dirname "$f")
    while [[ $d != . ]]; do rmdir -- "$DOCROOT/$d" 2>/dev/null || break; d=$(dirname "$d"); done
  done < "$PLAN/remove"
}

restore_files() { # <backup dir>: undo a (possibly partial) publish
  local b=$1 f
  while IFS= read -r f; do
    safe_path "$f" || continue
    [[ $f == image/* ]] && continue   # content: an uploaded original may already be in use
    rm -f -- "$DOCROOT/$f" || true
  done < "$b/added.list"
  tar -C "$DOCROOT" -xzf "$b/files.tar.gz" --no-same-owner
}

prune() {
  local dir=$1 keep=$2
  find "$dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%f\n' | LC_ALL=C sort -r |
    tail -n +"$((keep + 1))" | while IFS= read -r old; do rm -rf -- "${dir:?}/$old"; done
}

case $cmd in
  plan|deploy)
    tarball=${2:?artifact path required}; envconf=${3:-}
    lock
    PLAN=$(mktemp -d); trap 'rm -rf "$PLAN"; rmdir "$DEPLOY_HOME/.lock" 2>/dev/null || true' EXIT
    rel=$(extract_release "$tarball")
    apply_env_block "$rel" "$envconf"
    compute_plan "$rel"
    print_plan "$rel"
    if ! guard_htaccess "$rel"; then rm -rf -- "$rel"; exit 1; fi
    if [[ $cmd == plan ]]; then rm -rf -- "$rel"; log "plan only, nothing changed"; exit 0; fi

    b=$(backup "$rel"); log "backup    $b"
    set -E
    trap 'trap - ERR; echo "ERROR: publish failed, restoring files from $b" >&2; restore_files "$b" || echo "RESTORE INCOMPLETE: some files could not be written (see errors above); backup: $b" >&2' ERR
    publish "$rel"
    trap - ERR
    cp "$rel/MANIFEST" "$STATE/current.MANIFEST"
    cp "$rel/REVISION" "$STATE/current.REVISION"
    echo "$b" > "$STATE/current.BACKUP"
    printf '%s deploy %s backup=%s\n' "$(date -u +%FT%TZ)" "$(cat "$rel/REVISION")" "$b" >> "$STATE/history.log"
    # Stable copy of this script for cron jobs (backup-db).
    mkdir -p "$DEPLOY_HOME/bin"; cp "$0" "$DEPLOY_HOME/bin/remote-deploy.sh"; chmod 700 "$DEPLOY_HOME/bin/remote-deploy.sh"
    prune "$DEPLOY_HOME/releases" "$KEEP_RELEASES"
    prune "$DEPLOY_HOME/backups" "$KEEP_BACKUPS"
    log "deployed  $(cat "$rel/REVISION")"
    ;;
  rollback)
    lock
    b=$(state_get current.BACKUP)
    [[ -n $b && -d $b ]] || die "nothing to roll back (no backup of the last deploy)"
    [[ ! -e $b/ROLLED_BACK ]] || die "last deploy was already rolled back"
    restore_files "$b"
    if [[ -s $b/prev.MANIFEST ]]; then cp "$b/prev.MANIFEST" "$STATE/current.MANIFEST"; else rm -f "$STATE/current.MANIFEST"; fi
    cp "$b/prev.REVISION" "$STATE/current.REVISION"
    cp "$b/prev.BACKUP" "$STATE/current.BACKUP"
    date -u +%FT%TZ > "$b/ROLLED_BACK"
    printf '%s rollback to %s from backup=%s\n' "$(date -u +%FT%TZ)" "$(cat "$b/prev.REVISION")" "$b" >> "$STATE/history.log"
    log "files restored to revision '$(cat "$b/prev.REVISION")'"
    if [[ -f $b/accounts.sqlite ]]; then
      log "database NOT restored. Pre-deploy copy: $b/accounts.sqlite (restore by hand only if needed, new orders/accounts would be lost)"
    fi
    ;;
  backup-db)
    [[ -n ${AUTH_DB_PATH:-} && -f $AUTH_DB_PATH ]] || die "AUTH_DB_PATH is not set or the database does not exist"
    mkdir -p "$DEPLOY_HOME/db-backups"; chmod 700 "$DEPLOY_HOME/db-backups"
    dest=$DEPLOY_HOME/db-backups/accounts-$(date -u +%Y%m%dT%H%M%SZ).sqlite
    copy_db "$dest"
    find "$DEPLOY_HOME/db-backups" -maxdepth 1 -name 'accounts-*.sqlite' -printf '%f\n' | LC_ALL=C sort -r |
      tail -n +"$((KEEP_DB_BACKUPS + 1))" | while IFS= read -r old; do rm -f -- "$DEPLOY_HOME/db-backups/$old"; done
    log "database copied to $dest"
    ;;
  status)
    log "current revision: $(state_get current.REVISION)"
    log "last backup:      $(state_get current.BACKUP)"
    if [[ -f $STATE/history.log ]]; then tail -n 10 "$STATE/history.log"; fi
    ;;
  *) die "usage: $0 plan|deploy <artifact> [env.conf] | rollback | status | backup-db";;
esac
