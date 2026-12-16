# CI/CD (GitHub Actions)

Файл: `.github/workflows/ci-cd.yml`. Запускается на **каждый пуш в любую ветку**, на PR и вручную.

```
push / PR
   ├── lint ───────┐   ESLint, node --check, hadolint, shellcheck, actionlint, docker compose config
   ├── test ───────┤   юнит-тесты + интеграционные на Postgres 16 и Redis с продовым ACL
   └── security ───┤   npm audit (runtime), Trivy fs: уязвимости зависимостей, секреты, Dockerfile
                   ▼
                 build (app, web)   сборка образов → Trivy image (HIGH/CRITICAL) → SBOM (CycloneDX)
                   │                push в GHCR с тегом = git SHA   [только main]
                   ▼
                 deploy             SSH (ключ с принудительной командой) → deploy.sh <sha>
                                    → migrate → up --wait → откат при провале → smoke test   [только main]
```

## Что блокирует деплой

| Проверка | Порог |
| --- | --- |
| ESLint, hadolint, shellcheck, actionlint | любая ошибка |
| Тесты (28 юнит + 3 интеграционных) | любой упавший тест |
| `npm audit --omit=dev` | уязвимость `high` и выше в runtime-зависимостях |
| Trivy fs / image | `HIGH`/`CRITICAL`, для которых есть исправление (`--ignore-unfixed`); любой найденный секрет |
| Healthcheck после деплоя | любой сервис не стал healthy за 180 с → автоматический откат |

## Настройка репозитория

1. Environment `production` с секретами и переменными — см. [DEPLOY.md](DEPLOY.md#4-доступ-для-ci).
2. *Settings → Branches*: защитить `main` — запрет прямого пуша, обязательный PR и обязательные
   проверки `Lint`, `Tests`, `SCA & secret scan`, `Build image (app)`, `Build image (web)`.
3. *Settings → Actions → General → Workflow permissions*: «Read repository contents» (по умолчанию).
   Права на запись в GHCR выдаются только job `build`.
4. Dependabot (`.github/dependabot.yml`) раз в неделю открывает PR с обновлениями npm,
   базовых образов, образов в compose и actions. Каждый такой PR проходит весь CI.

## Принятые решения и ограничения

- **Actions закреплены по мажорным тегам** (`@v4`). Для максимальной защиты от подмены
  стоит закрепить их по полному SHA коммита (например, утилитой `pinact` или вручную)
  и оставить обновление Dependabot. Инструменты-образы (Trivy, actionlint, hadolint)
  закреплены по точной версии в `env` workflow.
- **Тег образа = SHA коммита**, теги `latest` не используются. Откат — повторный деплой старого SHA.
- **Миграции должны быть обратно совместимыми** (expand → contract в разных релизах): при откате
  приложение предыдущей версии работает с уже обновлённой схемой.
- Старый файл `.github/workflows/yaml` без расширения GitHub не запускает. Он оставлен
  без изменений (см. [LEGACY.md](LEGACY.md)).

## Локальный прогон тех же проверок

```bash
cd app && npm ci && npm run lint && npm test
# интеграционные: нужны Postgres и Redis (см. шапку app/test/integration/stack.test.mjs)
shellcheck -x deploy/scripts/*.sh
hadolint docker/*.Dockerfile
actionlint .github/workflows/ci-cd.yml
(cd deploy && docker compose --env-file .env.example config -q)
```
