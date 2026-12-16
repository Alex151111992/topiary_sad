#!/usr/bin/env bash
# Обновление стека на сервере до указанной версии образов (git SHA).
# Вызывается из CI через scripts/ci-entry.sh или вручную:
#   /opt/topiary/scripts/deploy.sh <40-символьный git sha>
#
# Порядок: pull образов -> миграции -> up --wait -> при ошибке откат на прошлую версию.
set -Eeuo pipefail

readonly DEPLOY_DIR="${DEPLOY_DIR:-/opt/topiary}"
readonly RELEASE_FILE="$DEPLOY_DIR/release.env"
readonly NEW_TAG="${1:-}"

log() { printf '%s deploy: %s\n' "$(date -u +%FT%TZ)" "$*"; }
die() { log "ОШИБКА: $*"; exit 1; }

[[ "$NEW_TAG" =~ ^[0-9a-f]{40}$ ]] || die "ожидается git sha из 40 hex-символов"
[[ -f "$DEPLOY_DIR/.env" ]] || die "нет $DEPLOY_DIR/.env (см. deploy/.env.example)"
cd "$DEPLOY_DIR"

# Один деплой за раз.
exec 9>"$DEPLOY_DIR/.deploy.lock"
flock -n 9 || die "уже идёт другой деплой"

compose() { docker compose --env-file .env --env-file "$RELEASE_FILE" "$@"; }

PREV_TAG=""
if [[ -f "$RELEASE_FILE" ]]; then
  PREV_TAG="$(sed -n 's/^IMAGE_TAG=\([0-9a-f]\{40\}\)$/\1/p' "$RELEASE_FILE")"
fi

write_release() { printf 'IMAGE_TAG=%s\n' "$1" > "$RELEASE_FILE.tmp" && mv "$RELEASE_FILE.tmp" "$RELEASE_FILE"; }

rollback() {
  if [[ -z "$PREV_TAG" ]]; then
    log "предыдущей версии нет, откатываться некуда"
    return
  fi
  log "откат на $PREV_TAG"
  write_release "$PREV_TAG"
  compose up -d --wait --wait-timeout 180 web app worker \
    || log "ОТКАТ НЕ УДАЛСЯ — нужна ручная проверка: docker compose ps / logs"
}

log "версия: ${PREV_TAG:-нет} -> $NEW_TAG"
write_release "$NEW_TAG"

if ! compose pull --quiet web app; then
  write_release "${PREV_TAG:-$NEW_TAG}"
  die "не удалось скачать образы $NEW_TAG"
fi

# Миграции — до переключения трафика. Они должны быть обратно совместимыми
# (expand/contract), чтобы откат app на прошлую версию работал со схемой.
if ! compose run --rm -T migrate; then
  write_release "${PREV_TAG:-$NEW_TAG}"
  die "миграции не применены, версия не переключена"
fi

if ! compose up -d --wait --wait-timeout 180 --remove-orphans; then
  log "новая версия не прошла healthcheck"
  compose ps || true
  compose logs --tail=50 app worker web || true
  rollback
  exit 1
fi

log "развёрнуто $NEW_TAG"
compose ps
# Чистим старые образы, оставляя кэш последней недели для быстрого отката.
docker image prune -af --filter "until=168h" >/dev/null || true
