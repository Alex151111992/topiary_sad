# CI/CD «Сада топиариев»: GitHub Actions → reg.ru

## Что запускается и когда

| Событие | Что происходит |
|---|---|
| push в любую ветку, PR в `main` | Lint, Test, Security (SCA), Build |
| push в `main` | то же, затем деплой: staging (если включён) → production (с подтверждением) |
| каждую ночь (05:17 МСК) | полный прогон проверок на `main`: новые уязвимости и даты окончания поддержки PHP появляются без пушей |
| каждые 30 минут (`monitor`) | живой сайт: доступность, `/api/health`, заголовки безопасности, время ответа, срок SSL |
| вручную | `pipeline` (деплой или dry-run), `rollback` (откат), `loadtest` (нагрузочный тест k6) |

```
Lint ─────────┐
Test 8.2–8.4 ─┼─► Build + smoke ─► staging* ─► production ─► smoke ─► откат при провале
Security ─────┘                                                  └─► Telegram*
* если настроено
```

### Lint
- **PHP**: PSR-12 через PHP_CodeSniffer (`phpcs.xml`). Длинные строки — предупреждения, сборку не ломают.
- **JS**: ESLint (`eslint.config.js`). **CSS**: Stylelint. **HTML**: html-validate.
- **Shell**: ShellCheck. **Workflows**: actionlint.

Замечания к старому коду, которые не являются ошибками (доступность HTML, устаревшие CSS-свойства), выводятся как предупреждения. Это технический долг, а не повод останавливать выкатку.

### Test
- **PHPUnit** на PHP 8.2, 8.3 и 8.4: пароли, лимиты попыток входа, путь к данным вне сайта, роли и CSRF, выдача товаров. На 8.4 считается покрытие (артефакт `coverage`).
- **node --test** для прототипа VK ID.
- **Build + smoke**: собранный архив поднимается и проходит полный сценарий: регистрация, админ, товар с фото, CSRF, закрытые файлы. Плюс форма заявки: попытка подставить заголовки в письмо, капча, пауза после ошибки, ограничение частоты; письмо перехватывается в файл и проверяется.

### Security (SCA)
У сайта нет сторонних runtime-зависимостей, поэтому проверяются:

| Что | Чем | Когда ломает сборку |
|---|---|---|
| Зависимости инструментов (`package-lock.json`) | OSV-Scanner, `npm audit` | найдена уязвимость (`npm audit` — от high) |
| Версия PHP на хостинге (`PROD_PHP_VERSION`) | `tools/php-eol-check.sh` + endoflife.date | ветка PHP больше не получает исправлений безопасности |
| Секреты в истории git | gitleaks | найден ключ, пароль или токен |
| Безопасность самих workflow | zizmor | находка уровня medium и выше |
| Состав сборки | SBOM CycloneDX (`npm sbom`) | — (артефакт `sbom`) |

Для **публичного** репозитория отчёты дополнительно выгружаются во вкладку Security (SARIF). Для приватного эта функция платная, поэтому результаты остаются в логах задачи — сами проверки работают одинаково.

Dependabot раз в неделю предлагает PR с обновлениями actions и npm-инструментов.

## Мониторинг производительности и защита от DDoS и спама

### Мониторинг
| Что | Где | Когда тревога |
|---|---|---|
| Доступность страниц и API, `/api/health` (база и диск) | `monitor`, каждые 30 мин | любой ответ не 200, `health` не `ok` |
| Заголовки безопасности | `monitor`, после деплоя | заголовок пропал (например, `.htaccess` перезаписали) |
| Время ответа (медиана TTFB по 5 замерам `/`, `/api/catalog`, `/api/health`, калькулятора) | `tools/perf-check.sh` в `monitor` и после деплоя | медиана выше `PERF_MAX_TTFB_MS` (по умолчанию 1500 мс) |
| Срок SSL-сертификата | `tools/perf-check.sh` | меньше 21 дня — предупреждение, меньше 7 — ошибка |
| Нагрузка | `loadtest` (k6), вручную | p95 главной и каталога выше 800 мс, ошибок больше 1 % |

Таблица времени ответа видна в сводке каждого запуска `monitor` (Actions → monitor → запуск). При сбое `monitor` пишет в Telegram, если он настроен.

После деплоя замер скорости только предупреждает и не откатывает релиз: на виртуальном хостинге время ответа колеблется.

`monitor` каждые 30 минут — это около 1500 минут Actions в месяц. Для публичного репозитория это бесплатно, для приватного сверьте с лимитом минут вашего плана; при нехватке реже запускайте `monitor` (поле `cron`) или подключите внешний сервис проверки доступности на `/api/health`.

### Нагрузочный тест
Actions → `loadtest` → окружение, число пользователей (до 50, для production до 20), длительность. Production требует того же подтверждения, что и деплой. Нагружаются только публичные страницы, каталог и калькулятор: вход и форма заявки ограничены по адресу и с одного сервера всё равно ответят 429. Крупный тест согласуйте с reg.ru: защита от DDoS может заблокировать адрес раннера GitHub.

### Защита
| Угроза | Защита | Где |
|---|---|---|
| DDoS L3/L4/L7 | Встроенная защита хостинга; при атаках — платная расширенная (DDoS-Guard) | reg.ru |
| Спам через форму заявки | Пример-капча; поле-ловушка (бот получает «успех», письмо не уходит); отправка быстрее 2 с отклоняется; 30 с между заявками в сессии; не больше 5 заявок в час и 60 запросов примера за 15 мин с одного адреса | `callback-request.php` |
| Перебор паролей | 30 попыток за 15 мин с адреса и 10 на одну почту; при переполнении таблицы лимитов вытесняются самые старые записи, а не блокируются все | `email-auth.php` |
| Засорение диска попытками входа через VK | 20 запусков за 15 мин с адреса; старые файлы попыток и сессий удаляются | `vk-auth.php`, `bin/cleanup.php` |
| XSS, кликджекинг, подмена типа | CSP, `X-Frame-Options: DENY`, `nosniff`, `Referrer-Policy`, `Permissions-Policy`, HSTS | `.htaccess` |

Лимиты считаются по адресу клиента (`REMOTE_ADDR`) и хранятся в базе в виде хешей, без адресов в открытом виде. Если база недоступна, форма заявки продолжает работать без лимита по адресу, чтобы не потерять клиентов.

CSP пока разрешает встроенные скрипты и стили (`'unsafe-inline'`): в `index.html` есть встроенный скрипт галереи и обработчики `onclick`. Следующий шаг — вынести их в файлы и убрать `'unsafe-inline'` из `script-src`.

## Однократная настройка

### 1. reg.ru
1. **Тариф.** SSH есть на всех тарифах виртуального хостинга, кроме Host-Lite. С Host-Lite нужно повысить тариф.
2. **Версия PHP.** В ispmanager переключите сайт на PHP 8.4 (8.2 перестаёт получать исправления 31.12.2026). Затем впишите эту версию в `PROD_PHP_VERSION`.
3. **Пути.** Зайдите по SSH и уточните реальные пути. На ispmanager они обычно такие (логин `u1234567` замените своим):
   ```bash
   pwd                     # домашний каталог, например /var/www/u1234567/data
   ls ~/www                # папки сайтов: ~/www/topiary-sad.ru — это DOCROOT
   ls -d /opt/php*/bin/php # CLI той же версии, что у сайта, — это PHP_BIN
   mkdir -p ~/topiary-deploy ~/topiary-private && chmod 700 ~/topiary-deploy ~/topiary-private
   ```
   - `DEPLOY_HOME` = `~/topiary-deploy`, `AUTH_DB_PATH` = `~/topiary-private/accounts.sqlite` (абсолютными путями). Оба каталога вне `www`.
   - Если база уже есть в другом месте, укажите её текущий путь, ничего не переносите.
4. **Лимиты PHP** (загрузка фото) задавайте в `php.ini` через ispmanager (`~/php-bin/<домен>/php.ini` или `~/php-bin-phpX.X/php.ini`), а не через `php_value` в `.htaccess`: `upload_max_filesize = 4M`, `post_max_size = 30M`, `max_file_uploads = 7`. Переменную `PHP_VALUES` оставьте пустой.
5. **Ключ для деплоя** (на своей машине):
   ```bash
   ssh-keygen -t ed25519 -N '' -C github-deploy-topiary -f topiary_deploy
   # содержимое topiary_deploy.pub -> ~/.ssh/authorized_keys на хостинге
   ssh-keyscan -p 22 <IP сервера> > known_hosts   # сверьте отпечаток с данными в личном кабинете
   ```
6. **Бэкап базы по расписанию.** ispmanager → Планировщик (cron), раз в сутки, после первого деплоя:
   ```
   DOCROOT=<DOCROOT> DEPLOY_HOME=<DEPLOY_HOME> AUTH_DB_PATH=<AUTH_DB_PATH> PHP_BIN=<PHP_BIN> bash <DEPLOY_HOME>/bin/remote-deploy.sh backup-db
   ```
   Хранятся 14 последних копий в `DEPLOY_HOME/db-backups` (`KEEP_DB_BACKUPS`).

   Там же, раз в час, очистка просроченных попыток входа и сессий:
   ```
   AUTH_DB_PATH=<AUTH_DB_PATH> <PHP_BIN> <DOCROOT>/bin/cleanup.php
   ```
7. **Staging (по желанию).** Поддомен `staging.topiary-sad.ru` на том же хостинге: своя папка и своя база (`AUTH_DB_PATH`), пароль на вход через ispmanager, отдельный адрес возврата в кабинете VK ID.

### 2. GitHub
**Settings → Environments**: `production` (и `staging`, если нужен).
- `production`: Required reviewers — вы; Deployment branches — только `main`.
- Secrets окружения: `SSH_PRIVATE_KEY`, `SSH_KNOWN_HOSTS`; для staging с паролем — `SITE_BASIC_AUTH` (`логин:пароль`).
- Variables окружения:

| Переменная | Пример для reg.ru | Обязательна |
|---|---|---|
| `SSH_HOST` | IP сервера из личного кабинета | да |
| `SSH_PORT` | `22` | нет |
| `SSH_USER` | `u1234567` | да |
| `DOCROOT` | `/var/www/u1234567/data/www/topiary-sad.ru` | да |
| `DEPLOY_HOME` | `/var/www/u1234567/data/topiary-deploy` | да, вне DOCROOT |
| `AUTH_DB_PATH` | `/var/www/u1234567/data/topiary-private/accounts.sqlite` | для бэкапа БД |
| `PHP_BIN` | `/opt/php84/bin/php` | желательно |
| `SITE_URL` | `https://www.topiary-sad.ru` | да, без `/` в конце |
| `REDIRECT_FROM` | `https://topiary-sad.ru` | проверка редиректа на www |
| `MANAGE_PHP_ENV` | `true` / `false` | см. ниже |
| `SITE_ORIGIN`, `VK_CLIENT_ID`, `VK_REDIRECT_URI`, `CALLBACK_MAIL_FROM`, `CALLBACK_MAIL_TO` | | если `MANAGE_PHP_ENV=true` |

**Variables репозитория** (Settings → Secrets and variables → Actions):

| Переменная | Значение |
|---|---|
| `PROD_PHP_VERSION` | версия PHP сайта на reg.ru, например `8.4` |
| `PROD_URL` | `https://www.topiary-sad.ru` — для мониторинга |
| `PERF_MAX_TTFB_MS` | порог медианы времени ответа для мониторинга, по умолчанию `1500` |
| `STAGING_ENABLED` | `true`, если настроен staging |
| `ALLOW_EOL_PHP` | `true` — временно разрешить устаревший PHP (только на время перехода) |
| `DEPLOY_ENABLED` | `true` — включает деплой. Ставьте последней |

**Secrets репозитория** (необязательно): `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` — уведомления об ошибках и выкатках.

**Settings → Branches → `main`**: изменения только через PR; обязательные проверки — `Lint`, `Test (PHP 8.2)`, `Test (PHP 8.3)`, `Test (PHP 8.4)`, `Security (SCA)`, `Build and smoke test`.

**Settings → Code security**: включите Dependabot alerts и security updates (бесплатно и для приватных репозиториев).

#### MANAGE_PHP_ENV
Сайт читает настройки через `getenv()`. Они задаются либо в панели хостинга, либо строками `SetEnv` в `.htaccess`.
- Настройки в панели → `MANAGE_PHP_ENV=false`.
- Настройки в `.htaccess` → `MANAGE_PHP_ENV=true` и те же значения в переменных окружения GitHub. Пайплайн допишет их в начало `.htaccess` при каждом деплое.

Если ошибиться, деплой остановится ещё на этапе плана: это защита от того, что сайт после выкатки откроет пустую базу.

## Первый деплой
1. Сделайте полную копию сайта и базы средствами reg.ru.
2. Сверьте файлы на сервере с `site/`. Правки, сделанные прямо на хостинге, сначала перенесите в репозиторий.
3. Задайте `DEPLOY_ENABLED=true`. **Actions → pipeline → Run workflow**: `target=production`, `dry_run=true`. Прочитайте шаги *PHP on the hosting* и *Plan*.
4. Если план ожидаемый, запустите с `dry_run=false`.
5. Проверьте вручную: вход, админка, заявка (письмо должно прийти).

Первый деплой покажет изменёнными все PHP-файлы: код приведён к PSR-12. Изменения только в форматировании, логика та же.

## Откат
- **Автоматический**: если smoke после деплоя не прошёл.
- **Ручной**: Actions → `rollback` → окружение. Каждый запуск отменяет ещё один деплой. Другой вариант — `git revert` и обычная выкатка.
- **База** вручную и только при необходимости: копии лежат в `DEPLOY_HOME/backups/<деплой>/accounts.sqlite` и `DEPLOY_HOME/db-backups/`.
  ```bash
  cp "$AUTH_DB_PATH" "$AUTH_DB_PATH.before-restore"
  cp <копия>.sqlite "$AUTH_DB_PATH"
  ```

## Локально
```bash
npm ci                                   # линтеры
npm run lint && phpcs                    # phpcs: https://github.com/PHPCSStandards/PHP_CodeSniffer
phpunit                                  # PHPUnit 11
bash deploy/build.sh "$(git rev-parse HEAD)" dist
mkdir -p /tmp/topiary/data && tar -C /tmp/topiary -xzf dist/topiary-site-*.tar.gz
SITE_ORIGIN=http://127.0.0.1:8090 AUTH_DB_PATH=/tmp/topiary/data/accounts.sqlite \
  CALLBACK_MAIL_FROM=noreply@example.test CALLBACK_MAIL_TO=orders@example.test \
  php -d sendmail_path="tee -a /tmp/topiary/mail.log >/dev/null" \
  -S 127.0.0.1:8090 -t /tmp/topiary/site tools/dev-router.php &
SMOKE_AUTH_DB_PATH=/tmp/topiary/data/accounts.sqlite SMOKE_SITE_DIR=/tmp/topiary/site \
  SMOKE_MAIL_LOG=/tmp/topiary/mail.log bash tests/smoke.sh http://127.0.0.1:8090 --full
```

## Ограничения
- На виртуальном хостинге нет атомарного переключения версии: rsync `--delay-updates` сокращает окно до долей секунды.
- Версия PHP в консоли (`PHP_BIN`) может отличаться от версии сайта. Шаг *PHP on the hosting* показывает CLI-версию, а сам сайт проверяет smoke.
- Схема БД создаётся кодом «на лету». Для изменения существующих таблиц понадобится шаг миграции.
- Не подключены (кандидаты на следующий этап): PHPStan, Semgrep, OWASP ZAP против staging, сбор ошибок PHP (Sentry), CSP без `'unsafe-inline'`.
