#!/usr/bin/env bash
# Первичная настройка Vault (один раз, после `vault operator init` и unseal).
# Запускать на сервере от root:  sudo /opt/topiary/scripts/vault-bootstrap.sh
#
# Делает: KV v2 по пути topiary/, аудит в stdout, политику topiary-agent,
# AppRole с привязкой к подсети backend, кладёт role_id/secret_id для Vault Agent.
# Идемпотентен: повторный запуск выпускает новый secret_id (ротация).
set -Eeuo pipefail

readonly DEPLOY_DIR="${DEPLOY_DIR:-/opt/topiary}"
readonly BACKEND_CIDR="172.30.10.0/24"   # должен совпадать с networks.backend в compose.yaml
readonly VAULT_UID=100 VAULT_GID=1000     # пользователь vault в образе hashicorp/vault

[[ $EUID -eq 0 ]] || { echo "запустите через sudo" >&2; exit 1; }
cd "$DEPLOY_DIR"
set -a
# shellcheck disable=SC1091
source .env
set +a
: "${VAULT_AGENT_CREDENTIALS_DIR:?задайте в .env}"

read -rsp "Vault token (root или с правами администратора): " VAULT_TOKEN; echo
export VAULT_TOKEN
v() { docker compose --env-file .env exec -T -e VAULT_TOKEN vault vault "$@"; }

v status >/dev/null || { echo "Vault недоступен или запечатан (sealed)" >&2; exit 1; }

if ! grep -q '"topiary/"' <<<"$(v secrets list -format=json)"; then
  v secrets enable -path=topiary -version=2 -description="Топиарий Сад" kv
fi
if ! grep -q '"file/"' <<<"$(v audit list -format=json 2>/dev/null || true)"; then
  # Журнал всех обращений к Vault (значения секретов в нём хешируются).
  v audit enable file file_path=stdout
fi
if ! grep -q '"approle/"' <<<"$(v auth list -format=json)"; then
  v auth enable approle
fi

v policy write topiary-agent /vault/policies/topiary-agent.hcl
v write auth/approle/role/topiary-agent \
  token_policies=topiary-agent \
  token_ttl=1h token_max_ttl=4h \
  token_bound_cidrs="$BACKEND_CIDR" \
  secret_id_bound_cidrs="$BACKEND_CIDR" \
  secret_id_ttl=0 secret_id_num_uses=0 >/dev/null

role_id="$(v read -field=role_id auth/approle/role/topiary-agent/role-id)"
secret_id="$(v write -f -field=secret_id auth/approle/role/topiary-agent/secret-id)"

umask 077
install -d -m 0750 -o "$VAULT_UID" -g "$VAULT_GID" "$VAULT_AGENT_CREDENTIALS_DIR"
for name in role_id secret_id; do
  tmp="$(mktemp "$VAULT_AGENT_CREDENTIALS_DIR/.$name.XXXXXX")"
  printf '%s' "${!name}" > "$tmp"
  chown "$VAULT_UID:$VAULT_GID" "$tmp"
  chmod 0400 "$tmp"
  mv -f "$tmp" "$VAULT_AGENT_CREDENTIALS_DIR/$name"
done
unset role_id secret_id VAULT_TOKEN

echo "Готово. AppRole записан в $VAULT_AGENT_CREDENTIALS_DIR."
echo "Если Vault Agent уже запущен: docker compose --env-file .env --env-file release.env restart vault-agent"
echo "Старые secret_id отзываются через: vault list auth/approle/role/topiary-agent/secret-id"
