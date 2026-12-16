# syntax=docker/dockerfile:1.7
# Веб-сервер: Caddy (TLS от Let's Encrypt, статика витрины, прокси /api/* в app).

ARG CADDY_IMAGE=caddy:2.10-alpine
FROM ${CADDY_IMAGE}

RUN apk upgrade --no-cache \
 && addgroup -S -g 10002 caddy \
 && adduser -S -D -H -u 10002 -G caddy caddy \
 && mkdir -p /data/caddy /config/caddy \
 && chown -R caddy:caddy /data /config

COPY deploy/caddy/Caddyfile /etc/caddy/Caddyfile
# Только файлы витрины; исходники сервера и служебные файлы в образ не попадают.
COPY index.html style.css script.js lead-form.js /srv/www/
COPY vk-id/auth.js /srv/www/vk-id/auth.js
COPY topiary-sad.ru/image/ /srv/www/image/

RUN SITE_DOMAIN=example.invalid ACME_EMAIL=ci@example.invalid caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

USER 10002:10002
EXPOSE 80 443 443/udp
