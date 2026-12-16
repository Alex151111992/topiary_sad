# Инфраструктура «Топиарий Сад»

Документ описывает, как устроен продовый стек и где в репозитории лежит каждая часть.
Пошаговый запуск — в [DEPLOY.md](DEPLOY.md), секреты — в [SECRETS.md](SECRETS.md),
пайплайн — в [CI-CD.md](CI-CD.md), устаревшие файлы — в [LEGACY.md](LEGACY.md).

## Схема

```
                 80/443 (TCP+UDP)
Интернет ──────────────────────────> web (Caddy)
                                      │  статика витрины, TLS Let's Encrypt
                                      │  /api/* ──> app:3000
                     сеть edge        ▼
                                    app (Node 22) ──────> id.vk.ru (обмен кода VK ID)
                                      │
 ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ сеть backend (internal: true, без выхода в интернет) ─ ─ ─ ─ ─ ─ ─
                                      │
         postgres:16  <───────────────┼───────────────>  redis:7.4 (ACL, AOF)
              ▲                       │                       ▲
              │                  BullMQ «leads»               │
              └──────────────── worker (Node 22) ─────────────┘
                                      │  сеть egress
                                      ▼
                               api.telegram.org

    vault (Raft, без публичного порта) ──> vault-agent ──> tmpfs-тома с файлами секретов,
                                                          отдельный том на каждый сервис
```

| Сервис | Образ | Назначение |
| --- | --- | --- |
| `web` | `ghcr.io/<repo>/topiary-web` (Caddy) | Единственная точка входа. TLS, HSTS, заголовки безопасности, статика, прокси `/api/*`. Журнал доступа без cookie и без `code/state` OAuth. |
| `app` | `ghcr.io/<repo>/topiary-app` | API: вход через VK ID (PKCE), сессии в Redis, приём заявок `POST /api/leads`. |
| `worker` | тот же образ, `src/worker.mjs` | Очередь задач BullMQ: уведомление о заявке в Telegram с повторами, периодический `sweep`. |
| `migrate` | тот же образ, `src/migrate.mjs` | Одноразово перед каждым деплоем: SQL-миграции и синхронизация роли `topiary_app`. |
| `postgres` | `postgres:16-alpine` | Заявки (`leads`). Приложение ходит под ролью с правами только `SELECT/INSERT/UPDATE` на `leads`. |
| `redis` | `redis:7.4-alpine` | Сессии и попытки входа (TTL), rate limit, очередь BullMQ. `default` отключён, пароль хранится как SHA-256. |
| `vault` | `hashicorp/vault:1.20` | Менеджер секретов, KV v2 `topiary/`, аудит в stdout. |
| `vault-agent` | `hashicorp/vault:1.20` | Вход по AppRole, рендер секретов в файлы. |

## Почему так (ключевые решения)

- **Docker Compose на одном VPS.** Нагрузка — небольшой магазин. Kubernetes добавил бы
  операционной сложности без выигрыша. Все сервисы описаны декларативно в `deploy/compose.yaml`.
- **Очередь на BullMQ вместо Celery/RabbitMQ.** Бэкенд проекта на Node.js, а Celery — библиотека
  для Python. BullMQ решает ту же задачу (фоновые задачи, повторы с экспоненциальной задержкой,
  планировщик) поверх уже нужного Redis, без отдельного брокера.
- **Заявка сначала пишется в Postgres, в очередь уходит только её id.** Персональные данные не
  лежат в Redis. Если Redis был недоступен, заявка не теряется: раз в 5 минут задача `sweep`
  ставит в очередь все неотправленные заявки (outbox-подход).
- **Секреты — только файлами из Vault Agent.** В коде, образах, `.env` и переменных окружения
  контейнеров секретов нет. Конфиг читает `FOO_FILE`; без секрета процесс не стартует.
  Подробности — в [SECRETS.md](SECRETS.md).
- **Изоляция сетей.** `backend` помечена `internal: true`: Postgres, Redis и Vault не имеют выхода в
  интернет и не публикуют порты. Наружу смотрит только Caddy.
- **Hardening контейнеров.** `cap_drop: ALL`, `no-new-privileges`, непривилегированные пользователи,
  `read_only` корневая ФС (кроме Postgres), лимиты памяти/CPU/pids, ротация логов. Caddy слушает
  80/443 без root за счёт `net.ipv4.ip_unprivileged_port_start=0`.

## Где что лежит

```
app/                      Node-сервис (API + воркер + миграции), тесты
  src/server.mjs          HTTP API (VK ID, /api/leads, /healthz, /readyz)
  src/worker.mjs          воркер BullMQ
  src/notifier.mjs        обработка задач: Telegram, sweep
  src/migrate.mjs         миграции + роль приложения
  src/config.mjs          чтение настроек и секретов (*_FILE)
  migrations/*.sql        схема БД
  test/                   юнит-тесты; test/integration — на настоящих Postgres/Redis
docker/                   Dockerfile образов app и web
deploy/                   всё, что копируется на сервер
  compose.yaml            продовый стек
  .env.example            несекретные параметры
  caddy/Caddyfile
  redis/redis.conf
  vault/                  конфиг Vault, политика, конфиг и шаблоны Vault Agent
  scripts/                deploy, ci-entry (принудительная команда SSH), bootstrap Vault, бэкап
.github/workflows/ci-cd.yml   CI/CD
.github/dependabot.yml        обновления зависимостей
lead-form.js              отправка формы заявки на /api/leads (подключён в index.html)
```

## Проверки здоровья

- `app`: `GET /readyz` — проверяет Redis (`PING`) и Postgres (`SELECT 1`). Снаружи закрыт (404 в Caddy).
- `worker`: heartbeat-файл обновляется каждые 15 с, пока воркер подключён к Redis.
- `web`: внутренний `http://127.0.0.1:8081/health`.
- `postgres`: `pg_isready`; `redis`: `PING` от ACL-пользователя `healthcheck` (умеет только PING).
- `vault`: `vault status` — здоров только распечатанный Vault; `vault-agent` — все файлы отрендерены.

`deploy.sh` использует `docker compose up --wait`: деплой считается успешным, только когда все
healthcheck зелёные; иначе выполняется откат на предыдущий SHA.
