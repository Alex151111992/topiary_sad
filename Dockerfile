# syntax=docker/dockerfile:1
# Topiary site: PHP 8.4 + Apache, code from release/site.
# Private data (SQLite, uploaded photos, sessions) lives in /var/lib/topiary (volume).

# PHP 8.4: the opcache install below is for 8.4; in 8.5 opcache is built in.
FROM php:8.4-apache-trixie

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# gd with JPEG/PNG/WebP (catalog photos), opcache; msmtp for mail().
# pdo_sqlite and fileinfo are part of the base image.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends msmtp; \
    savedAptMark="$(apt-mark showmanual)"; \
    apt-get install -y --no-install-recommends libjpeg62-turbo-dev libpng-dev libwebp-dev; \
    docker-php-ext-configure gd --with-jpeg --with-webp; \
    docker-php-ext-install -j"$(nproc)" gd opcache; \
    apt-mark auto '.*' > /dev/null; \
    apt-mark manual $savedAptMark > /dev/null; \
    find /usr/local -type f -executable -exec ldd '{}' ';' \
        | awk '/=>/ { so = $(NF-1); if (index(so, "/usr/local/") == 1) { next }; gsub("^/(usr/)?", "", so); printf "*%s\n", so }' \
        | sort -u | xargs -r dpkg-query --search | cut -d: -f1 | sort -u | xargs -r apt-mark manual; \
    apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false; \
    rm -rf /var/lib/apt/lists/*; \
    php -r 'foreach (["gd","pdo_sqlite","fileinfo","Zend OPcache"] as $e) if (!extension_loaded($e)) { fwrite(STDERR,"missing $e\n"); exit(1); } $i = gd_info(); if (empty($i["WebP Support"]) || empty($i["JPEG Support"]) || empty($i["PNG Support"])) exit(1);'

ENV AUTH_DB_PATH=/var/lib/topiary/accounts.sqlite \
    TRUSTED_PROXY=172.30.213.10

RUN set -eux; \
    cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"; \
    a2enmod rewrite remoteip headers; \
    a2disconf other-vhosts-access-log; \
    install -d -o www-data -g www-data -m 0700 /var/lib/topiary

COPY docker/php/zz-topiary.ini $PHP_INI_DIR/conf.d/zz-topiary.ini
COPY docker/apache/topiary.conf /etc/apache2/sites-available/000-default.conf
COPY --chmod=0755 docker/bin/ /usr/local/bin/

# Deployment files travel inside the image, so the server always runs the
# compose/Caddy config that was tested together with this code.
COPY deploy/compose.yaml /opt/topiary/deploy/compose.yaml
COPY deploy/caddy/ /opt/topiary/deploy/caddy/

# Code is owned by root and read-only for Apache.
COPY --chown=root:root release/site/ /var/www/html/
RUN find /var/www/html -type d -exec chmod 0755 {} + \
    && find /var/www/html -type f -exec chmod 0644 {} + \
    && apache2ctl -t

ARG APP_REVISION=unknown
ENV APP_REVISION=${APP_REVISION}
LABEL org.opencontainers.image.title="topiary-sad" \
      org.opencontainers.image.revision="${APP_REVISION}"

HEALTHCHECK --interval=30s --timeout=6s --start-period=20s --retries=3 CMD ["topiary-healthcheck"]
ENTRYPOINT ["topiary-entrypoint"]
CMD ["apache2-foreground"]
