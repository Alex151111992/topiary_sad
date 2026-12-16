#!/usr/bin/env bash
# Заполнение секретов проекта в Vault. Значения вводятся с клавиатуры (без эха)
# и передаются в Vault через stdin — они не попадают в историю shell и в `ps`.
#
#   /opt/topiary/scripts/vault-put-secrets.sh            # создать недостающие
#   /opt/topiary/scripts/vault-put-secrets.sh telegram   # перезаписать один раздел
#
# Разделы: vk, telegram — вводятся вручную; postgres, redis — генерируются
# случайно и только если их ещё нет (пароль суперпользователя Postgres используется
# лишь при первой инициализации БД, его ротация — см. docs/SECRETS.md).
set -Eeuo pipefail

readonly DEPLOY_DIR="${DEPLOY_DIR:-/opt/topiary}"
readonly ONLY="${1:-}"
cd "$DEPLOY_DIR"
set -a
# shellcheck disable=SC1091
source .env
set +a

read -rsp "Vault token: " VAULT_TOKEN; echo
export VAULT_TOKEN
v() { docker compose --env-file .env exec -T -e VAULT_TOKEN vault vault "$@"; }
exists() { v kv get -format=json "topiary/$1" >/dev/null 2>&1; }
# Раздел заполняется, если его явно запросили, или (без аргумента) если его ещё нет.
want() {
  if [[ -n "$ONLY" ]]; then [[ "$ONLY" == "$1" ]]; return; fi
  if exists "$1"; then return 1; fi
}
put_json() { v kv put "topiary/$1" - >/dev/null; echo "записано: topiary/$1"; }
gen_password() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 40; }

if want vk; then
  read -rp "VK ID: ID приложения (цифры): " vk_id
  default_uri="https://${SITE_DOMAIN}/api/auth/vk/callback"
  read -rp "VK ID: адрес возврата [$default_uri]: " vk_uri
  vk_uri="${vk_uri:-$default_uri}"
  [[ "$vk_id" =~ ^[1-9][0-9]*$ ]] || { echo "ID приложения — только цифры" >&2; exit 1; }
  [[ "$vk_uri" =~ ^https://[A-Za-z0-9.-]+/api/auth/vk/callback$ ]] || { echo "адрес возврата должен быть https://<домен>/api/auth/vk/callback" >&2; exit 1; }
  printf '{"client_id":"%s","redirect_uri":"%s"}' "$vk_id" "$vk_uri" | put_json vk
fi

if want telegram; then
  read -rsp "Telegram: токен бота: " tg_token; echo
  read -rp "Telegram: chat_id получателя заявок: " tg_chat
  [[ "$tg_token" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]] || { echo "неверный формат токена бота" >&2; exit 1; }
  [[ "$tg_chat" =~ ^-?[0-9]+$ ]] || { echo "chat_id — целое число" >&2; exit 1; }
  printf '{"bot_token":"%s","chat_id":"%s"}' "$tg_token" "$tg_chat" | put_json telegram
  unset tg_token
fi

if [[ "$ONLY" != "postgres" ]] && want postgres; then
  printf '{"admin_password":"%s","app_password":"%s"}' "$(gen_password)" "$(gen_password)" | put_json postgres
elif [[ "$ONLY" == "postgres" ]]; then
  echo "postgres перезаписывать этим скриптом нельзя — см. ротацию в docs/SECRETS.md" >&2
  exit 1
fi

if want redis; then
  printf '{"password":"%s"}' "$(gen_password)" | put_json redis
  [[ "$ONLY" == "redis" ]] && echo "Перезапустите стек: scripts/deploy.sh <текущий sha> (или restart redis app worker)"
fi

unset VAULT_TOKEN
