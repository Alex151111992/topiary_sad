# Эксплуатация сайта topiary-sad.ru: Docker, CI/CD, HTTPS, резервные копии

Код сайта — `release/site` (обновление от 17.12.2026). Инфраструктура только добавлена
рядом с ним: файлы в `release/site` не менялись, кроме нового `release/site/.gitignore` (см. ниже).

## Схема

```
Интернет ──80/443──► caddy (TLS, Let's Encrypt, HSTS) ──► app (Apache + PHP 8.4) ──► volume app_data
                                                                │                      accounts.sqlite
                                                                │                      catalog-images/
                                                                └─ msmtp ─► SMTP       sessions/
```

| Компонент | Где | Что важно |
|---|---|---|
| `Dockerfile` | корень | `php:8.4-apache-trixie`, GD (JPEG/PNG/WebP), opcache, msmtp. Код только для чтения, владелец root. |
| `docker/apache/topiary.conf` | образ | `mod_remoteip` (реальный IP клиента для лимитов входа), `HTTPS=on` за прокси, `.htaccess` сайта работает как есть. |
| `deploy/compose.yaml` | сервер `/srv/topiary` | app + caddy + разовый сервис backup; read-only FS, `cap_drop: ALL`, лимиты памяти, ротация логов. |
| `deploy/caddy/Caddyfile` | сервер `/srv/topiary/caddy` | сертификаты для `www` и apex; редирект apex → www делает `.htaccess` сайта. |
| `deploy/bin/*` | сервер `/srv/topiary/bin` | `deploy.sh`, `backup.sh`, `restore.sh`, `ssh-gate`. |
| `.github/workflows/ci.yml` | GitHub | на PR и push в main: линтеры, сборка, полный тест стека; при push в main — образ в GHCR. |
| `.github/workflows/deploy.yml` | GitHub | выкладка в прод только вручную (Run workflow). |

`compose.yaml` и `Caddyfile` упакованы в образ приложения: `deploy.sh` берёт их из нового
образа. Так на сервере всегда работает та конфигурация, которая прошла тест вместе с кодом.

### Почему так, а не иначе

- **Ручной деплой через `workflow_dispatch`, а не через approve у Environment.** Обязательные
  ревьюеры Environments в приватных репозиториях на тарифах Free/Pro/Team недоступны,
  поэтому подтверждение — это запуск workflow вручную. Работает на любом тарифе.
- **Ключ CI на сервере не даёт shell.** В `authorized_keys` стоит `restrict,command="…/ssh-gate"`:
  ключ умеет только `deploy <тег>`. Пользователь в группе docker фактически root, так что
  утечка ключа без такого ограничения означала бы полный доступ к серверу.
- **Постоянного пароля к GHCR на сервере нет.** Каждый деплой передаёт короткоживущий
  `GITHUB_TOKEN` (только чтение пакетов) через stdin; `deploy.sh` использует его во временном
  `DOCKER_CONFIG` и удаляет.
- **SQLite копируется через `VACUUM INTO`**, а не `cp`: копия согласована даже при записи
  в базу в момент бэкапа, после копирования проверяется `PRAGMA integrity_check`.

## 1. Сервер (один раз)

Требования: Ubuntu 24.04 LTS, 1 vCPU, 2 ГБ RAM, 20–30 ГБ диска, статический публичный IP.
Для 152-ФЗ — зона в РФ (в Yandex Cloud — `ru-central1`).

Группа безопасности / firewall: входящие 22/tcp только с адресов администраторов,
80/tcp, 443/tcp, 443/udp — для всех. Остальное закрыто.

```bash
# Docker Engine из официального репозитория: https://docs.docker.com/engine/install/ubuntu/
# затем:
sudo useradd --create-home --shell /bin/bash deploy
sudo usermod -aG docker deploy
sudo install -d -o deploy -g deploy -m 0750 /srv/topiary /srv/topiary/bin /srv/topiary/secrets
sudo install -d -o 33 -g 33 -m 0700 /srv/topiary/backups          # пишет контейнер (www-data)

# из репозитория (deploy/):
sudo install -o root -g root -m 0755 deploy/bin/deploy.sh deploy/bin/backup.sh \
     deploy/bin/restore.sh deploy/bin/ssh-gate /srv/topiary/bin/
sudo install -o deploy -g deploy -m 0600 deploy/.env.example /srv/topiary/.env
sudo -u deploy nano /srv/topiary/.env                              # заполнить, см. комментарии

# пароль SMTP (если SMTP_USER пуст — пустой файл); читать его должен www-data (uid 33):
sudo install -o root -g 33 -m 0640 /dev/null /srv/topiary/secrets/smtp_password
sudo nano /srv/topiary/secrets/smtp_password

# ночной бэкап
sudo cp deploy/systemd/topiary-backup.* /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now topiary-backup.timer
```

Ключ для GitHub Actions (создать отдельно, только для деплоя):

```bash
ssh-keygen -t ed25519 -N '' -C github-actions-deploy -f deploy_key
# в /home/deploy/.ssh/authorized_keys одной строкой:
restrict,command="/srv/topiary/bin/ssh-gate" ssh-ed25519 AAAA... github-actions-deploy
```

Скрипты в `/srv/topiary/bin` при изменении в репозитории обновляются вручную той же командой
`install` (они управляют деплоем и не перезаписывают сами себя).

## 2. GitHub (один раз)

Settings → Secrets and variables → Actions:

| Тип | Имя | Значение |
|---|---|---|
| Secret | `DEPLOY_SSH_KEY` | содержимое `deploy_key` (приватный ключ) |
| Secret | `DEPLOY_KNOWN_HOSTS` | вывод `ssh-keyscan -t ed25519 <IP>`, **сверенный** с отпечатком в консоли сервера |
| Variable | `DEPLOY_HOST` | IP или имя сервера |
| Variable | `DEPLOY_USER` | `deploy` |
| Variable | `DEPLOY_PORT` | если не 22 |
| Variable | `SITE_URL` | `https://www.topiary-sad.ru` — задать **после** переключения DNS |

В `.env` на сервере `APP_IMAGE=ghcr.io/<владелец>/<репозиторий>` строчными буквами.
Пакет в GHCR после первой публикации остаётся приватным, связан с репозиторием — `GITHUB_TOKEN`
деплоя может его читать.

Рекомендуется: защита ветки `main` (PR + обязательный зелёный CI).

## 3. Первый запуск до переключения DNS

1. В `.env`: `TLS_MODE=internal` (Caddy выдаст сертификат своим CA — Let's Encrypt пока не сможет).
2. Push в `main` → дождаться зелёного **CI** → Actions → **Deploy** → Run workflow (тег пустой).
3. Проверить с компьютера администратора, подставив IP сервера:
   ```bash
   curl -k --resolve www.topiary-sad.ru:443:<IP> https://www.topiary-sad.ru/api/auth/session
   ```
   Или временно прописать IP в `hosts` и открыть сайт в браузере (предупреждение о сертификате ожидаемо).
4. Зарегистрироваться по почте на сайте и выдать права администратора:
   ```bash
   cd /srv/topiary
   docker compose exec -u www-data app php bin/set-admin.php grant email admin@example.com
   ```
   Только с `-u www-data`: от root команда может оставить в папке данных файлы, недоступные сайту.
5. Пройти проверку из инструкции к обновлению (вход/выход почта и VK, фото, 50×50×50 = 10 000 ₽,
   корзина, заявка с телефоном, письмо).

Вход через VK до переключения DNS не заработает полностью: VK вернёт пользователя на
настоящий домен.

## 4. Переключение DNS в REG.RU

1. Заранее (за сутки) уменьшить TTL записей `@` и `www` до 300.
2. Сохранить данные старого хостинга по пунктам 1–2 инструкции к обновлению.
3. Записи A: `@` → IP сервера, `www` → IP сервера (или CNAME `www` → `topiary-sad.ru`).
   Записи AAAA, если есть и ведут на старый хостинг, — удалить.
4. Когда DNS обновится (`dig +short www.topiary-sad.ru`): в `.env` `TLS_MODE=acme`, затем
   ```bash
   cd /srv/topiary && docker compose up -d caddy && docker compose logs -f caddy   # ждать "certificate obtained"
   ```
5. В GitHub задать переменную `SITE_URL`.
6. В кабинете VK ID должен быть адрес возврата `https://www.topiary-sad.ru/api/auth/vk/callback`.

Caddy отправляет HSTS на год: после включения браузеры будут открывать сайт только по HTTPS.

## 5. Повседневные операции

| Задача | Как |
|---|---|
| Выложить main | Actions → Deploy → Run workflow (тег пустой = текущий коммит main) |
| Откатиться | Deploy → Run workflow с тегом из `/srv/topiary/releases.log`; хранятся текущий, предыдущий и 2 более старых образа |
| Состояние | `cd /srv/topiary && docker compose ps` |
| Логи | `docker compose logs --tail 200 app` / `caddy` (ротация: 5 × 10 МБ на контейнер) |
| Бэкап сейчас | `sudo -u deploy /srv/topiary/bin/backup.sh` |
| Список бэкапов | `ls -lh /srv/topiary/backups` |
| Восстановление | `sudo -u deploy /srv/topiary/bin/restore.sh /srv/topiary/backups/topiary-<время>.tar.gz` |
| Права админа | `docker compose exec -u www-data app php bin/set-admin.php grant\|revoke email\|vk <аккаунт>` |

`deploy.sh` при каждой выкладке: скачивает образ → проверяет compose и Caddyfile из него →
делает бэкап → переключает → ждёт healthcheck до 120 с → при ошибке сам возвращает предыдущий
образ и конфигурацию. Одновременно может идти только один деплой.

### Резервные копии

- Каждую ночь в 03:30 МСК + перед каждым деплоем + перед восстановлением.
- В архиве: `accounts.sqlite` (аккаунты, роли, товары) и `catalog-images/` (фото из админки),
  рядом `.sha256`. Сессии не копируются — после восстановления все входят заново.
- Хранятся `BACKUP_KEEP_DAYS` дней (по умолчанию 14). Старые удаляются только после успешного нового бэкапа.
- `restore.sh` проверяет контрольную сумму, делает страховочный бэкап, останавливает сайт на
  несколько секунд, переносит текущие данные в `.pre-restore-<время>/` внутри volume (не удаляет),
  распаковывает архив, проверяет целостность базы. При ошибке возвращает прежние данные.
- Ограничение: если фото товара заменяют в те же секунды, когда идёт бэкап, это фото может
  не попасть в архив.

**Риск, принятый на текущем этапе:** копии лежат на том же диске, что и сайт. Они спасают от
ошибок в данных и неудачных обновлений, но не от потери ВМ или диска. Следующий шаг —
расписание снимков диска в Yandex Cloud и/или копирование архивов в Object Storage.

### Почта

`mail()` из `callback-request.php` отправляется через msmtp на SMTP-сервер из `.env`.
Без `SMTP_HOST` форма заявки отвечает 503 («Почта формы временно недоступна»), остальной сайт работает.

- Для ящика Яндекса: `SMTP_HOST=smtp.yandex.ru`, `SMTP_PORT=465`, `SMTP_TLS=smtps`,
  `SMTP_USER` и `CALLBACK_MAIL_FROM` — адрес ящика, в `secrets/smtp_password` — пароль приложения.
- В Yandex Cloud исходящий порт 25 по умолчанию закрыт — используйте 465 или 587 (`starttls`).
- Подтверждение почты и восстановление пароля в этой версии сайта не реализованы (как и раньше).

## 6. Что проверяет CI (`tests/ci-stack.sh` + `tests/smoke.sh`)

Поднимает боевой `compose.yaml` с собранным образом, Caddy со своим CA и Mailpit вместо SMTP:

- HTTPS, HSTS, скрытый `Server`, редиректы http → https и apex → www;
- логотип и галерея действительно попали в образ;
- запрет доступа к `bin/`, служебным PHP и dot-файлам;
- калькулятор 50×50×50 = 10 000 ₽;
- регистрация, cookie `__Host-…; Secure`, отказ чужому `Origin`;
- обычный пользователь не управляет товарами; `set-admin.php` выдаёт права; товар с фото
  создаётся и виден анонимному посетителю;
- форма заявки: cookie `Secure` (PHP видит HTTPS за прокси) и письмо с телефоном приходит через msmtp;
- PHP видит реальный IP клиента, а не адрес Caddy;
- бэкап, контрольная сумма, восстановление (аккаунт, созданный после бэкапа, исчезает; товары и фото на месте).

## 7. Что осталось за рамками / решить отдельно

- Создание ВМ в Yandex Cloud (вручную или Terraform) — по готовности.
- Выбор SMTP-ящика отправителя и его пароль приложения.
- Внешние бэкапы и мониторинг доступности (например, внешний пинг `/api/auth/session`).
- Старый файл `.github/workflows/yaml` не запускается GitHub (нет расширения `.yml`) и
  делает `git pull` на старом хостинге. Оставлен как есть; удалить после переезда.
- Content-Security-Policy не добавлялась: нужна проверка со скриптами VK ID на живом домене.
- Обновления базового образа: CI собирает свежий `php:8.4-apache-trixie` на каждом push в main;
  Dependabot раз в месяц предлагает обновления GitHub Actions и образа Caddy.
