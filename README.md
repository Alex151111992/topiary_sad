# садовые топиарии
садовые топиарии

## Инфраструктура

Сайт работает в контейнерах на одном VPS: Caddy (веб-сервер и TLS), Node.js API,
воркер очереди BullMQ, PostgreSQL, Redis и HashiCorp Vault для секретов. Деплой идёт через GitHub Actions.

- [docs/INFRASTRUCTURE.md](docs/INFRASTRUCTURE.md) — схема и решения
- [docs/DEPLOY.md](docs/DEPLOY.md) — установка на сервер и эксплуатация
- [docs/SECRETS.md](docs/SECRETS.md) — секреты, Vault, ротация
- [docs/CI-CD.md](docs/CI-CD.md) — пайплайн: линтинг, тесты, SCA, деплой
- [docs/LEGACY.md](docs/LEGACY.md) — устаревшие файлы и замечания

Локальная разработка API:

```bash
cd app
npm ci
npm run lint && npm test
```
