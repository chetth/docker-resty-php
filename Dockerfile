# Exact versions are pinned so every image can be checked against CVE advisories.
# A floating tag (e.g. 8.4-fpm-alpine3.22) silently stops receiving patches once
# upstream drops that Alpine release. To upgrade: bump these, then
# `docker compose build --pull`.
#
# 8.5.14 (2026-12-17) carries the same December 2026 security fixes as 8.6.1.
# 8.6 is not used yet: imagick 3.8.1 and memcached 3.4.0 (their latest releases)
# and the pinned redis 6.3.0 do not compile against it, and the php:8.6 images no
# longer ship `pecl` (use PIE: https://github.com/php/pie). Move to 8.6 once
# those extensions publish compatible releases.
ARG PHP_VERSION=8.5.14
ARG ALPINE_VERSION=3.24
FROM php:${PHP_VERSION}-fpm-alpine${ALPINE_VERSION}

#### PHP extensions ##############################
# The compiler toolchain ($PHPIZE_DEPS) and the -dev packages are installed,
# used and removed inside this single RUN, so they never reach an image layer.
# Deleting them in a later RUN would hide them but keep them in the image.
# After the build, scanelf lists the shared libraries the compiled extensions
# link against; those are kept as the runtime-only set `.php-ext-rundeps`.
#
# PHP >= 8.5 compiles OPcache into the core, so it is no longer installed here.
# mbstring is required for multibyte (e.g. Thai) text by most PHP applications.
# It is built into the 8.5 images; the php:8.6 images dropped it, so build it
# only when missing.
#
# gd is built with FreeType, JPEG and WebP. intl needs `icu-data-full`: Alpine's
# icu-libs ships English locale data only, so without it th_TH (and every other
# non-English locale) silently formats as English. It is a data package that no
# extension links against, so scanelf cannot find it; it is installed by name.
#
# PECL versions are pinned for reproducible builds; bump deliberately.
RUN set -eux; \
    apk add --no-cache --virtual .ext-deps \
        $PHPIZE_DEPS \
        libjpeg-turbo-dev \
        libwebp-dev \
        libpng-dev \
        freetype-dev \
        openssl-dev pcre2-dev \
        libmemcached-dev zlib-dev cyrus-sasl-dev \
        libzip-dev imagemagick-dev \
        icu-dev \
        oniguruma-dev \
        linux-headers; \
    \
    docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp; \
    docker-php-ext-install -j"$(nproc)" pdo_mysql exif gd sockets mysqli calendar intl zip; \
    php -m | grep -qx mbstring || docker-php-ext-install mbstring; \
    \
    pecl install redis-6.3.0; \
    pecl install mongodb-2.5.10; \
    pecl install memcached-3.4.0; \
    pecl install imagick-3.8.1; \
    docker-php-ext-enable redis mongodb memcached imagick; \
    pecl clear-cache; \
    docker-php-source delete; \
    rm -rf /tmp/pear ~/.pearrc; \
    \
    runDeps="$( \
        scanelf --needed --nobanner --format '%n#p' --recursive /usr/local/lib/php/extensions \
            | tr ',' '\n' \
            | sort -u \
            | awk 'system("[ -e /usr/local/lib/" $1 " ]") == 0 { next } { print "so:" $1 }' \
    )"; \
    apk add --no-cache --virtual .php-ext-rundeps $runDeps; \
    apk add --no-cache icu-data-full; \
    apk del --no-network .ext-deps; \
    \
    # Fail the build if any extension lost a shared library or did not load.
    php -m > /tmp/php-m 2>&1; \
    if grep -i -E 'warning|unable to load' /tmp/php-m; then exit 1; fi; \
    for ext in pdo_mysql mysqli exif gd sockets calendar intl zip mbstring \
               redis mongodb memcached imagick; do \
        grep -qix "$ext" /tmp/php-m || { echo "missing PHP extension: $ext" >&2; exit 1; }; \
    done; \
    rm -f /tmp/php-m; \
    php -r 'exit(function_exists("imagewebp") ? 0 : 1);' \
        || { echo "gd was built without WebP support" >&2; exit 1; }; \
    php -r 'exit(in_array("th", ResourceBundle::getLocales(""), true) ? 0 : 1);' \
        || { echo "ICU has no Thai locale data (icu-data-full missing?)" >&2; exit 1; }

####  Setup OpenResty ###################
# 1.31.9.1 (2026-11-23) bundles nginx 1.31.9, which fixes CVE-2026-123007,
# CVE-2026-123633, CVE-2026-121810 and the other nginx 1.31.9 advisories.
# SHA256 taken from a tarball whose PGP signature was verified against
# OpenResty's release key (A0E98066, Yichun Zhang).
# The nginx 1.31.10 and 1.31.11 advisories (Nov-Dec 2026) are in no OpenResty
# release yet; README "Security status" lists them and what they need to trigger.
# http_mp4 and http_flv are deliberately not built: nothing here uses
# pseudo-streaming (the `mp4`/`flv` directives), and the mp4 module alone had
# three CVEs in 2026 (CVE-2026-27784, CVE-2026-32647, CVE-2026-141138).
# .mp4/.flv files are still served as ordinary static files.
ENV OPENRESTY_VERSION=1.31.9.1
ENV OPENRESTY_SHA256=71d49935bdc186dafc1f4b0a8ba44dba1bf4abc8ca52d4621f2039ec8fdcc95f
ENV OPENRESTY_PREFIX=/opt/openresty
ENV NGINX_PREFIX=/opt/openresty/nginx
ENV NGINX_CONF=/opt/openresty/nginx/conf
ENV VAR_PREFIX=/opt/openresty/nginx/var
ENV VAR_LOG_PREFIX=/opt/openresty/nginx/logs

# NginX prefix is automatically set by OpenResty to $OPENRESTY_PREFIX/nginx
# look for $ngx_prefix in https://github.com/openresty/ngx_openresty/blob/master/util/configure

# Timezone. tzdata is only needed to copy one zone file, so it is installed and
# removed in the same RUN and never reaches an image layer. PHP uses its own
# bundled timezone database (date.timezone in php-production.ini).
ENV TIMEZONE=Asia/Bangkok
RUN apk add --no-cache --virtual .tz tzdata \
 && cp /usr/share/zoneinfo/${TIMEZONE} /etc/localtime \
 && echo "${TIMEZONE}" > /etc/timezone \
 && apk del --no-network .tz

RUN echo "==> Installing dependencies..." \
 && apk update \
 && apk add --virtual build-deps \
    make gcc musl-dev linux-headers \
    pcre2-dev openssl-dev zlib-dev ncurses-dev readline-dev \
    curl perl wget \
 && mkdir -p /root/ngx_openresty \
 && cd /root/ngx_openresty \
 && echo "==> Downloading OpenResty..." \
 && curl -fsSL -o openresty.tar.gz https://openresty.org/download/openresty-${OPENRESTY_VERSION}.tar.gz \
 && echo "${OPENRESTY_SHA256}  openresty.tar.gz" | sha256sum -c - \
 && tar -xzf openresty.tar.gz \
 && cd openresty-${OPENRESTY_VERSION} \
 && echo "==> Configuring OpenResty..." \
 && NPROC=$(grep -c ^processor /proc/cpuinfo 2>/dev/null || echo 1) \
 && echo "using upto $NPROC threads" \
 && ./configure \
    --prefix=$OPENRESTY_PREFIX \
    --http-client-body-temp-path=$VAR_PREFIX/client_body_temp \
    --http-proxy-temp-path=$VAR_PREFIX/proxy_temp \
    --http-log-path=$VAR_LOG_PREFIX/access.log \
    --error-log-path=$VAR_LOG_PREFIX/error.log \
    --pid-path=$VAR_PREFIX/nginx.pid \
    --lock-path=$VAR_PREFIX/nginx.lock \
    --with-luajit \
    --with-pcre-jit \
    --with-ipv6 \
    --with-http_stub_status_module \
    --with-http_realip_module \
    --with-http_ssl_module \
    --with-http_v2_module \
    --with-http_sub_module \
    --with-http_stub_status_module \
    --without-http_ssi_module \
    --without-http_uwsgi_module \
    --without-http_scgi_module \
    -j${NPROC} \
 && echo "==> Building OpenResty..." \
 && make -j${NPROC} \
 && echo "==> Installing OpenResty..." \
 && make install \
 && echo "==> Finishing..." \
 && ln -sf $NGINX_PREFIX/sbin/nginx /usr/local/bin/nginx \
 && ln -sf $NGINX_PREFIX/sbin/nginx /usr/local/bin/openresty \
 && ln -sf $OPENRESTY_PREFIX/bin/resty /usr/local/bin/resty \
 && ln -sf $OPENRESTY_PREFIX/luajit/bin/luajit-* $OPENRESTY_PREFIX/luajit/bin/lua \
 && ln -sf $OPENRESTY_PREFIX/luajit/bin/luajit-* /usr/local/bin/lua \
 && apk del build-deps \
 && apk update && apk upgrade \
 && apk add pcre2 openssl libcrypto3 libssl3 libgcc libstdc++ libuuid curl imagemagick ghostscript perl \
 && rm -rf /var/cache/apk/* \
 && rm -rf /root/ngx_openresty \
 && rm -f $NGINX_PREFIX/conf/*.default \
 && mkdir -p /var/log/nginx \
 && cd /var/tmp && wget -qO composer-setup.php https://getcomposer.org/installer \
 && php composer-setup.php --filename=composer && chmod +x composer \
 && mv -v composer /usr/local/bin/composer && rm -f composer-setup.php

WORKDIR $NGINX_CONF

ONBUILD RUN rm -rf conf/* html/*
ONBUILD COPY nginx $NGINX_PREFIX/

RUN echo '<?php if(isset($_REQUEST["printinfo"])) phpinfo();' > /var/www/html/index.php \
 && echo '?><a href=/?printinfo>see phpinfo()</a>' >> /var/www/html/index.php

#### PHP / PHP-FPM configuration ################
# PHP-FPM pool sizing, read by www.conf. Defaults suit a host with ~2-4 GB RAM
# for PHP; override per host in docker-compose.yml (see www.conf for sizing).
ENV PHP_FPM_PM=dynamic \
    PHP_FPM_MAX_CHILDREN=20 \
    PHP_FPM_START_SERVERS=4 \
    PHP_FPM_MIN_SPARE_SERVERS=2 \
    PHP_FPM_MAX_SPARE_SERVERS=6 \
    PHP_FPM_MAX_REQUESTS=500

RUN cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
 && mkdir -p /run/php-fpm
COPY ./php-production.ini $PHP_INI_DIR/conf.d/zz-production.ini
COPY ./www.conf /usr/local/etc/php-fpm.d/www.conf

ADD  ./start.sh /start.sh
COPY ./nginx.conf ${NGINX_CONF}/nginx.conf
RUN chmod +x /start.sh

EXPOSE 80

# Exercises nginx -> FastCGI -> PHP-FPM end to end.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD curl -fsS http://127.0.0.1/fpm-ping || exit 1

ENTRYPOINT ["/start.sh"]
