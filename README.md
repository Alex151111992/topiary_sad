# Сад топиариев — topiary-sad.ru

| Папка | Что внутри |
|---|---|
| `site/` | Сайт: HTML/JS, PHP (вход по почте и VK ID, каталог, заявки), `.htaccess` |
| `vk-id/` | Прототип входа VK ID на Node.js с тестами (`node --test server.test.mjs`) |
| `deploy/` | Сборка архива и деплой на хостинг по SSH |
| `tests/smoke.sh` | Smoke-тесты: короткие для продакшена, `--full` для CI |
| `tools/dev-router.php` | Правила `.htaccess` для локального `php -S` |
| `.github/workflows/` | `pipeline` (проверки, сборка, деплой), `deploy` (вызывается из pipeline), `rollback` |

Требования к хостингу: PHP 8.2+, pdo_sqlite, fileinfo, GD с WebP, Apache с mod_rewrite и `.htaccess`, `mail()`, исходящий HTTPS до id.vk.ru.

Деплой, настройка GitHub, откат и локальный запуск: [DEPLOY.md](DEPLOY.md).
