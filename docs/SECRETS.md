# Секреты

## Принципы

1. **В репозитории, образах и `.env` секретов нет.** `.env` на сервере содержит только домен,
   почту и адрес реестра.
2. **Источник правды — HashiCorp Vault** (KV v2, путь `topiary/`). Аудит всех обращений включён.
3. **Доставка — Vault Agent** по AppRole. Он рендерит каждый секрет в отдельный файл на
   **tmpfs** (в памяти, не на диске). У каждого сервиса свой том: worker не видит пароль
   администратора БД, app не видит токен Telegram.
4. **Приложение читает только `*_FILE`.** Значений по умолчанию для секретов нет. Если секрета
   нет, процесс завершается с понятной ошибкой и не работает с «запасным» паролем.
5. **CI не знает секретов приложения.** В GitHub хранятся только SSH-ключ деплоя (ограниченный
   принудительной командой) и known_hosts. Токен реестра — встроенный `GITHUB_TOKEN`, он
   живёт только во время job.

## Что где хранится

| Путь в Vault | Ключи | Кто получает (файл) |
| --- | --- | --- |
| `topiary/vk` | `client_id`, `redirect_uri` | app |
| `topiary/telegram` | `bot_token`, `chat_id` | worker |
| `topiary/postgres` | `app_password` | app, worker, migrate |
| `topiary/postgres` | `admin_password` | postgres (только инициализация), migrate |
| `topiary/redis` | `password` | app, worker; Redis получает только SHA-256 в ACL |

AppRole `topiary-agent`: политика только `read` на эти четыре пути, токен 1 ч (максимум 4 ч),
`secret_id` и токен привязаны к подсети `backend` (172.30.10.0/24). Украденный `secret_id`
не работает с другого адреса.

`VK_CLIENT_ID` формально не секрет (виден в URL авторизации), но хранится в Vault вместе с
адресом возврата: так в коде не остаётся захардкоженных значений окружения.

## Ротация

Vault Agent перечитывает секреты раз в 5 минут, а сервисы читают файлы при старте.
Поэтому после смены значения нужен перезапуск потребителя.
Алиас `dc` — см. [DEPLOY.md](DEPLOY.md#повседневные-операции).

| Секрет | Процедура |
| --- | --- |
| Токен Telegram | Перевыпустить у @BotFather → `scripts/vault-put-secrets.sh telegram` → `dc restart vault-agent && dc restart worker` |
| Пароль Redis | `scripts/vault-put-secrets.sh redis` → `dc restart vault-agent` → `dc restart redis app worker` |
| Пароль роли приложения БД | `printf '%s' "$(openssl rand -hex 24)" \| dc exec -T -e VAULT_TOKEN vault vault kv patch topiary/postgres app_password=-` → `dc restart vault-agent` → `dc run --rm migrate` (меняет пароль роли) → `dc restart app worker` |
| Пароль суперпользователя БД | Сменить в БД: `dc exec postgres psql -U postgres -c "\password postgres"`, затем записать тот же пароль в Vault: `kv patch topiary/postgres admin_password=-` |
| AppRole `secret_id` | `sudo scripts/vault-bootstrap.sh` (выпускает новый) → `dc restart vault-agent` → отозвать старые: `vault list auth/approle/role/topiary-agent/secret-id`, `vault write auth/approle/role/topiary-agent/secret-id-accessor/destroy secret_id_accessor=...` |
| SSH-ключ деплоя | Новый ключ → заменить строку в `authorized_keys` и секрет `DEPLOY_SSH_KEY` в GitHub |
| Ключи распечатывания Vault | `vault operator rekey` (нужен кворум текущих ключей) |

## Чего не делать

- Не передавать секреты аргументами командной строки (`vault kv put path key=значение`): они видны
  в `ps` и истории shell. Скрипты передают значения через stdin.
- Не добавлять `environment: PASSWORD=...` в `compose.yaml` и не класть секреты в `.env`.
- Не публиковать порт 8200 Vault наружу. Для администрирования есть `docker compose exec vault ...`.

## Защита от утечек в коде

CI сканирует репозиторий на секреты (Trivy `--scanners secret`) на каждый пуш, а также
сканирует собранные образы. Если секрет всё же попал в git, удаления коммита недостаточно:
секрет нужно **перевыпустить**.
