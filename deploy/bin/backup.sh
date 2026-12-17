#!/usr/bin/env bash
# Runs a backup now. Used by topiary-backup.service; safe to run by hand.
set -euo pipefail
cd "${TOPIARY_HOME:-/srv/topiary}"
exec docker compose run --rm -T backup
