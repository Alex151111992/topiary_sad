#!/usr/bin/env bash
# Ежедневная резервная копия БД (cron/systemd timer на сервере):
#   15 3 * * * /opt/topiary/scripts/backup-postgres.sh >> /var/log/topiary-backup.log 2>&1
#
# Дамп содержит персональные данные (заявки): каталог доступен только владельцу.
# Копию нужно дополнительно шифровать и выносить за пределы сервера (см. docs/DEPLOY.md).
set -Eeuo pipefail

readonly DEPLOY_DIR="${DEPLOY_DIR:-/opt/topiary}"
readonly BACKUP_DIR="${BACKUP_DIR:-/var/backups/topiary}"
readonly KEEP_DAYS="${KEEP_DAYS:-14}"

umask 077
mkdir -p "$BACKUP_DIR"
cd "$DEPLOY_DIR"

file="$BACKUP_DIR/topiary-$(date -u +%Y%m%dT%H%M%SZ).dump"
docker compose --env-file .env --env-file release.env exec -T postgres \
  pg_dump -U postgres -d topiary --format=custom --no-owner > "$file.partial"
mv "$file.partial" "$file"

# Проверка, что дамп читается.
docker compose --env-file .env --env-file release.env exec -T postgres pg_restore --list < "$file" >/dev/null

find "$BACKUP_DIR" -name 'topiary-*.dump' -mtime "+$KEEP_DAYS" -delete
echo "$(date -u +%FT%TZ) backup ok: $file ($(du -h "$file" | cut -f1))"
