# Сад топиариев — topiary-sad.ru

| Папка / файл | Что внутри |
|---|---|
| `site/` | Сайт: HTML/JS, PHP (вход по почте и VK ID, каталог, заявки), `.htaccess` |
| `vk-id/` | Прототип входа VK ID на Node.js с тестами |
| `tests/unit/` | PHPUnit-тесты логики сайта |
| `tests/smoke.sh` | Smoke-тесты: короткие для продакшена, `--full` для CI |
| `deploy/` | Сборка архива и деплой на хостинг по SSH (+ бэкап базы для cron) |
| `tools/` | `dev-router.php` для `php -S`, проверка версии PHP, замер скорости и SSL, уведомления в Telegram |
| `loadtest/` | Сценарий нагрузочного теста k6 |
| `.github/workflows/` | `pipeline` (lint, test, SCA, build, deploy), `deploy`, `rollback`, `monitor`, `loadtest` |
| `phpcs.xml`, `phpunit.xml.dist`, `eslint.config.js`, `.stylelintrc.json`, `.htmlvalidate.json` | Конфиги линтеров и тестов |
| `package.json` | Только инструменты разработки, у сайта нет npm-зависимостей |

Требования к хостингу: PHP 8.3+ (8.2 — до 31.12.2026), pdo_sqlite, fileinfo, GD с WebP, Apache с mod_rewrite и `.htaccess`, `mail()`, исходящий HTTPS до id.vk.ru.

CI/CD, настройка reg.ru и GitHub, откат, локальный запуск: [DEPLOY.md](DEPLOY.md).
