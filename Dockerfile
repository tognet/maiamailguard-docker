# Maia Mailguard 1.0.6 container images, all built from one shared base.
#
#   base          Debian, Maia's shared data, start-up helpers
#   ├─ maia-database MariaDB, with Maia's schema loaded into an empty volume
#   ├─ maia-mx       inbound mail server: Postfix, driven by Maia's domain list
#   ├─ maia-web      web interface: Apache + PHP (packages.sury.org), with the
#   │                PEAR modules Maia loads installed by Composer
#   ├─ perl-base     Debian's Perl, SpamAssassin (from its release archive),
#   │  │             Maia's maintenance scripts
#   │  ├─ maia-cron     runs those scripts on a schedule
#   │  └─ maia-scan     the mail filter: maiad, with ClamAV and SpamAssassin
#   ├─ maia-rspamd   rspamd, for a trial beside SpamAssassin (compose.rspamd.yaml)
#   └─ maia-valkey   Valkey, where that rspamd keeps its data
#
# Build one image by naming its stage:
#   docker build --target maia-database -t maia-database .
#   docker build --target maia-mx       -t maia-mx       .
#   docker build --target maia-web      -t maia-web      .
#   docker build --target maia-cron     -t maia-cron     .
#   docker build --target maia-scan     -t maia-scan     .
#   docker build --target maia-rspamd   -t maia-rspamd   .   (compose.rspamd.yaml)
#   docker build --target maia-valkey   -t maia-valkey   .   (compose.rspamd.yaml)
#
# maia-mx, maia-web, maia-cron and maia-scan work with MariaDB/MySQL and with
# PostgreSQL (MAIA_DB_TYPE at run time); maia-database is for those who do not
# already run a database server.

ARG DEBIAN_TAG=trixie-slim

# Maia's source, pinned to a commit. Override with --build-arg, or with
# MAIA_REPO and MAIA_REF in .env when building through Docker Compose. The same
# two values are shown, commented out, in .env.example: change them together.
#
# On this branch of the project (rspamd), the rspamd branch of the tognet fork:
# maiad-hardening, the fixes being sent upstream to einheit/maia_mailguard a
# few at a time, with the rspamd comparison on top. Back to maiad-hardening
# once that has the rspamd work.
ARG MAIA_REPO=https://github.com/tognet/maia_mailguard
ARG MAIA_REF=d000235db59dfa9f1be4845b9eb487dc76e9d9a3

# DCC, the Distributed Checksum Clearinghouse, is left out unless the build is
# told MAIA_BUILD_DCC=1 (in .env, when building through Docker Compose). Its
# license does not let these images be published with it inside, and Debian
# has no package of it. Built on your own host for your own mail, it is yours
# to use within that license:
#   https://www.dcc-servers.net/dcc/LICENSE
# MAIA_DCC_SOURCE is where its source is downloaded from: its authors' site,
# which offers only the current release under this name.
# ClamAV's RAR support is in the mail filter unless the build is told
# MAIA_CLAMAV_RAR=0, and so is the unrar program where the maiad being built
# can use it (see the maia-scan stage). Without it ClamAV does not look inside
# RAR archives at all. ClamAV's source carries it (libclamunrar), built from
# RARLAB's UnRAR source, which is not free software; the unrar program comes
# from Debian's "non-free" section. Their license allows them to be used and
# passed on, as long as the license text and copyright notices stay with
# them; the build keeps them in the image and stops if they are missing:
#   /usr/share/doc/clamav/COPYING/COPYING.unrar
#   /usr/share/doc/unrar/copyright
ARG MAIA_CLAMAV_RAR=1

# ClamAV, built from its release source in the clamav stage: Debian's package
# trails ClamAV's releases by weeks to months, and Debian 13 stays on 1.4
# while 1.5 is current (FreeBSD's package, in Containerfile.freebsd, is 1.5).
# CLAMAV_SHA256 is the SHA-256 of clamav-VERSION.tar.gz on ClamAV's GitHub
# releases page, which clamav.net/downloads also offers, with a .sig made with
# Talos's key; change the two together. CLAMAV_RUST_VERSION is the Rust that
# builds ClamAV's Rust code, which needs 1.87 or newer, newer than Debian
# 13's; rustup fetches it from static.rust-lang.org, for the build only.
ARG CLAMAV_VERSION=1.5.5
ARG CLAMAV_SHA256=90284644e5568732c15fc4f4312fd0f09ac14c14e5b29fba3909d4da4e281b1e
ARG CLAMAV_RUST_VERSION=1.91.1

ARG MAIA_BUILD_DCC=0
ARG MAIA_DCC_SOURCE=https://www.dcc-servers.net/dcc/source/dcc.tar.Z

# Composer, which installs the PEAR modules the web interface loads (the
# web-modules stage): its release, and the SHA-256 of that release's
# composer.phar. github.com/composer/composer/releases and getcomposer.org
# publish the same file. Change the two together. Maia's installers use the
# same release (files/composer/README.txt in Maia's source).
ARG COMPOSER_VERSION=2.11.4
ARG COMPOSER_SHA256=564e8ef1c09f08d3e3244b652e61379ee5153a8ea014debce0490ac9f81ec8de

# ---------------------------------------------------------------------------
# source: fetch pinned sources (nothing from this stage ships as a layer)
# ---------------------------------------------------------------------------
FROM debian:${DEBIAN_TAG} AS source

ARG MAIA_REPO
ARG MAIA_REF

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    mkdir -p /src /out; \
    curl -fsSL -o /tmp/maia.tar.gz "${MAIA_REPO}/archive/${MAIA_REF}.tar.gz"; \
    tar -xzf /tmp/maia.tar.gz -C /src --strip-components=1; \
    rm /tmp/maia.tar.gz; \
    tar -xzf "$(ls /src/files/htmlpurifier-*.tar.gz | sort -V | tail -n 1)" -C /out; \
    mv /out/htmlpurifier-* /out/htmlpurifier; \
    # Maia's list of the PEAR modules it loads, for the web-modules stage.
    if [ ! -s /src/files/composer/composer.lock ] || [ ! -s /src/php/autoload.php ]; then \
        echo "maia: this Maia source (${MAIA_REPO} at ${MAIA_REF}) has no files/composer/composer.lock or no php/autoload.php. The images install the PEAR modules from Maia's own Composer files, which Maia has since 16 December 2026: build from a newer commit." >&2; \
        exit 1; \
    fi; \
    cp -R /src/files/composer /out/composer; \
    # The SpamAssassin release Maia names, for the spamassassin stage. (Empty
    # for a source without the file: that stage then uses the copy kept here.)
    if [ -s /src/files/spamassassin.pin ]; then cp /src/files/spamassassin.pin /out/; else : >/out/spamassassin.pin; fi

# ---------------------------------------------------------------------------
# web-modules: the PEAR modules the web interface loads, installed by Composer
# (only /out leaves this stage, for maia-web)
# ---------------------------------------------------------------------------
# PEAR's own installer and pear.php.net are not used: PEAR is discontinued,
# and its site is an archive that is to close after 2027. The modules live on
# as Composer packages, in PEAR's repositories on GitHub.
#
# Which modules, and at which versions, is Maia's to say: files/composer in
# its source, at the commit pinned above. composer.json there names them;
# composer.lock, made from it, names the exact version and Git commit of each
# and of what they need in turn (PEAR.php comes with pear/pear-core-minimal).
# Maia's installers install from the same two files. The build installs what
# the lock file says, stops if the two files do not fit together, and
# contacts github.com only (web/install-modules.sh).
#
# Two of the modules are Maia's own packages, held in that folder:
# Mail/mimeDecode.php as PHP 8 needs it, and the IMAP client that checks
# logins with a mail server (Net/IMAP.php), which began in this repository.
#
# A version is changed there, in Maia's source (files/composer/README.txt
# says how), and reaches the images with the next pin.
FROM debian:${DEBIAN_TAG} AS web-modules

ARG COMPOSER_VERSION
ARG COMPOSER_SHA256
ARG DEBIAN_FRONTEND=noninteractive

# Debian's own PHP runs Composer here. What it installs is plain PHP files,
# the same for whichever PHP the web interface gets.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git php-cli \
 && rm -rf /var/lib/apt/lists/*

COPY --from=source /out/composer/ /build/
COPY web/install-modules.sh /usr/local/bin/install-modules.sh

RUN set -eux; \
    curl -fsSL -o /tmp/composer.phar \
        "https://github.com/composer/composer/releases/download/${COMPOSER_VERSION}/composer.phar"; \
    echo "${COMPOSER_SHA256}  /tmp/composer.phar" | sha256sum -c -; \
    php /tmp/composer.phar --no-plugins --version; \
    sh /usr/local/bin/install-modules.sh /tmp/composer.phar /build /out

# ---------------------------------------------------------------------------
# base: what every Maia image shares
# ---------------------------------------------------------------------------
FROM debian:${DEBIAN_TAG} AS base

ARG MAIA_REPO
ARG MAIA_REF
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates tzdata \
 && rm -rf /var/lib/apt/lists/*

# Maia's stock mail templates. At start, maia-install-templates copies them to
# /var/lib/maia/templates and puts the *.tpl from the mounted folder on top.
COPY --from=source /src/maia_templates/ /usr/share/maia/templates/
# Starter files for your own settings. Each container puts the ones for its
# mounted folder there (/opt/maia/... on the host) when the folder lacks them.
COPY opt-maia/ /usr/share/maia/local/
# Upstream's database schemas, one per database type.
COPY --from=source /src/files/maia-mysql-linux.sql /usr/share/maia/schema/maia-mysql.sql
COPY --from=source /src/files/maia-pgsql.sql /usr/share/maia/schema/maia-pgsql.sql
COPY --from=source /src/LICENSE.txt /usr/share/doc/maia/LICENSE.txt

COPY common/maia-common.sh /usr/local/lib/maia/common.sh
COPY common/maia-platform.sh /usr/local/lib/maia/platform.sh
COPY common/maia-install-templates common/maia-as-maia /usr/local/bin/

RUN set -eux; \
    chmod 0644 /usr/local/lib/maia/common.sh /usr/local/lib/maia/platform.sh; \
    chmod 0755 /usr/local/bin/maia-install-templates /usr/local/bin/maia-as-maia; \
    chmod -R u=rwX,go=rX /usr/share/maia/local; \
    # The shell helpers load in both shells the entrypoints use, and know
    # where they are.
    sh -c '. /usr/local/lib/maia/common.sh; [ "$MAIA_OS" = Linux ]'; \
    bash -c '. /usr/local/lib/maia/common.sh; [ "$MAIA_OS" = Linux ]'; \
    printf '%s %s\n' "${MAIA_REPO}" "${MAIA_REF}" >/usr/share/maia/upstream-source; \
    maia-install-templates; \
    test -r /var/lib/maia/templates/digest.tpl; \
    test -s /usr/share/maia/schema/maia-mysql.sql; \
    test -s /usr/share/maia/schema/maia-pgsql.sql

# ---------------------------------------------------------------------------
# maia-database: MariaDB for Maia
# ---------------------------------------------------------------------------
FROM base AS maia-database

ARG DEBIAN_FRONTEND=noninteractive

# Debian 13's own MariaDB (the 11.8 series), the server upstream's Debian
# installer sets up. Perl's DBI driver is for maia-db-init, which this
# container runs by itself at every start.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends mariadb-server libdbd-mysql-perl; \
    rm -rf /var/lib/apt/lists/*; \
    # The package creates a database at install time. It is not used: every
    # data volume gets its own at first start.
    rm -rf /var/lib/mysql; \
    install -d -o mysql -g mysql -m 0755 /var/lib/mysql /run/mysqld

COPY perl/MaiaDocker.pm /usr/local/lib/maia/MaiaDocker.pm
COPY perl/maia-db-init /usr/local/bin/maia-db-init
COPY database/maia.cnf /etc/mysql/mariadb.conf.d/99-maia.cnf
COPY database/entrypoint.sh /usr/local/bin/maia-database-entrypoint
COPY database/maia-database-healthcheck /usr/local/bin/maia-database-healthcheck

RUN set -eux; \
    chmod 0644 /usr/local/lib/maia/MaiaDocker.pm /etc/mysql/mariadb.conf.d/99-maia.cnf; \
    chmod 0755 /usr/local/bin/maia-db-init /usr/local/bin/maia-database-entrypoint \
               /usr/local/bin/maia-database-healthcheck; \
    perl -c /usr/local/bin/maia-db-init; \
    perl -MDBD::mysql -e 1; \
    mariadbd --version; \
    # The configuration, ours included, parses.
    mariadbd --user=mysql --help --verbose >/dev/null

EXPOSE 3306
VOLUME ["/var/lib/mysql"]
STOPSIGNAL SIGTERM

# Healthy only once the server is up for real and Maia's schema is in place.
HEALTHCHECK --interval=10s --timeout=5s --start-period=5m --retries=3 \
    CMD ["maia-database-healthcheck"]

ENTRYPOINT ["maia-database-entrypoint"]

# ---------------------------------------------------------------------------
# maia-mx: the inbound mail server (Postfix)
# ---------------------------------------------------------------------------
FROM base AS maia-mx

ARG DEBIAN_FRONTEND=noninteractive

# Postfix with its MariaDB/MySQL and PostgreSQL lookup tables, for reading
# Maia's list of domains. Debian is told not to write a main.cf of its own: the
# configuration is written at container start (maia-mx-configure).
RUN set -eux; \
    echo "postfix postfix/main_mailer_type select No configuration" | debconf-set-selections; \
    apt-get update; \
    apt-get install -y --no-install-recommends postfix postfix-mysql postfix-pgsql; \
    rm -rf /var/lib/apt/lists/*; \
    # Debian's master.cf as shipped; maia-mx-configure starts from it.
    install -m 0644 /usr/share/postfix/master.cf.dist /usr/share/maia/postfix-master.cf; \
    install -d -m 0755 /etc/maia

COPY mx/maia-mx-configure /usr/local/sbin/maia-mx-configure
COPY mx/entrypoint.sh /usr/local/bin/maia-mx-entrypoint
COPY mx/maia-mx-healthcheck /usr/local/bin/maia-mx-healthcheck
COPY mx/maia-mx-transports /usr/local/bin/maia-mx-transports

RUN set -eux; \
    chmod 0755 /usr/local/sbin/maia-mx-configure /usr/local/bin/maia-mx-entrypoint \
               /usr/local/bin/maia-mx-healthcheck /usr/local/bin/maia-mx-transports; \
    # Write a configuration with stand-in values and let Postfix check it, so a
    # mistake shows up now and not at run time.
    MAIA_DB_HOST=build-check MAIA_DB_PASSWORD=x MAIA_MX_HOSTNAME=mx.example.com \
        MAIA_DELIVER_HOST=mail.example.com MAIA_MX_TRUSTED=192.0.2.0/24 \
        MAIA_MX_RBLS="rbl.example.com zen.spamhaus.org other.example.com=127.0.0.[2;4]" maia-mx-configure; \
    postfix check; \
    postconf -n >/dev/null; \
    postconf -M >/dev/null; \
    for type in mysql pgsql texthash proxy; do \
        postconf -m | grep -qx "$type"; \
    done; \
    postconf -h mail_version; \
    # Nothing from the check stays in the image.
    rm -f /etc/postfix/maia-* /etc/postfix/main.cf

# 25: mail from the Internet. 10025: filtered mail back from maia-scan, and
# mail from maia-web and maia-cron; never to be reachable from outside.
EXPOSE 25 10025
# The mail queue; the recipient cache.
VOLUME ["/var/spool/postfix", "/var/lib/postfix"]
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD ["maia-mx-healthcheck"]

ENTRYPOINT ["maia-mx-entrypoint"]
CMD ["mx"]

# ---------------------------------------------------------------------------
# maia-web: the web interface
# ---------------------------------------------------------------------------
FROM base AS maia-web

# Where PHP comes from, and which version:
#   PHP_REPO=sury    packages.sury.org; any PHP_VERSION it carries (8.6, 8.5, 8.4 ...)
#   PHP_REPO=debian  Debian 13's own packages; PHP_VERSION must then be 8.4
ARG PHP_REPO=sury
ARG PHP_VERSION=8.6
# maia-smoke-test at the end of the build: fail | warn | skip
ARG SMOKE_TEST=fail
ARG DEBIAN_FRONTEND=noninteractive

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends curl; \
    case "${PHP_REPO}" in \
        sury) \
            curl -fsSLo /tmp/debsuryorg-archive-keyring.deb https://packages.sury.org/debsuryorg-archive-keyring.deb; \
            dpkg -i /tmp/debsuryorg-archive-keyring.deb; \
            rm /tmp/debsuryorg-archive-keyring.deb; \
            . /etc/os-release; \
            echo "deb [signed-by=/usr/share/keyrings/debsuryorg-archive-keyring.gpg] https://packages.sury.org/php/ ${VERSION_CODENAME} main" \
                > /etc/apt/sources.list.d/php.list; \
            apt-get update; \
            mcrypt=php${PHP_VERSION}-mcrypt ;; \
        debian) mcrypt=php-mcrypt ;; \
        *) echo "PHP_REPO must be sury or debian, not '${PHP_REPO}'" >&2; exit 1 ;; \
    esac; \
    apt-get install -y --no-install-recommends \
        apache2 openssl "libapache2-mod-php${PHP_VERSION}" "php${PHP_VERSION}-cli" \
        "php${PHP_VERSION}-mysql" "php${PHP_VERSION}-pgsql" \
        "php${PHP_VERSION}-mbstring" "php${PHP_VERSION}-bcmath" \
        "php${PHP_VERSION}-gd" "php${PHP_VERSION}-xml" "php${PHP_VERSION}-ldap" \
        smarty3 \
        # PHP's mcrypt extension: the web interface decrypts mail that maiad
        # stored encrypted (MAIA_KEY_FILE) with it.
        "$mcrypt"; \
    rm -rf /var/lib/apt/lists/*; \
    # smarty3 may pull in another PHP version's command line; make "php" the
    # chosen version, and prove it.
    update-alternatives --set php "/usr/bin/php${PHP_VERSION}"; \
    test "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" = "${PHP_VERSION}"; \
    php -v; \
    [ -e /usr/share/php/Smarty ] || ln -s /usr/share/php/smarty3 /usr/share/php/Smarty; \
    test -f /usr/share/php/Smarty/Smarty.class.php

# The PEAR modules Maia loads, from the web-modules stage, with the lock file
# they were installed from. /usr/share/maia/vendor is the first place Maia's
# autoload.php looks for Composer's loader, which core.php loads before
# anything else: that puts the modules on PHP's include path, and lets
# admin/configtest.php and maia-web-modules name their versions.
COPY --from=web-modules /out/ /usr/share/maia/
COPY --from=source /out/htmlpurifier/ /var/htmlpurifier/
# Outside the web root: Apache aliases it to the URL path(s) chosen at start.
COPY --from=source /src/php/ /var/www/maia/

COPY web/config.php /var/www/maia/config.php
COPY web/apache-maia.conf /etc/apache2/sites-available/000-default.conf
COPY web/apache-maia-site.conf /etc/apache2/maia-site.conf
COPY web/php-maia.ini /etc/php/maia.ini
COPY web/entrypoint.sh /usr/local/bin/maia-web-entrypoint
COPY web/maia-web-paths web/maia-web-healthcheck web/maia-smoke-test web/maia-apply-fixes \
     web/maia-create-admin web/maia-mail-check web/maia-web-tls web/maia-web-modules \
     /usr/local/bin/
COPY web/maia-cli.php /usr/local/lib/maia/web-cli.php
COPY web/maia-smtp.php /usr/local/lib/maia/web-smtp.php
COPY web/maia-create-admin.php /usr/local/lib/maia/create-admin.php
COPY web/maia-mcrypt-check.php /usr/local/lib/maia/mcrypt-check.php
COPY web/maia-mail-check.php /usr/local/lib/maia/mail-check.php

RUN set -eux; \
    chmod 0755 /usr/local/bin/maia-web-entrypoint /usr/local/bin/maia-web-paths \
               /usr/local/bin/maia-web-healthcheck /usr/local/bin/maia-smoke-test \
               /usr/local/bin/maia-apply-fixes /usr/local/bin/maia-create-admin \
               /usr/local/bin/maia-mail-check /usr/local/bin/maia-web-tls \
               /usr/local/bin/maia-web-modules; \
    for f in web-cli.php web-smtp.php create-admin.php mail-check.php; do \
        chmod 0644 "/usr/local/lib/maia/$f"; \
        php -l "/usr/local/lib/maia/$f"; \
    done; \
    php -l /usr/share/maia/local/web/config.local.php; \
    \
    # No PEAR installer is in the image.
    if command -v pear || command -v pecl; then exit 1; fi; \
    \
    rm -f /var/www/html/index.html; \
    cd /var/www/maia; \
    # phpinfo() would print the container environment, including the DB password.
    rm -f admin/phpinfo.php; \
    # Corrections to upstream's sources (each is described in the script).
    maia-apply-fixes /var/www/maia; \
    \
    # "Template file for e-mail sent to new users" defaults to a bare newuser.tpl,
    # which PHP looks for next to the scripts. (Apache never serves *.tpl.)
    ln -s /var/lib/maia/templates/newuser.tpl newuser.tpl; \
    test -r newuser.tpl; \
    \
    # Writable state: Smarty compile dirs, HTMLPurifier cache, PHP sessions.
    for theme in themes/*/; do \
        install -d -o www-data -g www-data -m 0750 "${theme}compiled"; \
    done; \
    install -d -o www-data -g www-data -m 0750 /var/www/cache /var/lib/maia-sessions; \
    \
    ln -s /etc/php/maia.ini "/etc/php/${PHP_VERSION}/apache2/conf.d/90-maia.ini"; \
    # Your own php.ini, if any, is copied here at container start; read last.
    : >/etc/php/maia-local.ini; \
    ln -s /etc/php/maia-local.ini "/etc/php/${PHP_VERSION}/apache2/conf.d/99-maia-local.ini"; \
    a2dismod -f mpm_event; \
    # Exactly one PHP module in Apache: the chosen version.
    for m in /etc/apache2/mods-enabled/php*.load; do \
        if [ -e "$m" ]; then a2dismod -f "$(basename "$m" .load)"; fi; \
    done; \
    a2enmod mpm_prefork "php${PHP_VERSION}" setenvif rewrite ssl socache_shmcb; \
    # Port 443 is opened by the site itself, once its certificate is in place.
    echo "Listen 80" >/etc/apache2/ports.conf; \
    \
    # Apache logs to the container's stdout/stderr.
    ln -sfT /dev/stderr /var/log/apache2/error.log; \
    ln -sfT /dev/stdout /var/log/apache2/access.log; \
    ln -sfT /dev/stdout /var/log/apache2/other_vhosts_access.log; \
    \
    # The URL paths are written at container start; the defaults stand in here
    # so the configuration can be checked now.
    maia-web-paths apache >/etc/apache2/maia-paths.conf; \
    \
    # Fail the build now rather than at run time if something is missing.
    php -l config.php; \
    # The modules are the lock file's, and every file Maia loads is found.
    maia-web-modules | sed 's/^/package: /'; \
    maia-web-modules >/dev/null; \
    php -r 'require "/usr/share/maia/vendor/autoload.php"; require "Net/IMAP.php"; exit(class_exists("Net_IMAP") && extension_loaded("openssl") ? 0 : 1);'; \
    for mod in pdo_mysql pdo_pgsql mbstring bcmath gd iconv xml; do \
        php -m | grep -qix "${mod}"; \
    done; \
    php /usr/local/lib/maia/mcrypt-check.php; \
    test -f /var/htmlpurifier/library/HTMLPurifier.auto.php; \
    apache2ctl configtest; \
    # The same with HTTPS, on a certificate made for the test and removed again:
    # no private key is part of the image.
    mkdir -p /tmp/maia-tls-test/web; \
    MAIA_ETC_DIR=/tmp/maia-tls-test maia-web-tls; \
    apache2ctl -D MaiaHttps -t; \
    rm -rf /var/lib/maia/tls /tmp/maia-tls-test; \
    \
    # Can this PHP version run Maia's code? (libraries, every source file, every template)
    case "${SMOKE_TEST}" in \
        skip) ;; \
        warn) maia-smoke-test || echo "maia: smoke test FAILED; building anyway because SMOKE_TEST=warn" ;; \
        *)    maia-smoke-test ;; \
    esac

WORKDIR /var/www/maia
EXPOSE 80 443
STOPSIGNAL SIGWINCH

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["maia-web-healthcheck"]

ENTRYPOINT ["maia-web-entrypoint"]

# ---------------------------------------------------------------------------
# spamassassin: SpamAssassin from its release archive, for perl-base
# ---------------------------------------------------------------------------
# Not Debian's package: Debian 13 stays on 4.0.1, without the security fixes
# of 4.0.3 (FreeBSD's package is 4.0.3). Which release is Maia's to say:
# files/spamassassin.pin in its source, at the commit pinned above, names the
# version, the rules released with it, both checksums and where to download
# them. Maia's installers read the same file. A new release is a change
# there, and reaches the images with the next pin.
#
# perl/spamassassin.pin is a copy, for a Maia source without that file:
# einheit's master, its 1.0.6 release, or a commit from before 25 December
# 2026. CI fails when it is not the same as the file in the source pinned
# above, so a pin that brings a new one brings the copy along.
#
# It goes where Debian's package puts it: programs in /usr/bin, modules in
# /usr/share/perl5, settings in /etc/spamassassin, rules in
# /usr/share/spamassassin, rule updates in /var/lib/spamassassin. It is Perl
# alone but for spamc, which is not used here; the Perl modules it needs are
# Debian's (perl-base installs them). /out holds what perl-base copies.
FROM debian:${DEBIAN_TAG} AS spamassassin

ARG DEBIAN_FRONTEND=noninteractive

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl \
        gcc libc6-dev make perl \
        libhtml-parser-perl libnet-dns-perl libnetaddr-ip-perl libmail-dkim-perl libwww-perl; \
    rm -rf /var/lib/apt/lists/*

COPY --from=source /out/spamassassin.pin /build/spamassassin.pin
COPY perl/spamassassin.pin /build/copy/spamassassin.pin

RUN set -eux; \
    if [ ! -s /build/spamassassin.pin ]; then \
        echo "maia: this Maia source has no files/spamassassin.pin; using the copy in perl/spamassassin.pin"; \
        cp /build/copy/spamassassin.pin /build/spamassassin.pin; \
    fi; \
    pin() { sed -n "s/^$1=//p" /build/spamassassin.pin | head -n 1; }; \
    for name in VERSION SHA256 RULES RULES_SHA256 URL ARCHIVE; do \
        if [ -z "$(pin "$name")" ]; then echo "maia: spamassassin.pin has no $name" >&2; exit 1; fi; \
    done; \
    version=$(pin VERSION); \
    rules=$(pin RULES); \
    # Apache's download server has the current release alone; its archive has
    # them all (URL and ARCHIVE, with %s for the file's name). The checksum
    # says it is the right file, wherever it is from.
    fetch() { \
        for from in "$(pin URL)" "$(pin ARCHIVE)"; do \
            if curl -fsSL --retry 3 -o "$2" "${from%%%s*}$1${from#*%s}" \
                    && echo "$3  $2" | sha256sum -c -; then return 0; fi; \
        done; \
        echo "maia: $1 could not be fetched, or has another checksum"; \
        return 1; \
    }; \
    fetch "Mail-SpamAssassin-$version.tar.gz" /tmp/sa.tar.gz "$(pin SHA256)"; \
    fetch "$rules" "/tmp/$rules" "$(pin RULES_SHA256)"; \
    mkdir /src /rules; \
    tar -xzf /tmp/sa.tar.gz -C /src --strip-components=1; \
    cd /src; \
    perl Makefile.PL INSTALLDIRS=vendor PREFIX=/usr SYSCONFDIR=/etc \
        CONFDIR=/etc/spamassassin DATADIR=/usr/share/spamassassin \
        LOCALSTATEDIR=/var/lib/spamassassin \
        ENABLE_SSL=no CONTACT_ADDRESS='the administrator of that system' </dev/null; \
    make; \
    make install; \
    make install DESTDIR=/out; \
    # The rules: SpamAssassin's own sa-update, just installed in this stage,
    # unpacks the archive, fills in what the rules leave open and tries them.
    # They go with the program, as in Debian's package, and not in the folder
    # of updates, which is a volume. (It reads the rules' version from the
    # archive's name, and wants a checksum beside it.)
    pin RULES_SHA256 >"/tmp/$rules.sha256"; \
    sa-update -v --nogpg --updatedir /rules --install "/tmp/$rules"; \
    rm /tmp/sa.tar.gz "/tmp/$rules" "/tmp/$rules.sha256"; \
    find /rules/updates_spamassassin_org -maxdepth 1 -type f -name '*.cf' \
        ! -name local.cf ! -name regression_tests.cf \
        -exec install -m 0644 {} /out/usr/share/spamassassin/ \; ; \
    # What the images do not use: the server spamd with its client, sa-compile
    # (which needs a C compiler), manual pages and documentation.
    rm -rf /out/usr/bin/spamd /out/usr/bin/spamc /out/usr/bin/sa-check_spamd /out/usr/bin/sa-compile \
           /out/usr/share/man /out/usr/share/doc /out/usr/local /out/usr/lib; \
    install -d /out/usr/share/doc/spamassassin; \
    cp LICENSE NOTICE CREDITS /build/spamassassin.pin /out/usr/share/doc/spamassassin/; \
    for f in 10_default_prefs.cf 50_scores.cf 72_active.cf languages user_prefs.template sa-update-pubkey.txt; do \
        test -s "/out/usr/share/spamassassin/$f"; \
    done; \
    # v403.pre loads what reads HTML: without it, no rule sees HTML mail's text.
    grep -q '^loadhandler Mail::SpamAssassin::Handler::HTML' /out/etc/spamassassin/v403.pre; \
    # The folder's other name, as in Debian's package.
    install -d /out/etc/mail /out/var/lib/spamassassin; \
    ln -s ../spamassassin /out/etc/mail/spamassassin; \
    ls -R /out/etc /out/usr/bin

# ---------------------------------------------------------------------------
# perl-base: what the Perl side (maia-cron and maia-scan) shares
# ---------------------------------------------------------------------------
FROM base AS perl-base

ARG DEBIAN_FRONTEND=noninteractive

# SpamAssassin, from the spamassassin stage: process-quarantine.pl,
# load-sa-rules.pl and sa-learn use it here, and maiad in maia-scan.
COPY --from=spamassassin /out/ /

# Perl modules Maia's scripts load, all from Debian's packages:
#   DBI + DBD::mysql, DBD::Pg   every script
#   HTML::Parser, Net::DNS, NetAddr::IP, Mail::DKIM, LWP
#                               SpamAssassin
#   Template, Data::UUID        send-quarantine-digests.pl
#   Text::CSV, Net::LDAP        maiadbtool.pl
#   Crypt::Blowfish             maiad and process-quarantine.pl, only with
#                               $key_file (Maia no longer uses Crypt::CBC)
#   CryptX                      maia-share: the settings hosts share, sealed
#                               under a passphrase (AES-GCM, PBKDF2)
#   IO::Socket::SSL, Authen::SASL   outgoing mail with STARTTLS/SSL and a login
#   Encode::HanExtra            decoders for GB18030 and other Chinese charsets
#                               Perl lacks, for SpamAssassin and maiad alike
#   Net::SMTP, POSIX, Digest::MD5, Getopt::Long, Time::HiRes: core Perl
# The mariadb and psql command-line clients load upstream's schema into an empty
# database (maia-db-init), the way upstream's installer does.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        perl \
        libdbi-perl libdbd-mysql-perl libdbd-pg-perl \
        mariadb-client-core postgresql-client \
        libio-socket-ssl-perl libauthen-sasl-perl \
        libhtml-parser-perl libnet-dns-perl libnetaddr-ip-perl libmail-dkim-perl libwww-perl \
        libtemplate-perl libdata-uuid-perl \
        libtext-csv-perl libnet-ldap-perl \
        libcrypt-blowfish-perl \
        libcryptx-perl \
        libencode-hanextra-perl; \
    # mariadb-dump, for maia-db-check's backup before it changes a database:
    # of Debian's mariadb-client, only that one program, without the twenty
    # others (60 MB). It needs no library mariadb-client-core does not.
    cd /tmp; \
    apt-get download mariadb-client; \
    dpkg-deb --fsys-tarfile mariadb-client_*.deb | tar -x -O ./usr/bin/mariadb-dump >/usr/local/bin/mariadb-dump; \
    chmod 0755 /usr/local/bin/mariadb-dump; \
    rm -f mariadb-client_*.deb; \
    cd /; \
    mariadb-dump --version; \
    rm -rf /var/lib/apt/lists/*; \
    # Scripts run as an unprivileged "maia" user, as in upstream's installers.
    useradd --system --home-dir /var/lib/maia --shell /usr/sbin/nologin maia; \
    install -d -o maia -g maia -m 0755 /var/lib/maia /var/lib/maia/.spamassassin; \
    # /var/lib/maia already exists (the base stage put templates in it).
    chown maia:maia /var/lib/maia; \
    install -d -m 0755 /etc/maia; \
    # SpamAssassin is the version the file names, finds its settings and rules,
    # and nothing brought Debian's along.
    [ "$(perl -MMail::SpamAssassin -e 'print Mail::SpamAssassin::Version()')" = \
      "$(sed -n 's/^VERSION=//p' /usr/share/doc/spamassassin/spamassassin.pin)" ]; \
    if dpkg -s spamassassin >/dev/null 2>&1; then echo "maia: Debian's spamassassin package is installed as well"; exit 1; fi; \
    spamassassin -x --lint

COPY --from=source /src/maia_scripts/ /var/lib/maia/scripts/
COPY --from=source /src/linux/cfg_tpl/maia.conf.tmpl /usr/share/maia/maia.conf.tmpl
COPY perl/MaiaDocker.pm perl/MaiaMail.pm perl/maia-apply-script-fixes /usr/local/lib/maia/
COPY perl/maia-write-conf /usr/local/sbin/maia-write-conf
COPY perl/maia-db-init perl/maia-db-check perl/maia-share /usr/local/bin/
# A SpamAssassin plugin of this image's own, which loads Encode::HanExtra when
# SpamAssassin starts: SpamAssassin does not load it by itself.
COPY perl/MaiaSAEncodings.pm /usr/local/lib/maia/MaiaSAEncodings.pm
COPY perl/maia-encodings.pre /etc/spamassassin/maia-encodings.pre

RUN set -eux; \
    chmod 0644 /usr/local/lib/maia/MaiaDocker.pm /usr/local/lib/maia/MaiaMail.pm \
               /usr/local/lib/maia/MaiaSAEncodings.pm /etc/spamassassin/maia-encodings.pre; \
    chmod 0755 /var/lib/maia/scripts/*.pl /usr/local/sbin/maia-write-conf /usr/local/bin/maia-db-init \
               /usr/local/bin/maia-db-check /usr/local/bin/maia-share /usr/local/lib/maia/maia-apply-script-fixes; \
    # This image's one change to upstream's scripts (described in the script).
    /usr/local/lib/maia/maia-apply-script-fixes /var/lib/maia/scripts; \
    perl -c /usr/local/sbin/maia-write-conf; \
    perl -c /usr/local/bin/maia-db-init; \
    perl -c /usr/local/bin/maia-db-check; \
    perl -c /usr/local/bin/maia-share; \
    # The settings hosts share, sealed under a passphrase, open again
    # (CryptX: AES-GCM, PBKDF2).
    maia-share selftest; \
    # maia-db-check backs a database up with these before changing it.
    command -v mariadb psql mariadb-dump pg_dump; \
    perl -MIO::Compress::Gzip -e 1; \
    # Fail the build if a module the scripts need is missing.
    for m in DBI DBD::mysql DBD::Pg Mail::SpamAssassin Template Data::UUID Text::CSV \
             Net::LDAP::LDIF Crypt::Blowfish Net::SMTP POSIX Digest::MD5 Time::HiRes \
             IO::Socket::SSL Authen::SASL Encode::HanExtra \
             Crypt::AuthEnc::GCM Crypt::KeyDerivation Crypt::PRNG JSON::PP Compress::Zlib; do \
        perl -M"$m" -e 1; \
    done; \
    perl -c /usr/local/lib/maia/MaiaSAEncodings.pm; \
    # With the module loaded, Perl has a decoder for GB18030.
    perl -MEncode -MEncode::HanExtra -e 'Encode::find_encoding("gb18030") or die "no GB18030 decoder\n"'; \
    perl -I/usr/local/lib/maia -MMaiaMail -e 1; \
    # maia.conf's $sa_learn (maiadbtool.pl --expire-bayes runs it) is there.
    test -x "$(perl -I/usr/local/lib/maia -MMaiaDocker=sa_learn -e 'print sa_learn()')"

# One script of this image's own beside upstream's: the weekly clean-up of
# SpamAssassin's sender reputation.
COPY perl/maia-txrep-expire.pl /var/lib/maia/scripts/maia-txrep-expire.pl
RUN set -eux; \
    chmod 0755 /var/lib/maia/scripts/maia-txrep-expire.pl; \
    perl -c /var/lib/maia/scripts/maia-txrep-expire.pl; \
    # SpamAssassin can do what the generated settings ask of it.
    perl -MMail::SpamAssassin::Plugin::TxRep -MMail::SpamAssassin::SQLBasedAddrList -e 1

# ---------------------------------------------------------------------------
# dcc: builds the DCC client programs, only when asked to (MAIA_BUILD_DCC=1)
# ---------------------------------------------------------------------------
# What it leaves in /out is copied into maia-scan: dccproc and cdcc in
# /usr/local/bin, and the DCC home directory /var/dcc with dccifd in its
# libexec folder. Without MAIA_BUILD_DCC=1, /out stays empty.
FROM base AS dcc

ARG DEBIAN_FRONTEND=noninteractive
ARG MAIA_BUILD_DCC
ARG MAIA_DCC_SOURCE

RUN set -eux; \
    mkdir /out; \
    if [ "${MAIA_BUILD_DCC}" != 1 ]; then \
        echo "maia: DCC is not built (MAIA_BUILD_DCC is not 1)"; \
        exit 0; \
    fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl gcc libc6-dev make; \
    rm -rf /var/lib/apt/lists/*; \
    curl -fsSL -o /tmp/dcc.tar.Z "${MAIA_DCC_SOURCE}"; \
    mkdir /tmp/dcc; \
    tar -xzf /tmp/dcc.tar.Z -C /tmp/dcc --strip-components=1; \
    cd /tmp/dcc; \
    # No sendmail milter and no DCC server: the client programs only. The
    # programs are not made set-UID (--disable-sys-inst); in maia-scan the DCC
    # home directory belongs to the "maia" user they run as.
    ./configure --disable-sys-inst --disable-dccm --disable-server \
        --homedir=/var/dcc --bindir=/usr/local/bin --libexecdir=/var/dcc/libexec \
        --with-rundir=/run/dcc --with-installroot=/out; \
    make; \
    make install; \
    test -x /out/usr/local/bin/dccproc; \
    test -x /out/var/dcc/libexec/dccifd; \
    cp LICENSE /out/var/dcc/LICENSE; \
    /out/usr/local/bin/dccproc -V || true

# ---------------------------------------------------------------------------
# maia-cron: Maia's maintenance scripts on a schedule
# ---------------------------------------------------------------------------
FROM perl-base AS maia-cron

ARG DEBIAN_FRONTEND=noninteractive

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends cron; \
    rm -rf /var/lib/apt/lists/*; \
    # Only Maia's jobs run here: drop Debian's stock cron jobs.
    rm -f /etc/cron.d/* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/*; \
    # pam_loginuid cannot work in a container and would stop cron from running jobs.
    if [ -f /etc/pam.d/cron ]; then \
        sed -i -E 's/^(session\s+)required(\s+pam_loginuid\.so)/\1optional\2/' /etc/pam.d/cron; \
    fi

COPY cron/maia-cron-run cron/maia-mail-check /usr/local/bin/
COPY cron/entrypoint.sh /usr/local/bin/maia-cron-entrypoint

RUN set -eux; \
    chmod 0755 /usr/local/bin/maia-cron-run /usr/local/bin/maia-mail-check \
               /usr/local/bin/maia-cron-entrypoint; \
    perl -c /usr/local/bin/maia-mail-check; \
    # The stock schedule is one cron accepts.
    crontab -u root /usr/share/maia/local/cron/crontab; \
    crontab -u root -r; \
    # SpamAssassin's files as this image has them. A file of your own may take
    # the place of one of these; when yours is gone, this copy comes back.
    install -d /usr/share/maia/spamassassin-dist; \
    find /etc/spamassassin -maxdepth 1 -type f -exec cp -p {} /usr/share/maia/spamassassin-dist/ \; ; \
    # Compile the scheduled scripts against the installed modules (no database needed).
    cd /var/lib/maia/scripts; \
    for s in maiadbtool.pl expire-quarantine-cache.pl stats-snapshot.pl process-quarantine.pl \
             send-quarantine-reminders.pl send-quarantine-digests.pl; do \
        perl -c "$s"; \
    done

STOPSIGNAL SIGTERM
ENTRYPOINT ["maia-cron-entrypoint"]
CMD ["cron"]

# ---------------------------------------------------------------------------
# clamav: ClamAV built from its release source, for maia-scan
# ---------------------------------------------------------------------------
# It goes where Debian's packages put it (programs in /usr/bin and /usr/sbin,
# libraries in /usr/lib/<multiarch>, settings in /etc/clamav, signatures in
# /var/lib/clamav), linked to Debian's own OpenSSL, curl, libxml2 and the
# like, so that their security updates reach it. /out holds what maia-scan
# copies: the programs it uses (clamd, freshclam, clamscan, clamdscan,
# sigtool, clamconf), the libraries, ClamAV's certificate for checking
# signature downloads, its license texts, and in
# /usr/share/maia/clamav-runtime-packages the Debian packages of the
# libraries it links to.
FROM debian:${DEBIAN_TAG} AS clamav

ARG DEBIAN_FRONTEND=noninteractive
ARG CLAMAV_VERSION
ARG CLAMAV_SHA256
ARG CLAMAV_RUST_VERSION
ARG MAIA_CLAMAV_RAR

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl \
        cmake make gcc g++ libc6-dev pkg-config rustup \
        libssl-dev libcurl4-openssl-dev zlib1g-dev libbz2-dev libxml2-dev \
        libpcre2-dev libjson-c-dev libncurses-dev; \
    rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    export RUSTUP_HOME=/opt/rust/rustup CARGO_HOME=/opt/rust/cargo; \
    rustup toolchain install "${CLAMAV_RUST_VERSION}" --profile minimal; \
    PATH="$(dirname "$(rustup which --toolchain "${CLAMAV_RUST_VERSION}" rustc)"):$PATH"; \
    export PATH; \
    rustc --version; cargo --version; \
    curl -fsSL -o /tmp/clamav.tar.gz \
        "https://github.com/Cisco-Talos/clamav/releases/download/clamav-${CLAMAV_VERSION}/clamav-${CLAMAV_VERSION}.tar.gz"; \
    echo "${CLAMAV_SHA256}  /tmp/clamav.tar.gz" | sha256sum -c -; \
    mkdir /src; \
    tar -xzf /tmp/clamav.tar.gz -C /src --strip-components=1; \
    rm /tmp/clamav.tar.gz; \
    case "${MAIA_CLAMAV_RAR}" in 1) unrar=ON ;; 0) unrar=OFF ;; \
        *) echo "maia: MAIA_CLAMAV_RAR must be 0 or 1"; exit 1 ;; esac; \
    # No tests, milter, on-access scanner, systemd or manual pages; the
    # bytecode signatures run in ClamAV's interpreter, as in Debian's build.
    # Its Rust parts build from the crates that come with the source.
    cmake -S /src -B /build \
        -D CMAKE_BUILD_TYPE=Release \
        -D CMAKE_INSTALL_PREFIX=/usr \
        -D CMAKE_INSTALL_LIBDIR="lib/$(gcc -dumpmachine)" \
        -D APP_CONFIG_DIRECTORY=/etc/clamav \
        -D DATABASE_DIRECTORY=/var/lib/clamav \
        -D CLAMAV_USER=clamav -D CLAMAV_GROUP=clamav \
        -D ENABLE_UNRAR="$unrar" \
        -D ENABLE_JSON_SHARED=ON \
        -D BYTECODE_RUNTIME=interpreter \
        -D ENABLE_TESTS=OFF -D ENABLE_MILTER=OFF -D ENABLE_CLAMONACC=OFF \
        -D ENABLE_SYSTEMD=OFF -D ENABLE_MAN_PAGES=OFF -D ENABLE_EXAMPLES=OFF \
        -D ENABLE_STATIC_LIB=OFF -D ENABLE_SHARED_LIB=ON; \
    cmake --build /build -j "$(nproc)"; \
    DESTDIR=/out cmake --install /build; \
    # What maia-scan does not use: headers, pkg-config files, the static
    # library and the unversioned names that only building against ClamAV
    # needs, clamav-config, its HTML manual, the sample settings (the image
    # has its own), and the programs that need a terminal, report to Talos or
    # test bytecode signatures. The rest without debugging symbols, as
    # Debian's packages have it.
    rm -rf /out/usr/include "/out/usr/lib/$(gcc -dumpmachine)/pkgconfig" /out/usr/share/doc; \
    rm -f /out/usr/bin/clamav-config /out/usr/bin/clamdtop /out/usr/bin/clamsubmit /out/usr/bin/clambc \
          /out/etc/clamav/*.sample; \
    find /out -name '*.a' -delete; \
    find /out -type l -name 'lib*.so' -delete; \
    find /out -type f \( -name '*.so.*' -o -perm -u+x \) -exec strip --strip-unneeded {} +; \
    test -x /out/usr/sbin/clamd; \
    for p in freshclam clamscan clamdscan sigtool clamconf; do test -x "/out/usr/bin/$p"; done; \
    test -s /out/etc/clamav/certs/clamav.crt; \
    # The license texts: ClamAV's (GPLv2), the third parties' it includes,
    # and with RAR support UnRAR's.
    install -d /out/usr/share/doc/clamav; \
    cp -R /src/COPYING.txt /src/COPYING /out/usr/share/doc/clamav/; \
    if [ "$unrar" = ON ]; then \
        ls /out/usr/lib/*/libclamunrar.so.* /out/usr/lib/*/libclamunrar_iface.so.*; \
        grep -q -i 'unrar' /out/usr/share/doc/clamav/COPYING/COPYING.unrar; \
    else \
        rm -f /out/usr/share/doc/clamav/COPYING/COPYING.unrar; \
        if ls /out/usr/lib/*/libclamunrar* >/dev/null 2>&1; then \
            echo "maia: libclamunrar was built although MAIA_CLAMAV_RAR=0"; exit 1; \
        fi; \
    fi; \
    # The Debian packages of the libraries it is linked to, for maia-scan to
    # install: those of ClamAV's own libraries are in /out.
    install -d /out/usr/share/maia; \
    find /out -type f \( -name '*.so*' -o -perm -u+x \) -exec sh -c \
        'LD_LIBRARY_PATH="$(echo /out/usr/lib/*)" ldd "$1" 2>/dev/null' sh {} \; \
        | awk '$2 == "=>" && $3 ~ /^\// && $3 !~ /^\/out\// { print $3 }' | sort -u \
        | while read -r lib; do dpkg -S "$(realpath "$lib")" 2>/dev/null || dpkg -S "$lib"; done \
        | cut -d: -f1 | sort -u >/out/usr/share/maia/clamav-runtime-packages; \
    cat /out/usr/share/maia/clamav-runtime-packages; \
    grep -qx -e libssl3t64 -e libssl3 /out/usr/share/maia/clamav-runtime-packages; \
    LD_LIBRARY_PATH="$(echo /out/usr/lib/*)" /out/usr/bin/clamscan --version | grep -Eq "^ClamAV ${CLAMAV_VERSION}(/|$)"

# ---------------------------------------------------------------------------
# maia-scan: the mail filter (maiad) with ClamAV and SpamAssassin
# ---------------------------------------------------------------------------
FROM perl-base AS maia-scan

ARG DEBIAN_FRONTEND=noninteractive
ARG MAIA_CLAMAV_RAR
ARG CLAMAV_VERSION

# ClamAV, from the clamav stage.
COPY --from=clamav /out/ /

# What maiad needs beyond perl-base, following upstream's Debian 13 installer:
#   Perl modules   MIME::Tools, Net::Server, Archive::Zip, Convert::TNEF,
#                  Convert::UUlib, Unix::Syslog; for SpamAssassin's tests: SPF,
#                  DKIM, Razor, Net::CIDR::Lite, Encode::Detect, LWP
#   pyzor          the Pyzor client SpamAssassin runs for each message
#   ClamAV         the libraries the clamav stage's build is linked to
#   unpackers      for looking inside attachments
#   gpg, curl      sa-update checks and fetches SpamAssassin rule updates
# The packages in the second list are helpful but not required; Debian may not
# carry every one of them, so a missing one is reported and skipped. (Three
# that upstream's installer names are not in Debian 13 at all: Digest::SHA1,
# IP::Country and ripole.)
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libmime-tools-perl libnet-server-perl libarchive-zip-perl \
        libconvert-tnef-perl libconvert-uulib-perl libunix-syslog-perl \
        libmail-spf-perl libmail-dkim-perl libnet-cidr-lite-perl \
        libencode-detect-perl libwww-perl razor pyzor \
        $(cat /usr/share/maia/clamav-runtime-packages) \
        file bzip2 cpio lzop cabextract \
        gpg gpg-agent curl; \
    for optional in liblwp-protocol-https-perl \
                    arc arj nomarch lhasa pax rpm2cpio unrar-free 7zip; do \
        apt-get install -y --no-install-recommends "$optional" \
            || echo "maia: optional package $optional is not available; skipped"; \
    done; \
    # ClamAV's RAR support (see MAIA_CLAMAV_RAR at the top): its license asks
    # that the license text travels with it.
    if [ "$MAIA_CLAMAV_RAR" = 1 ]; then \
        grep -q -i 'unrar' /usr/share/doc/clamav/COPYING/COPYING.unrar \
            || { echo "maia: the UnRAR license of ClamAV's RAR support is not in the image"; exit 1; }; \
    fi; \
    rm -rf /var/lib/apt/lists/*; \
    # The account clamd and freshclam run as, which Debian's packages made.
    groupadd --system clamav; \
    useradd --system --gid clamav --home-dir /var/lib/clamav --no-create-home \
        --shell /usr/sbin/nologin clamav; \
    ldconfig; \
    # ClamAV finds every library it loads, and is the version built.
    for f in /usr/sbin/clamd /usr/bin/freshclam /usr/bin/clamscan /usr/bin/clamdscan \
             /usr/bin/sigtool /usr/bin/clamconf /usr/lib/*/libclam*.so.*; do \
        [ -e "$f" ] || continue; \
        ! ldd "$f" | grep 'not found' || { echo "maia: $f lacks a library"; exit 1; }; \
    done; \
    clamscan --version | grep -Eq "^ClamAV ${CLAMAV_VERSION}(/|$)" \
        || { echo "maia: ClamAV is not ${CLAMAV_VERSION}"; exit 1; }; \
    # Signatures arrive at run time, into a volume; none ship in the image.
    rm -rf /var/lib/clamav/*; \
    install -d -o clamav -g clamav -m 0755 /var/lib/clamav /run/clamav; \
    # maiad unpacks each message here; clamd reads it through the clamav group.
    install -d -o maia -g clamav -m 2775 /var/lib/maia/tmp; \
    install -d -o maia -g maia -m 0755 /var/lib/maia/.razor /var/lib/maia/.pyzor; \
    command -v pyzor; \
    # sa-update verifies rule updates against SpamAssassin's signing key.
    sa-update --import /usr/share/spamassassin/sa-update-pubkey.txt; \
    gpgconf --homedir /etc/spamassassin/sa-update-keys --kill gpg-agent || true

# maiad is started as root, so it goes where only root can change it, not in
# /var/lib/maia, the home of the maia user it runs as, where upstream's
# installers used to put it.
COPY --from=source /src/linux/maiad /usr/local/sbin/maiad
COPY --from=source /src/linux/cfg_tpl/maiad.conf.tmpl /usr/share/maia/maiad.conf.tmpl
# Rules that let SpamAssassin score ClamAV's junk-mail signatures (as upstream
# installs them).
COPY --from=source /src/files/clamav.cf /src/files/sanesecurity.cf /etc/spamassassin/
COPY scan/10_maia_pyzor.cf /etc/spamassassin/10_maia_pyzor.cf
# DCC's programs, if the build was told to make them; nothing otherwise.
COPY --from=dcc /out/ /
COPY scan/10_maia_dcc.cf scan/maia-dcc.pre /usr/share/maia/dcc/

COPY scan/clamd.conf scan/freshclam.conf /etc/clamav/
# A small RAR archive holding one harmless text file, and a signature for that
# text: with them the build, and anyone later, can see whether ClamAV reads RAR.
# A 7z archive of the same kind, for the 7-Zip program.
COPY scan/selftest/ /usr/share/maia/selftest/
COPY scan/maia-write-maiad-conf /usr/local/sbin/maia-write-maiad-conf
COPY scan/maia-scan-run scan/maia-scan-healthcheck scan/maia-scan-probe scan/maia-scan-logwatch \
     scan/maia-scan-dns-check scan/maia-sa-update scan/maia-sa-clean /usr/local/bin/
COPY scan/entrypoint.sh /usr/local/bin/maia-scan-entrypoint

RUN set -eux; \
    chown root:root /usr/local/sbin/maiad; \
    chmod 0755 /usr/local/sbin/maiad /usr/local/sbin/maia-write-maiad-conf \
               /usr/local/bin/maia-scan-run /usr/local/bin/maia-scan-healthcheck \
               /usr/local/bin/maia-scan-probe /usr/local/bin/maia-scan-logwatch \
               /usr/local/bin/maia-scan-dns-check /usr/local/bin/maia-sa-update /usr/local/bin/maia-sa-clean \
               /usr/local/bin/maia-scan-entrypoint; \
    chmod 0644 /etc/clamav/clamd.conf /etc/clamav/freshclam.conf \
               /etc/spamassassin/clamav.cf /etc/spamassassin/sanesecurity.cf; \
    chmod 0755 /usr/share/maia/selftest; chmod 0644 /usr/share/maia/selftest/*; \
    # ClamAV has to find the text inside the RAR archive; a libclamunrar that
    # this ClamAV can not load would otherwise go unnoticed.
    if [ "$MAIA_CLAMAV_RAR" = 1 ]; then \
        clamscan --no-summary -d /usr/share/maia/selftest/rar-member.hdb \
                 /usr/share/maia/selftest/rar-member.rar | tee /tmp/rar-selftest || true; \
        grep -q 'Maia-Selftest-Rar-Member.*FOUND' /tmp/rar-selftest \
            || { echo "maia: ClamAV does not read RAR archives although libclamunrar is installed"; exit 1; }; \
        rm -f /tmp/rar-selftest; \
    fi; \
    # unrar itself, in place of unrar-free, for maiad to unpack RAR archives
    # with. It is under the same license as ClamAV's RAR support, so the same
    # setting decides and the same care is taken of its license text. It only
    # goes in when the maiad being built can read what it prints: a maiad
    # that can not would unpack nothing and still drop the archive, where
    # with unrar-free it at least hands the archive on to ClamAV.
    if [ "$MAIA_CLAMAV_RAR" = 1 ] && grep -q '^sub do_unrar_members' /usr/local/sbin/maiad; then \
        # From Debian's non-free section; only this image gets that section.
        sed -i -E 's/^(Components:[[:space:]]*main)[[:space:]]*$/\1 non-free/' \
            /etc/apt/sources.list.d/debian.sources; \
        grep -q '^Components:.*non-free' /etc/apt/sources.list.d/debian.sources \
            || { echo "maia: could not turn on Debian's non-free section for unrar"; exit 1; }; \
        apt-get update; \
        apt-get install -y --no-install-recommends unrar; \
        apt-get purge -y unrar-free || true; \
        rm -rf /var/lib/apt/lists/*; \
        grep -q -i 'unrar' /usr/share/doc/unrar/copyright \
            || { echo "maia: unrar's copyright file, with its license terms, is not in the image"; exit 1; }; \
        unrar v /usr/share/maia/selftest/rar-member.rar | grep -q 'maia-rar-selftest.txt' \
            || { echo "maia: unrar does not list the RAR self-test archive"; exit 1; }; \
        unrar p -inul /usr/share/maia/selftest/rar-member.rar maia-rar-selftest.txt | grep -q 'Maia Mailguard self-test file' \
            || { echo "maia: unrar does not extract from the RAR self-test archive"; exit 1; }; \
        echo "maia: RAR archives are unpacked with unrar"; \
    elif [ "$MAIA_CLAMAV_RAR" = 1 ]; then \
        echo "maia: this maiad can not read unrar's listing; RAR archives are left to ClamAV"; \
    fi; \
    # 7-Zip: a maiad that has the 7-Zip decoder unpacks 7z, xz, lzma, zst and
    # ISO files with it, which it otherwise hands to ClamAV unopened, and
    # tries it first on ZIP archives. Such a maiad finds the program through
    # $sevenzip in its maiad.conf template; make sure that all three are
    # there and that the program works. A maiad without the decoder does
    # not look for the program, and nothing changes for it.
    if grep -q '^sub do_7zip' /usr/local/sbin/maiad; then \
        grep -q '^\$sevenzip' /usr/share/maia/maiad.conf.tmpl \
            || { echo "maia: this maiad has the 7-Zip decoder, but its maiad.conf template does not set \$sevenzip"; exit 1; }; \
        sevenzip=$(command -v 7zz || command -v 7z || true); \
        [ -n "$sevenzip" ] \
            || { echo "maia: this maiad has the 7-Zip decoder, but neither 7zz nor 7z is in the image"; exit 1; }; \
        "$sevenzip" l -slt /usr/share/maia/selftest/7z-member.7z | grep -q '^Path = maia-7z-selftest.txt' \
            || { echo "maia: $sevenzip does not list the 7z self-test archive"; exit 1; }; \
        "$sevenzip" x -so /usr/share/maia/selftest/7z-member.7z | grep -q 'Maia Mailguard self-test file' \
            || { echo "maia: $sevenzip does not extract from the 7z self-test archive"; exit 1; }; \
        echo "maia: 7z, xz, lzma, zst and ISO files are unpacked with 7-Zip ($sevenzip)"; \
    else \
        echo "maia: this maiad has no 7-Zip decoder; 7z, xz, lzma, zst and ISO files are left to ClamAV"; \
    fi; \
    perl -c /usr/local/sbin/maia-write-maiad-conf; \
    perl -c /usr/local/bin/maia-scan-probe; \
    perl -c /usr/local/bin/maia-scan-logwatch; \
    perl -c /usr/local/bin/maia-scan-dns-check; \
    bash -n /usr/local/bin/maia-sa-update; \
    perl -c /usr/local/bin/maia-sa-clean; \
    # The example channel file is KAM's, and its key the one KAM publishes.
    maia-sa-update --check /usr/share/maia/local/spamassassin/channel.d/KAM_channel.conf.example \
        | grep -q 'kam.sa-channels.mcgrail.com, whose updates must be signed with key 21D97142272C9066FCAA792B4A156DA524C063D8$'; \
    bash -n /usr/local/bin/maia-scan-run; \
    # maiad compiles with every module it needs (it runs in taint mode, as upstream ships it).
    head -n 1 /usr/local/sbin/maiad; \
    perl -T -c /usr/local/sbin/maiad; \
    # Whoever can change maiad, or a directory on its path, can replace it,
    # and root would run the replacement at maiad's next start. So maiad and
    # every directory above it are root's and not writable by group or
    # others, and nothing is left at its old path in the maia user's home.
    for p in /usr/local/sbin/maiad /usr/local/sbin /usr/local /usr /; do \
        [ ! -L "$p" ] || { echo "maia: $p is a symbolic link"; exit 1; }; \
        [ "$(stat -c %u "$p")" = 0 ] || { echo "maia: $p is not owned by root"; exit 1; }; \
        [ $(( 0$(stat -c %a "$p") & 022 )) = 0 ] || { echo "maia: $p is writable by group or others"; exit 1; }; \
    done; \
    if [ -e /var/lib/maia/maiad ] || [ -L /var/lib/maia/maiad ]; then \
        echo "maia: something is at maiad's old path, /var/lib/maia/maiad"; exit 1; \
    fi; \
    command -v clamd freshclam sa-update; \
    clamd --version; \
    chmod 0644 /etc/spamassassin/10_maia_pyzor.cf; \
    # With DCC built in: its home directory belongs to the user maiad runs as,
    # and SpamAssassin is told to use it.
    if [ -x /usr/local/bin/dccproc ]; then \
        install -d -o maia -g maia -m 0755 /run/dcc; \
        chown -R maia:maia /var/dcc; \
        install -m 0644 /usr/share/maia/dcc/10_maia_dcc.cf /etc/spamassassin/10_maia_dcc.cf; \
        install -m 0644 /usr/share/maia/dcc/maia-dcc.pre /etc/spamassassin/maia-dcc.pre; \
        echo "maia: this image has DCC"; \
    fi; \
    # SpamAssassin's files as this image has them. A file of your own may take
    # the place of one of these; when yours is gone, this copy comes back.
    install -d /usr/share/maia/spamassassin-dist; \
    find /etc/spamassassin -maxdepth 1 -type f -exec cp -p {} /usr/share/maia/spamassassin-dist/ \; ; \
    # SpamAssassin reads this image's own settings without complaint.
    spamassassin --lint

# Mail in from your mail server (LMTP).
EXPOSE 10024
# Virus signatures, SpamAssassin rule updates, the Razor identity.
VOLUME ["/var/lib/clamav", "/var/lib/spamassassin"]
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=10s --start-period=10m --retries=3 \
    CMD ["maia-scan-healthcheck"]

ENTRYPOINT ["maia-scan-entrypoint"]
CMD ["scan"]

# ---------------------------------------------------------------------------
# rspamd-key: the signing key of rspamd's own Debian packages (nothing from
# this stage ships but the key)
# ---------------------------------------------------------------------------
FROM debian:${DEBIAN_TAG} AS rspamd-key

# The key is fetched from rspamd's site over HTTPS, and a key without this
# fingerprint stops the build: the fingerprint of the key rspamd served when
# this was written (December 2026). Should rspamd change its key, check the
# new one with rspamd and change it here; set it empty to take whatever key
# the site serves.
ARG RSPAMD_KEY_URL=https://rspamd.com/apt-stable/gpg.key
ARG RSPAMD_KEY_FINGERPRINT=3FA347D5E599BE4595CA2576FFA232EDBF21E25E

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl gpg; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /out; \
    curl -fsSL -o /out/rspamd.asc "${RSPAMD_KEY_URL}"; \
    fingerprints=$(gpg --show-keys --with-colons /out/rspamd.asc | awk -F: '$1 == "fpr" { print $10 }'); \
    printf '%s\n' "$fingerprints" >/out/rspamd.fingerprint; \
    echo "maia: rspamd's package signing key: $(tr '\n' ' ' </out/rspamd.fingerprint)"; \
    if [ -n "${RSPAMD_KEY_FINGERPRINT}" ]; then \
        printf '%s\n' "$fingerprints" | grep -qx "${RSPAMD_KEY_FINGERPRINT}" \
            || { echo "maia: rspamd's key is not the expected ${RSPAMD_KEY_FINGERPRINT}"; exit 1; }; \
    fi

# ---------------------------------------------------------------------------
# maia-rspamd: rspamd, asked by maiad as well as SpamAssassin, for comparison
# only, and taught what users confirm by process-quarantine.pl
# (compose.rspamd.yaml)
# ---------------------------------------------------------------------------
FROM base AS maia-rspamd

ARG DEBIAN_FRONTEND=noninteractive

# rspamd from its own Debian repository (apt-stable), whose packages follow
# its releases: Debian 13's own rspamd is a much older version. apt checks
# every package against the key from the stage above.
COPY --from=rspamd-key /out/rspamd.asc /etc/apt/keyrings/rspamd.asc
# Its fingerprint(s), for anyone who wants to compare them with rspamd's.
COPY --from=rspamd-key /out/rspamd.fingerprint /usr/share/maia/rspamd-key.fingerprint
RUN set -eux; \
    chmod 0644 /etc/apt/keyrings/rspamd.asc /usr/share/maia/rspamd-key.fingerprint; \
    . /etc/os-release; \
    printf 'Types: deb\nURIs: https://rspamd.com/apt-stable/\nSuites: %s\nComponents: main\nSigned-By: /etc/apt/keyrings/rspamd.asc\n' \
        "$VERSION_CODENAME" >/etc/apt/sources.list.d/rspamd.sources; \
    apt-get update; \
    apt-get install -y --no-install-recommends rspamd; \
    rm -rf /var/lib/apt/lists/*; \
    # The package's own folders, whatever an install left there.
    rm -rf /var/lib/rspamd/* /var/log/rspamd/*; \
    getent passwd _rspamd

COPY rspamd/entrypoint.sh /usr/local/bin/maia-rspamd-entrypoint
COPY rspamd/maia-rspamd-healthcheck /usr/local/bin/maia-rspamd-healthcheck

RUN set -eux; \
    chmod 0755 /usr/local/bin/maia-rspamd-entrypoint /usr/local/bin/maia-rspamd-healthcheck; \
    rspamd --version; \
    perl -c /usr/local/bin/maia-rspamd-healthcheck; \
    # rspamd's own settings, before this image adds any, are sound.
    rspamadm configtest

# 11333: the scan worker, for maiad. 11334: the controller, for
# process-quarantine.pl and the web interface (compose.rspamd-ui.yaml).
EXPOSE 11333 11334
# Statistics, caches and compiled rules; the Bayes data is in Valkey.
VOLUME ["/var/lib/rspamd"]
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=10s --start-period=2m --retries=3 \
    CMD ["maia-rspamd-healthcheck"]

ENTRYPOINT ["maia-rspamd-entrypoint"]
CMD ["rspamd"]

# ---------------------------------------------------------------------------
# maia-valkey: Valkey, where rspamd keeps its Bayes data (compose.rspamd.yaml)
# ---------------------------------------------------------------------------
FROM base AS maia-valkey

ARG DEBIAN_FRONTEND=noninteractive

# Debian 13's own Valkey (the 8.1 series). Valkey carries on Redis under the
# BSD license; rspamd talks to it as to Redis.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends valkey-server; \
    rm -rf /var/lib/apt/lists/*; \
    rm -rf /var/lib/valkey/*; \
    getent passwd valkey; \
    command -v valkey-server valkey-cli setpriv

COPY valkey/entrypoint.sh /usr/local/bin/maia-valkey-entrypoint
COPY valkey/maia-valkey-healthcheck /usr/local/bin/maia-valkey-healthcheck

RUN set -eux; \
    chmod 0755 /usr/local/bin/maia-valkey-entrypoint /usr/local/bin/maia-valkey-healthcheck; \
    valkey-server --version

EXPOSE 6379
VOLUME ["/var/lib/valkey"]
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=10s --timeout=5s --start-period=1m --retries=3 \
    CMD ["maia-valkey-healthcheck"]

ENTRYPOINT ["maia-valkey-entrypoint"]
CMD ["valkey"]
