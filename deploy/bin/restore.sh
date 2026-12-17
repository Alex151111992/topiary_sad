#!/usr/bin/env bash
# Restores accounts, catalog and photos from a backup archive.
#
#   restore.sh /srv/topiary/backups/topiary-20261217T010000Z.tar.gz
#
# The site is down (502) for the few seconds of the restore. A fresh backup of
# the current state is taken first, and the current data is moved aside inside
# the volume (.pre-restore-<time>/), not deleted.
set -euo pipefail

TOPIARY_HOME=${TOPIARY_HOME:-/srv/topiary}
log() { printf '[restore] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

archive=$(realpath -e "${1:?usage: restore.sh <backup.tar.gz>}")
[[ $(basename "$archive") =~ ^topiary-[0-9]{8}T[0-9]{6}Z\.tar\.gz$ ]] || die "not a topiary backup archive name"
cd "$TOPIARY_HOME"

if [[ -f $archive.sha256 ]]; then
	(cd "$(dirname "$archive")" && sha256sum -c --quiet "$(basename "$archive").sha256") || die "checksum mismatch"
else
	log "WARNING: no .sha256 next to the archive, checksum not verified"
fi

if [[ ${ASSUME_YES:-} != 1 ]]; then
	read -r -p "Restore $(basename "$archive") over the live site? Type 'restore' to continue: " answer
	[[ $answer == restore ]] || die "cancelled"
fi

if [[ -n $(docker compose ps -q app 2>/dev/null) ]]; then
	log "safety backup of the current state"
	docker compose run --rm -T backup || die "safety backup failed; nothing changed"
fi

log "stopping app"
docker compose stop app
restore_ok=true
docker compose run --rm -T --no-deps \
	-v "$archive:/restore/$(basename "$archive"):ro" \
	--entrypoint topiary-restore backup "/restore/$(basename "$archive")" || restore_ok=false

log "starting app"
docker compose up -d --wait --wait-timeout 120 app
$restore_ok || die "restore failed; the site runs on the previous data (see output above)"
log "done"
