# Развёртывание на VPS

Runbook для первичной установки и эксплуатации. Команды выполняются на сервере, если не сказано иначе.
Условные значения: домен `www.topiary-sad.ru`, пользователь деплоя `deploy`, каталог `/opt/topiary`.

## 0. Требования

- VPS с Ubuntu 24.04 LTS, от 2 vCPU / 2 ГБ RAM / 20 ГБ SSD.
- DNS: A-запись (и AAAA, если есть IPv6) для `SITE_DOMAIN` указывает на сервер.
  Без неё Caddy не получит сертификат. Стек обслуживает ровно один домен (`SITE_DOMAIN`, по
  текущему адресу возврата VK ID это `www.topiary-sad.ru`). Если нужен редирект с домена без `www`,
  добавьте в `Caddyfile` блок `topiary-sad.ru { redir https://www.topiary-sad.ru{uri} permanent }`
  и A-запись для него.
- Доступ к `ghcr.io` и `api.telegram.org` с сервера.

## 1. Подготовка сервера (один раз, под root)

```bash
# Docker Engine + compose plugin из официального репозитория Docker
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
  https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update && apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

# Брандмауэр: только SSH и веб
ufw allow OpenSSH && ufw allow 80/tcp && ufw allow 443/tcp && ufw allow 443/udp && ufw enable

# Пользователь деплоя и каталоги
adduser --disabled-password --gecos "" deploy
usermod -aG docker deploy
install -d -o deploy -g deploy -m 0750 /opt/topiary
```

> Членство в группе `docker` эквивалентно root на этом сервере. Поэтому SSH-ключ CI
> ограничен принудительной командой (шаг 4): через него нельзя получить shell.

Рекомендуется также: вход по SSH только по ключам (`PasswordAuthentication no`),
`unattended-upgrades` для патчей ОС, отключённый или зашифрованный swap (Vault работает
с `disable_mlock = true`).

## 2. Файлы стека и параметры

С рабочей машины скопировать каталог `deploy/` (первый раз вручную, дальше его обновляет CI):

```bash
scp -r deploy/compose.yaml deploy/.env.example deploy/caddy deploy/redis deploy/vault deploy/scripts \
  deploy@SERVER:/opt/topiary/
```

На сервере под `deploy`:

```bash
cd /opt/topiary
cp .env.example .env && chmod 0600 .env
nano .env    # SITE_DOMAIN, ACME_EMAIL, IMAGE_REGISTRY=ghcr.io/<owner>/<repo> (нижний регистр)
chmod 0755 scripts/*.sh
```

## 3. Vault: инициализация и секреты (один раз)

```bash
cd /opt/topiary
docker compose --env-file .env up -d vault

# Инициализация: 5 ключей распечатывания, нужно 3 любых.
docker compose --env-file .env exec vault vault operator init -key-shares=5 -key-threshold=3
```

**Ключи распечатывания (unseal keys) и root token показываются один раз.** Сохраните их
вне сервера (менеджер паролей владельца, разные люди/места для разных ключей). Без них
данные Vault восстановить невозможно.

```bash
# Распечатать: команда спросит ключ без эха, повторить 3 раза разными ключами
docker compose --env-file .env exec vault vault operator unseal

# KV, аудит, политика, AppRole для Vault Agent (спросит root token)
sudo /opt/topiary/scripts/vault-bootstrap.sh

# Секреты проекта: VK ID и Telegram вводятся вручную,
# пароли Postgres и Redis генерируются автоматически
/opt/topiary/scripts/vault-put-secrets.sh
```

После настройки отзовите root token. Для следующих административных работ временный root
token выпускается по ключам распечатывания (`vault operator generate-root`) и отзывается сразу после.

```bash
read -rsp "root token: " VAULT_TOKEN; export VAULT_TOKEN
docker compose --env-file .env exec -e VAULT_TOKEN vault vault token revoke -self
unset VAULT_TOKEN
```

## 4. Доступ для CI

1. Сгенерировать отдельный ключ деплоя (на рабочей машине):
   `ssh-keygen -t ed25519 -f topiary-deploy -C github-actions-deploy -N ""`
2. На сервере в `/home/deploy/.ssh/authorized_keys` добавить строку **с ограничением**:

   ```
   restrict,command="/opt/topiary/scripts/ci-entry.sh" ssh-ed25519 AAAA... github-actions-deploy
   ```

3. В GitHub: *Settings → Environments → New environment* `production`
   (по желанию — *Required reviewers* для ручного подтверждения деплоя).
4. В окружении `production`:
   - **Secrets**: `DEPLOY_SSH_KEY` — приватный ключ из п. 1;
     `DEPLOY_SSH_KNOWN_HOSTS` — вывод `ssh-keyscan -t ed25519 SERVER` (сверьте отпечаток с сервером!).
   - **Variables**: `DEPLOY_HOST`, `DEPLOY_USER=deploy`, `DEPLOY_PORT` (если не 22), `SITE_DOMAIN`.
5. Пакеты GHCR: если репозиторий приватный, образы тоже приватные — сервер получает
   короткоживущий токен на время деплоя, отдельной настройки не нужно.

## 5. Первый деплой

Запушить в `main` — пайплайн соберёт образы и выполнит деплой. Или вручную на сервере:

```bash
echo "<github-token-с-read:packages>" | docker login ghcr.io -u <github-user> --password-stdin
/opt/topiary/scripts/deploy.sh <40-символьный SHA коммита из main>
docker logout ghcr.io
```

Проверка: `https://SITE_DOMAIN/` открывается, форма заявки отправляет сообщение в Telegram,
кнопка «Войти через VK ID» ведёт на id.vk.ru (адрес возврата должен быть зарегистрирован в кабинете VK ID).

## Повседневные операции

Короткий алиас (под `deploy`): `alias dc='docker compose --env-file /opt/topiary/.env --env-file /opt/topiary/release.env -f /opt/topiary/compose.yaml'`

| Задача | Команда |
| --- | --- |
| Состояние | `dc ps` |
| Логи | `dc logs -f --tail=100 app worker` |
| Аудит Vault | `dc logs vault` (JSON-строки, значения секретов хешированы) |
| Откат на версию | `/opt/topiary/scripts/deploy.sh <старый SHA>` |
| Перезапуск сервиса | `dc restart worker` |

### После перезагрузки сервера

Vault поднимается **запечатанным** (так работает Shamir без auto-unseal). Пока его не
распечатают, Postgres, Redis, app и worker ждут файлы секретов и перезапускаются.

```bash
docker compose --env-file /opt/topiary/.env exec vault vault operator unseal   # ×3
dc up -d
```

Чтобы убрать ручной шаг, можно настроить auto-unseal (Transit на другом Vault или облачный KMS) —
это отдельное решение, оно меняет модель доверия.

## Резервные копии

- **Postgres**: `scripts/backup-postgres.sh` по cron (пример — в шапке скрипта), хранение 14 дней в
  `/var/backups/topiary`. Дампы содержат персональные данные: их нужно шифровать (например, `age`)
  и копировать за пределы сервера. Куда именно — решение владельца.
- **Vault**: `dc exec -e VAULT_TOKEN vault vault operator raft snapshot save /tmp/vault.snap` и
  `docker cp` наружу. Снимок без ключей распечатывания бесполезен, а ключи — без снимка.
- Проверяйте восстановление: `pg_restore -d <тестовая БД> <dump>` хотя бы раз в квартал.
