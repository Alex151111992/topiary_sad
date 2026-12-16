# syntax=docker/dockerfile:1.7
# Образ API и воркера (одинаковый код, разные команды запуска в compose).

ARG NODE_IMAGE=node:22-alpine

FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY app/package.json app/package-lock.json ./
# --ignore-scripts: зависимости не выполняют install-скрипты при сборке.
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
 && npm cache clean --force

FROM ${NODE_IMAGE}
ENV NODE_ENV=production \
    NODE_OPTIONS=--disable-proto=delete
# Обновляем пакеты ОС и убираем npm/corepack из рантайма: они не нужны и тянут лишние CVE.
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn* /usr/local/bin/yarn*
WORKDIR /app
# Код принадлежит root и доступен процессу только на чтение.
COPY --from=deps /app/node_modules ./node_modules
COPY app/package.json ./
COPY app/src ./src
COPY app/migrations ./migrations
USER 1000:1000
EXPOSE 3000
CMD ["node", "src/main.mjs"]
