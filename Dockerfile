# syntax=docker/dockerfile:1

###############################################################################
# 1) Frontend assets (Vite)
###############################################################################
FROM node:22-bookworm-slim AS assets

WORKDIR /app

# VITE_APP_NAME is compiled into the JS bundle and MUST match the runtime
# APP_NAME, otherwise the XSRF cookie names on the client and the server
# differ and every POST fails with a 419.
ARG VITE_APP_NAME=Spacialist

# Reverb is compiled into the frontend. The app key must be non-empty (Pusher
# throws otherwise), and it must match the runtime REVERB_APP_KEY. The host and
# port are where the *browser* reaches the WebSocket; with the Compose setup
# this is the published app origin and Apache proxies /app/ to the reverb
# service, so no extra public port is needed.
#
# Changing VITE_REVERB_HOST (e.g. to a real domain) requires a rebuild.
ARG VITE_REVERB_APP_KEY=spacialist-key
ARG VITE_REVERB_HOST=localhost
ARG VITE_REVERB_PORT=8090
ARG VITE_REVERB_SCHEME=http

COPY package.json package-lock.json ./
RUN npm ci

COPY . .
RUN npm run build \
    && npm run build:open

###############################################################################
# 2) PHP dependencies (Composer)
###############################################################################
FROM composer:2.11.3 AS vendor

WORKDIR /app

# The extensions required by the app (pdo_pgsql, gd, intl, ...) only exist in
# the final PHP stage, so platform checks are skipped here. The runtime image
# provides all of them.
#
# Composer 2.10+ blocks `laravel-lang/lang` because its version tags were
# hijacked in the May 2026 supply-chain attack (malicious src/helpers.php,
# C2 flipboxstudio.info). Our composer.lock pins commit 5a6a3e7 (2023-07-25),
# which predates the attack and was verified to be byte-identical to the
# official clean tag, without any of the attack's IoCs. Ignore only this
# package instead of disabling all Composer policy checks with --no-blocking.
# Never run `composer update` here without re-verifying the new commit.
COPY composer.json composer.lock ./
RUN composer config --no-interaction --json policy.malware.ignore '["laravel-lang/lang"]' \
    && composer install \
      --no-dev \
      --no-interaction \
      --no-progress \
      --prefer-dist \
      --no-scripts \
      --no-autoloader \
      --ignore-platform-reqs

# Fail the build if the lock ever resolves to a different commit, or if any
# known artefact of the 2026 attack appears in the package.
COPY docker/verify-lang-package.php /tmp/verify-lang-package.php
RUN php /tmp/verify-lang-package.php \
    && test ! -e vendor/laravel-lang/lang/src/helpers.php \
    && ! grep -rq "flipboxstudio" vendor/laravel-lang/lang

COPY . .
RUN composer dump-autoload --no-dev --optimize --no-scripts

###############################################################################
# 3) Runtime (Apache + mod_php, Debian 12 "bookworm")
#
# TODO: local demo only. Harden this image (TLS/reverse proxy, production
# hardening) before using it as a real deployment.
###############################################################################
FROM php:8.3-apache-bookworm

# CI-tested PHP version (8.2 / 8.3 in .github/workflows/phpunit.yml) plus the
# extensions this application needs.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        libpq-dev \
        libpng-dev \
        libjpeg62-turbo-dev \
        libfreetype6-dev \
        libzip-dev \
        libicu-dev \
        libonig-dev \
        libxml2-dev \
    && docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j"$(nproc)" \
        pdo_pgsql mbstring gd intl bcmath zip pcntl sockets exif \
    && rm -rf /var/lib/apt/lists/*

# Laravel routes everything through public/index.php; the Debian default is
# "AllowOverride None" for /var/www, which would ignore public/.htaccess, and
# DocumentRoot points at /var/www/html instead of /var/www/html/public.
#
# Reverb/Pusher WebSocket traffic is proxied on the same origin: the client
# connects to ws://<app host>:<app port>/app/<key>, which keeps the public
# surface at one port and avoids mixed-origin issues.
ENV APACHE_DOCUMENT_ROOT=/var/www/html/public
RUN sed -ri -e 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/sites-available/*.conf \
    && sed -ri -e 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/apache2.conf /etc/apache2/conf-available/*.conf \
    && a2enmod rewrite headers proxy proxy_http proxy_wstunnel \
    && printf '%s\n' \
        'ServerName localhost' \
        '<Directory /var/www/html/public>' \
        '    Options FollowSymLinks' \
        '    AllowOverride All' \
        '    Require all granted' \
        '</Directory>' \
        'ProxyPass /app/ ws://reverb:8080/app/' \
        'ProxyPassReverse /app/ ws://reverb:8080/app/' \
        > /etc/apache2/conf-available/spacialist.conf \
    && a2enconf spacialist

# Upload limits suitable for a research-data app (the PHP default is 2M).
RUN printf '%s\n' \
        'upload_max_filesize = 128M' \
        'post_max_size = 128M' \
        'memory_limit = 512M' \
        'max_execution_time = 120' \
        > /usr/local/etc/php/conf.d/spacialist.ini

WORKDIR /var/www/html

COPY . .
COPY --from=vendor /app/vendor ./vendor
COPY --from=assets /app/public/build ./public/build
COPY --from=assets /app/public/build_open ./public/build_open
COPY --chmod=755 docker/entrypoint.sh /usr/local/bin/spacialist-entrypoint

RUN mkdir -p storage/app/private storage/framework/cache/data \
    && rm -rf public/storage \
    && ln -s ../storage/app/public public/storage \
    && chown -R www-data:www-data storage bootstrap/cache \
    && chmod -R ug+rwX storage bootstrap/cache

EXPOSE 80

ENTRYPOINT ["spacialist-entrypoint"]
CMD ["apache2-foreground"]
