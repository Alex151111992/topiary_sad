#!/usr/bin/env bash
# Принудительная команда для SSH-ключа CI (authorized_keys: command="...",restrict).
# Ключ CI не даёт shell: разрешена только команда `deploy <sha>`.
#
# stdin: первая строка — "<github-user> <ghcr-token>" (короткоживущий GITHUB_TOKEN),
#        дальше — tar.gz каталога deploy/ из репозитория.
set -Eeuo pipefail

# Тело в блоке { }: bash разбирает его целиком до запуска, поэтому
# обновление этого файла посреди выполнения безопасно.
{
readonly DEPLOY_DIR="${DEPLOY_DIR:-/opt/topiary}"
read -r cmd tag extra <<<"${SSH_ORIGINAL_COMMAND:-}"
if [[ "$cmd" != "deploy" || ! "$tag" =~ ^[0-9a-f]{40}$ || -n "${extra:-}" ]]; then
  echo "команда запрещена" >&2
  exit 1
fi

IFS=' ' read -r ghcr_user ghcr_token
[[ -n "$ghcr_user" && -n "$ghcr_token" ]] || { echo "нет учётных данных реестра" >&2; exit 1; }

staging="$(mktemp -d)"
# shellcheck disable=SC2329 # вызывается через trap
cleanup() { rm -rf "$staging"; docker logout ghcr.io >/dev/null 2>&1 || true; }
trap cleanup EXIT

tar -xzf - -C "$staging" --no-same-owner --no-same-permissions

# Обновляем только файлы конфигурации стека. .env, release.env и данные не трогаем.
for path in compose.yaml caddy redis vault scripts; do
  [[ -e "$staging/$path" ]] || { echo "в архиве нет $path" >&2; exit 1; }
done
install -m 0644 "$staging/compose.yaml" "$DEPLOY_DIR/compose.yaml"
for dir in caddy redis vault; do
  mkdir -p "$DEPLOY_DIR/$dir"
  cp -R "$staging/$dir/." "$DEPLOY_DIR/$dir/"
done
# Скрипты (включая этот) обновляются, но новая версия ci-entry применится со следующего деплоя.
install -d "$DEPLOY_DIR/scripts"
install -m 0755 "$staging"/scripts/*.sh "$DEPLOY_DIR/scripts/"

printf '%s' "$ghcr_token" | docker login ghcr.io -u "$ghcr_user" --password-stdin >/dev/null
"$DEPLOY_DIR/scripts/deploy.sh" "$tag"
exit
}
