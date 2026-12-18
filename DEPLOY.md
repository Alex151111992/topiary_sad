# Деплой «Сада топиариев» через GitHub Actions

## Как устроен пайплайн

```
PR ──► Test and build ──────────────────────────────► (только проверки)
main ─► Test and build ─► staging* ─► production (ручное подтверждение)
                 │            │             │
                 │            └─ plan → backup → publish → smoke → откат при провале
                 └─ php -l, shellcheck, node --test, сборка архива, полный smoke архива
* staging выполняется, если STAGING_ENABLED=true
```

- **Test and build** собирает `topiary-site-<sha7>.tar.gz` (`deploy/build.sh`) и прогоняет на нём полный сценарий: регистрация, назначение админа, товар с фото, CSRF, закрытые файлы. На сервер уходит ровно тот архив, который прошёл тесты.
- **Деплой** (`deploy/ci-ssh.sh` на раннере, `deploy/remote-deploy.sh` на хостинге):
  1. загружает архив по SSH в `DEPLOY_HOME/incoming` (SFTP не нужен);
  2. сверяет SHA-256 и MANIFEST;
  3. показывает план: что изменится, добавится, удалится;
  4. останавливается, если на сервере в `.htaccess` есть `SetEnv`/`php_value`, которых нет в новой версии;
  5. делает бэкап заменяемых файлов и копию `accounts.sqlite`;
  6. публикует файлы, rsync `--delay-updates` (без rsync — через tar);
  7. если публикация упала, сразу возвращает файлы из бэкапа.
- **Smoke после деплоя** проверяет только чтение: страницы, API, калькулятор, закрытые файлы и то, что `index.html` отдаёт новую версию. Если проверка не прошла, файлы откатываются автоматически.

### Что пайплайн гарантированно не делает
- Не трогает данные в каталоге `AUTH_DB_PATH`: базу, фото каталога, сессии.
- Не перезаписывает и не удаляет существующие файлы в `image/`: это оригиналы фото, они могут быть новее, чем в репозитории.
- Не удаляет файлы, которые сам не выкладывал (`.well-known`, файлы подтверждения домена и т. п.).
- Не восстанавливает базу при откате: в ней живые заявки и аккаунты. Копия лежит в бэкапе, восстановление — вручную.
- Не заменяет полный бэкап хостинга.

## Однократная настройка

### 1. Хостинг
Нужен SSH-доступ и на сервере `bash`, `tar`, `gzip`, `sha256sum`, `php` (CLI). `rsync` и `sqlite3` желательны, но не обязательны.

```bash
# на хостинге
mkdir -p ~/topiary-deploy && chmod 700 ~/topiary-deploy   # DEPLOY_HOME, ВНЕ папки сайта
php -v                                                    # CLI-версия, может отличаться от веб-версии
```

Ключ только для деплоя, на своей машине:
```bash
ssh-keygen -t ed25519 -N '' -C github-deploy-topiary -f topiary_deploy
# topiary_deploy.pub -> ~/.ssh/authorized_keys на хостинге (или через панель)
ssh-keyscan -p <порт> <хост> > known_hosts   # сверьте отпечаток с панелью хостинга!
```

### 2. GitHub
**Settings → Environments**: создать `production` (и `staging`, если есть тестовая копия сайта).

- `production`: Required reviewers — вы; Deployment branches — только `main`.
- Secrets окружения: `SSH_PRIVATE_KEY` (содержимое `topiary_deploy`), `SSH_KNOWN_HOSTS` (содержимое `known_hosts`).
- Variables окружения:

| Переменная | Пример | Обязательна |
|---|---|---|
| `SSH_HOST` | `topiary.example-hosting.ru` | да |
| `SSH_PORT` | `22` | нет |
| `SSH_USER` | `u12345` | да |
| `DOCROOT` | `/home/u12345/topiary-sad.ru/public_html` | да |
| `DEPLOY_HOME` | `/home/u12345/topiary-deploy` | да, вне DOCROOT |
| `SITE_URL` | `https://www.topiary-sad.ru` | да, без `/` в конце |
| `AUTH_DB_PATH` | `/home/u12345/private/accounts.sqlite` | для бэкапа БД |
| `REDIRECT_FROM` | `https://topiary-sad.ru` | проверка редиректа на www |
| `MANAGE_PHP_ENV` | `true` / `false` | см. ниже |
| `SITE_ORIGIN`, `VK_CLIENT_ID`, `VK_REDIRECT_URI`, `CALLBACK_MAIL_FROM`, `CALLBACK_MAIL_TO` | | если `MANAGE_PHP_ENV=true` |
| `PHP_VALUES` | `upload_max_filesize=4M post_max_size=30M max_file_uploads=7` | нет; только для mod_php |

**Settings → Secrets and variables → Actions → Variables** (уровень репозитория):
- `DEPLOY_ENABLED=true` — включает деплой. Пока переменной нет, пайплайн только проверяет и собирает архив. Ставьте её последней, когда окружения и ключи уже настроены.
- `STAGING_ENABLED=true` — если настроен staging.

**Settings → Branches**: защитить `main` — изменения только через PR, обязательная проверка `Test and build`.

#### MANAGE_PHP_ENV
Сайт читает настройки через `getenv()`. Они задаются либо в панели хостинга, либо строками `SetEnv` в `.htaccess`.
- Настройки в панели → `MANAGE_PHP_ENV=false`.
- Настройки в `.htaccess` → `MANAGE_PHP_ENV=true` и те же значения в переменных окружения GitHub. Пайплайн допишет их в начало `.htaccess` при каждом деплое.

Если ошибиться, деплой остановится ещё на этапе плана: это защита от того, что сайт после выкатки откроет пустую базу.

## Первый деплой
1. Сделайте полную копию сайта и `accounts.sqlite` средствами хостинга.
2. Сверьте файлы на сервере с `site/` в репозитории. Правки, сделанные прямо на хостинге, сначала перенесите в репозиторий.
3. Задайте `DEPLOY_ENABLED=true`. **Actions → pipeline → Run workflow**: `target=production`, `dry_run=true`. Прочитайте план в логе шага *Plan*.
4. Если план ожидаемый, запустите то же самое с `dry_run=false`.
5. Проверьте сайт руками: вход, админка, заявка (письмо должно прийти).

## Обычная работа
PR → зелёный `Test and build` → merge в `main` → staging (если есть) → подтверждение production в Actions.

## Откат
- **Автоматический**: если smoke после деплоя не прошёл.
- **Ручной**: Actions → `rollback` → окружение. Каждый запуск отменяет ещё один деплой назад. Другой вариант — `git revert` и обычная выкатка.
- **База** (только если действительно нужно, потеряются заявки и аккаунты после деплоя):
  ```bash
  # на хостинге; путь к бэкапу печатается в логе отката
  cp "$AUTH_DB_PATH" "$AUTH_DB_PATH.before-restore"
  cp ~/topiary-deploy/backups/<деплой>/accounts.sqlite "$AUTH_DB_PATH"
  ```

Хранится 5 последних релизов и 10 бэкапов (`KEEP_RELEASES`, `KEEP_BACKUPS`). Если деплой прервался и `DEPLOY_HOME/.lock` остался, удалите его вручную, убедившись, что другой деплой не идёт.

## Локально
```bash
bash deploy/build.sh "$(git rev-parse HEAD)" dist
mkdir -p /tmp/topiary/data && tar -C /tmp/topiary -xzf dist/topiary-site-*.tar.gz
SITE_ORIGIN=http://127.0.0.1:8090 AUTH_DB_PATH=/tmp/topiary/data/accounts.sqlite \
  php -S 127.0.0.1:8090 -t /tmp/topiary/site tools/dev-router.php &
SMOKE_AUTH_DB_PATH=/tmp/topiary/data/accounts.sqlite SMOKE_SITE_DIR=/tmp/topiary/site \
  bash tests/smoke.sh http://127.0.0.1:8090 --full
```

## Ограничения
- На виртуальном хостинге нет атомарного переключения версии. rsync `--delay-updates` сокращает окно до долей секунды, но запросы в этот момент могут увидеть смесь старых и новых файлов.
- CLI-версия PHP на хостинге может отличаться от веб-версии. Это проверяет smoke после деплоя.
- Схема БД создаётся кодом «на лету» (`CREATE TABLE IF NOT EXISTS`). Для изменения существующих таблиц понадобится отдельный шаг миграции.
