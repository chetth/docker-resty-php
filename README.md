# docker-resty-php

A production-oriented, single-container runtime image: **OpenResty** (NGINX + LuaJIT) in front of
**PHP-FPM 8.5**, on Alpine Linux. Put any PHP application in `./html` and run it — plain PHP,
front-controller frameworks, or a CMS.

Extracted from the [docker-php8-wordpress7](https://github.com/chetth/docker-php8-wordpress7)
stack, without the WordPress- and MariaDB-specific parts.

---

## Contents

- [Architecture](#architecture)
- [What Is Inside the Image](#what-is-inside-the-image)
- [Quick Start](#quick-start)
- [Adapting It to Your Application](#adapting-it-to-your-application)
- [Configuration Reference](#configuration-reference)
- [Using the Image as a Base Image](#using-the-image-as-a-base-image)
- [Upgrading PHP and OpenResty](#upgrading-php-and-openresty)
- [Operations](#operations)
- [Security Considerations](#security-considerations)
- [Repository Layout](#repository-layout)
- [License](#license)

---

## Architecture

```
                host :8888
                     │
     ┌───────────────▼──────────────────────────┐
     │ container: web                           │
     │                                          │
     │  OpenResty / NGINX :80   (www-data)      │
     │        │ unix:/run/php-fpm/www.sock      │
     │        ▼                                 │
     │  PHP-FPM 8.5             (www-data)      │
     │        │                                 │
     │  /var/www/html  ◄── bind mount ./html    │
     └──────────────────────────────────────────┘
```

[start.sh](start.sh) runs PHP-FPM and NGINX in the foreground and supervises them:

- If either process exits, the container exits non-zero, so the restart policy brings it back.
- `docker stop` sends SIGQUIT to both, so in-flight requests finish before shutdown.
- Compose runs the container with `init: true`, so tini is PID 1.

PHP-FPM listens only on a unix socket. Other containers on the same Docker network cannot
reach it.

---

## What Is Inside the Image

**Base:** `php:8.5.14-fpm-alpine3.24`, pinned via `ARG PHP_VERSION` and `ARG ALPINE_VERSION`.

| Layer | Details |
| --- | --- |
| PHP extensions (bundled) | `pdo_mysql`, `mysqli`, `exif`, `gd` (freetype + jpeg + webp), `sockets`, `calendar`, `intl` (full ICU locale data, including Thai), `zip`, `mbstring`; OPcache is part of the PHP core since 8.5 |
| PHP extensions (PECL, pinned) | `redis` 6.3.0, `mongodb` 2.5.10, `memcached` 3.4.0, `imagick` 3.8.1 |
| Web server | OpenResty `1.31.9.1` (nginx 1.31.9), built from source; tarball verified by SHA256 |
| NGINX modules | `http_ssl`, `http_v2`, `http_realip`, `http_sub`, `http_stub_status`, LuaJIT, PCRE JIT, plus the modules bundled with OpenResty (no third-party modules) |
| NGINX modules removed | `http_ssi`, `http_uwsgi`, `http_scgi`; `http_mp4` and `http_flv` are not built (no pseudo-streaming; `.mp4`/`.flv` files are still served as static files) |
| Tooling | Composer (`/usr/local/bin/composer`), `resty` (needs `perl`, installed for it), `lua`, ImageMagick, Ghostscript, curl |
| Build toolchain | Not in the image. The compiler, `$PHPIZE_DEPS` and the `-dev` packages are installed and removed inside the `RUN` that builds the extensions; only the shared libraries the extensions link against are kept |
| Timezone | `Asia/Bangkok` (`TIMEZONE` in the Dockerfile). Only that zone file is copied to `/etc/localtime`; the `tzdata` package is not kept |

**Security status as of 2026-12-26:**

- PHP 8.5.14 is still the latest 8.5 release. It is the 17 December 2026 security release, with the
  same 15 CVE fixes as 8.6.1. These apply to this image:
  - session CVE-2026-150728: leaks whether a path exists in strict mode, which this image enables;
  - shell escaping CVE-2026-128988: command injection with legacy charsets;
  - mysqlnd CVE-2026-151070 (SQL injection when the connection charset is gb18030) and
    CVE-2026-151083 (over-reads on packets from a malicious server);
  - OPcache CVE-2026-150690 and CVE-2026-150691;
  - core CVE-2024-8928 (temporary files left by aborted requests can fill the disk) and date
    CVE-2026-150739 (denial of service in `DateTimeZone::getTransitions()`);
  - PHP-FPM CVE-2026-150387: XSS in the sample status page. Here `/fpm-status` answers only
    127.0.0.1.

  The other six are in code this image does not have: the Apache module, PDO_Firebird, SOAP and
  ZTS builds.
- memcached 3.4.0 and imagick 3.8.1 are the latest stable releases. redis 6.4.0 (22 December) and
  mongodb 2.5.11 / 2.6.0 (17 December) are newer but fix no CVE, so the image keeps redis 6.3.0
  and mongodb 2.5.10, which already has CVE-2026-143881. redis 6.4.0 also changes some behavior;
  read its upgrade notes before moving to it.
- OpenResty 1.31.9.1 is still the latest release. It contains the nginx 1.31.9 fixes, including
  HTTP/2 CVE-2026-123007 and CVE-2026-123633. OpenResty's repository has prepared 1.31.11.1 (commit
  of 10 December), but it is not released yet.
- Seven nginx advisories are still open, and nginx has published no new one since 9 December. nginx
  fixed them in 1.31.10 (23 November) and in 1.31.11 / 1.30.9 (9 December), but no OpenResty
  release contains those versions yet. The shipped configuration meets none of their conditions.
  Keep it that way until OpenResty ships nginx 1.31.11 or later, then bump `OPENRESTY_VERSION`:

  | CVE | Needs | In this image |
  | --- | --- | --- |
  | CVE-2026-141138 | the `mp4` directive (buffer overflow on a crafted file) | `http_mp4` is not built |
  | CVE-2026-141135 | HTTP/3 with OCSP stapling or `ssl_ocsp` | HTTP/3 is not built |
  | CVE-2026-132779 | `ssl_early_data` | Not enabled |
  | CVE-2026-141128 | TLS 1.3 | No TLS listener; terminate TLS on a reverse proxy |
  | CVE-2026-141132 | `underscores_in_headers on` with a FastCGI backend | Off (the nginx default) |
  | CVE-2026-141133 | a variable in `root` or `alias` (memory disclosure via `$document_root`) | `root` is the literal path `/var/www/html` |
  | CVE-2026-137663 | a subrequest made while the request body is being discarded | The shipped config makes no subrequests. Lua `ngx.location.capture` and `mirror` do |

- Alpine packages are upgraded during the build (`apk upgrade`), not by the base image. A build
  made on or after 2026-12-26 has OpenSSL 3.5.10-r0, libxml2 2.13.9-r5, busybox 1.37.0-r35 and
  sqlite-libs 3.54.1-r1, on both x86_64 and aarch64. busybox r33 to r35 fixed CVE-2025-60876,
  CVE-2026-124747 and CVE-2026-38753 to CVE-2026-38755, and sqlite-libs 3.54.1-r1 fixed
  CVE-2026-119586.
- Alpine's aarch64 (arm64) mirror published those builds later than x86_64: on 2026-12-18 it still
  served busybox 1.37.0-r32 and sqlite-libs 3.54.1-r0. An arm64 image built around then (for
  example on an Apple Silicon Mac) lacks those six fixes; rebuild it with `--no-cache`.

---

## Quick Start

```bash
mkdir -p html
echo '<?php echo "Hello from PHP ", PHP_VERSION;' > html/index.php

docker compose up -d --build     # first build compiles OpenResty: several minutes
curl http://localhost:8888/
docker compose ps                # STATUS shows (healthy) once nginx -> PHP-FPM works
```

Your application lives in `./html` on the host, mounted at `/var/www/html` in the container.
`html/` is git-ignored; it is meant for the application, not for this repository.

---

## Adapting It to Your Application

The shipped [nginx.conf](nginx.conf) suits front-controller applications: any path that is not
a real file is handed to `/index.php`. Things you will typically change:

| Need | Where | Change |
| --- | --- | --- |
| App has a `public/` directory (Laravel, Symfony, …) | `nginx.conf` → `root` | `root /var/www/html/public;` |
| Block PHP execution in upload folders | `nginx.conf` → `location ~* ^/uploads/.*\.php$` | Point the regex at your upload path(s); a WordPress example is in the comment |
| Rate-limit a login endpoint | `nginx.conf` → rate limits block | Uncomment `limit_req_zone`, add `limit_req zone=login burst=20 nodelay;` to an exact-match location for the URL, followed by `try_files $uri =404; fastcgi_pass php_fpm;` |
| Running behind a load balancer or CDN | `nginx.conf` → `set_real_ip_from` block | Uncomment it with the proxy's address range only. Otherwise logs show the proxy IP |
| App reads environment variables | `www.conf` → `env[...]` | Workers start with an empty environment (`clear_env = yes`); whitelist each variable, e.g. `env[APP_ENV] = $APP_ENV` |
| Upload size, memory, timeouts | `php-production.ini`, `nginx.conf`, `www.conf` | Keep the paired values in sync (see below) |

Values that must change together:

- `upload_max_filesize` / `post_max_size` (php-production.ini) ↔ `client_max_body_size` (nginx.conf)
- `max_execution_time` (php-production.ini) = `request_terminate_timeout` (www.conf) ≤ `fastcgi_read_timeout` (nginx.conf)
- `date.timezone` (php-production.ini) ↔ `TIMEZONE` (Dockerfile)

Configuration files are copied into the image, so rebuild after editing them:
`docker compose up -d --build`.

---

## Configuration Reference

### PHP ([php-production.ini](php-production.ini))

The image starts from `php.ini-production`. [php-production.ini](php-production.ini) is applied
on top of it, installed as `conf.d/zz-production.ini`.

| Directive | Value |
| --- | --- |
| `upload_max_filesize` / `post_max_size` | 512M |
| `memory_limit` | 512M |
| `max_execution_time` / `max_input_time` | 300 |
| `max_input_vars` | 3000 |
| `display_errors` / `expose_php` | Off |
| `cgi.fix_pathinfo` | 0 |
| `session.use_strict_mode`, `cookie_httponly`, `cookie_samesite=Lax` | On |
| `session.upload_progress.enabled` | 0 (php.net mitigation for the 2026 session CVEs) |
| OPcache | 256 MB, 20000 files, timestamps validated every 2 s |
| `date.timezone` | `Asia/Bangkok` |

### NGINX ([nginx.conf](nginx.conf))

| Setting | Value |
| --- | --- |
| Process model | `daemon off`, workers run as `www-data`, supervised by `start.sh` |
| `worker_connections` / `worker_rlimit_nofile` | 16384 / 65535 (Compose sets `ulimits.nofile` to match) |
| `client_max_body_size` | 512m |
| Header buffers | 4k, large 4 × 32k |
| Timeouts | client header 15s, body/send 60s, keepalive 65s, FastCGI 300s |
| Logs | JSON access log → stdout, error log (`warn`) → stderr |
| `gzip` | text, JS, CSS, JSON, XML, SVG, fonts |
| Static assets | `expires 30d`, no access log; falls back to `/index.php` for generated assets |
| Headers | `Server` / `X-Powered-By` removed. Added: `X-Content-Type-Options`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy`, `Permissions-Policy`. HSTS is commented out |
| Denied | dotfiles (except `.well-known`), `composer.json/lock`, `package*.json`, backups/dumps/logs/swap files, PHP under `/uploads/` |
| Health | `/fpm-ping`, `/fpm-status`, `/nginx-status`, served to 127.0.0.1 only; the image `HEALTHCHECK` uses `/fpm-ping` |

FastCGI connection reuse (`fastcgi_keep_conn` / upstream `keepalive`) is deliberately left off. It
is the precondition for PHP-FPM request smuggling CVE-2026-129289.

### PHP-FPM pool ([www.conf](www.conf))

- Listens on the unix socket `/run/php-fpm/www.sock` with mode 0660.
- `clear_env = yes`, `security.limit_extensions = .php`.
- `request_terminate_timeout = 300s`; the FPM access log is off because nginx logs every request.
- Process-manager sizes come from environment variables, so each host can be tuned without a
  rebuild. Size `PHP_FPM_MAX_CHILDREN` as (RAM available to PHP) ÷ (average worker RSS). Also make
  sure that `PHP_FPM_MAX_CHILDREN × memory_limit` still fits in RAM in the worst case.

### Build arguments and environment variables

| Name | Kind | Default | Purpose |
| --- | --- | --- | --- |
| `PHP_VERSION` / `ALPINE_VERSION` | `ARG` | `8.5.14` / `3.24` | Base image `php:<PHP_VERSION>-fpm-alpine<ALPINE_VERSION>` |
| `OPENRESTY_VERSION` / `OPENRESTY_SHA256` | `ENV` | `1.31.9.1` / pinned | OpenResty release and its checksum |
| `OPENRESTY_PREFIX` / `NGINX_CONF` | `ENV` | `/opt/openresty` / `/opt/openresty/nginx/conf` | Install paths |
| `TIMEZONE` | `ENV` | `Asia/Bangkok` | Container timezone |
| `PHP_FPM_PM` | `ENV` | `dynamic` | `pm` mode |
| `PHP_FPM_MAX_CHILDREN` | `ENV` | `20` | `pm.max_children` |
| `PHP_FPM_START_SERVERS` / `_MIN_SPARE_SERVERS` / `_MAX_SPARE_SERVERS` | `ENV` | `4` / `2` / `6` | Dynamic pool sizing |
| `PHP_FPM_MAX_REQUESTS` | `ENV` | `500` | Worker recycling |

`PHP_FPM_*` can be overridden at runtime, for example with `environment:` in Compose. The others
need a rebuild.

---

## Using the Image as a Base Image

The Dockerfile declares two `ONBUILD` instructions that run in every image built `FROM` it:

```dockerfile
ONBUILD RUN rm -rf conf/* html/*
ONBUILD COPY nginx $NGINX_PREFIX/
```

Know these two behaviours before using it as a base:

- **A child build fails unless its build context has an `nginx/` directory.** That directory's
  contents (for example `nginx/conf/nginx.conf`) are copied over `/opt/openresty/nginx/`.
- **The `rm` step removes nothing.** It runs relative to `WORKDIR /opt/openresty/nginx/conf`, so
  the files of the child image are *merged over* the existing configuration. They do not replace
  it.

If you do not need this contract, remove both `ONBUILD` lines before publishing the image.

**The image has no compiler.** A child image that builds another PHP extension must install the
toolchain and remove it in the same `RUN`:

```dockerfile
RUN apk add --no-cache --virtual .build $PHPIZE_DEPS \
 && pecl install <extension> && docker-php-ext-enable <extension> \
 && apk del .build
```

Add the `-dev` packages the extension needs to `.build`, and install its runtime libraries
separately so that `apk del` does not remove them.

---

## Upgrading PHP and OpenResty

Bump the pinned versions in the [Dockerfile](Dockerfile), then run
`docker compose build --pull`. For OpenResty, also update `OPENRESTY_SHA256`.

To pick up Alpine security patches without a version bump, run
`docker compose build --pull --no-cache`. With the cache, Docker reuses the layer that ran
`apk upgrade` for as long as the base image digest is unchanged, so `--pull` alone installs
nothing new. To see what a running container is missing:

```bash
docker compose exec web sh -c 'apk update -q && apk upgrade --simulate'
```

To get the OpenResty checksum, download the tarball and its `.asc` signature from
<https://openresty.org/en/download.html>. Verify the signature against key `A0E98066`, then take
the SHA256 of the verified file.

**PHP 8.6 is not used yet.** imagick 3.8.1 and memcached 3.4.0, their current releases, fail to
compile against PHP 8.6.0, and so does redis 6.3.0, the version pinned here (redis 6.4.0 has not
been tried). The php:8.6 images also no longer include `pecl` or `mbstring`. Moving to 8.6 means:

- waiting for compatible extension releases;
- installing extensions with [PIE](https://github.com/php/pie) instead of `pecl`.

The Dockerfile already builds `mbstring` when the base image lacks it.

---

## Operations

```bash
# Status, health and logs (NGINX access + error, PHP-FPM, PHP errors all go to docker logs)
docker compose ps
docker compose logs -f web
docker compose exec web curl -s 'http://127.0.0.1/fpm-status?full'
docker compose exec web curl -s http://127.0.0.1/nginx-status

# Test and reload NGINX in place (lost on the next rebuild; edit nginx.conf in the repo instead)
docker compose exec web nginx -t && docker compose exec web nginx -s reload

# Shell, Composer
docker compose exec web sh
docker compose exec -w /var/www/html web composer install

# Rebuild after changing the Dockerfile or any config file
docker compose up -d --build

# Stop / remove
docker compose down
```

Without a mounted `./html`, the image serves a built-in `index.php` that shows `phpinfo()` at
`/?printinfo`. It is useful for checking a fresh build, but always mount or copy your application
in production.

---

## Security Considerations

| Issue | Impact | Recommended action |
| --- | --- | --- |
| No TLS | Traffic in cleartext | Terminate TLS on a reverse proxy, then enable HSTS in `nginx.conf`. `http_ssl` is compiled in, but TLS here exposes CVE-2026-141128 until OpenResty ships nginx 1.31.11 |
| Built-in `index.php` exposes `phpinfo()` | Leaks paths, extensions and configuration | Always mount or copy an application into `/var/www/html` |
| Two processes in one container | Supervised, but restarts are whole-container | Fine for single-node use; split for orchestrated environments |
| `X-Frame-Options: SAMEORIGIN` globally | Pages cannot be embedded by other sites | Relax per application if it serves embeddable content |

---

## Repository Layout

| Path | Purpose |
| --- | --- |
| [Dockerfile](Dockerfile) | Builds the OpenResty + PHP-FPM 8.5 image |
| [docker-compose.yml](docker-compose.yml) | Single `web` service for local or single-host runs |
| [nginx.conf](nginx.conf) | OpenResty configuration, installed into the image |
| [www.conf](www.conf) | PHP-FPM pool configuration, installed into the image |
| [php-production.ini](php-production.ini) | PHP ini overrides, installed as `conf.d/zz-production.ini` |
| [start.sh](start.sh) | Entrypoint: starts and supervises PHP-FPM and NGINX |
| [.dockerignore](.dockerignore) | Keeps `.env`, `html/` and `.git` out of the build context |
| `html/` | Your application's document root (git-ignored) |

---

## License

[GNU General Public License v3.0](LICENSE), as the project it was extracted from.
