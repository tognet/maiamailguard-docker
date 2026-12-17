#!/bin/sh
# install-modules.sh COMPOSER.PHAR PROJECT OUT
#
# Image build only, in a stage of its own: installs the PEAR modules the web
# interface loads with Composer, from the lock file, and leaves in OUT what
# the image takes: vendor/, composer.json and composer.lock.
#
#   COMPOSER.PHAR  Composer, already checked against its checksum
#   PROJECT        a copy of files/composer from Maia's source: composer.json,
#                  composer.lock, and the packages Maia holds itself
#   OUT            where the result goes
#
# The same script builds the Linux and the FreeBSD image, so both get the
# same files from the same lock file.
set -eu

composer=$1
project=$2
out=$3

# No questions, no plugins or scripts of the packages.
export COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_NO_INTERACTION=1 COMPOSER_NO_AUDIT=1
export COMPOSER_HOME=/tmp/maia-composer-home

# Nothing is asked of Packagist. Composer 2.11 fetches Packagist's lists of
# packages to block even when it installs from a lock file; those lists are
# for making a lock file, not for installing from one. "policy": false, in
# Composer's own settings for this run, switches that off, as Maia's
# installers do. The report of what was installed is off in composer.json
# (notify-on-install). So github.com is the one site this needs.
mkdir -p "$COMPOSER_HOME"
echo '{"config": {"policy": false}}' >"$COMPOSER_HOME/config.json"

cd "$project"

# composer.lock must be the one made from this composer.json: validate stops
# with status 2 when composer.json was changed without updating it.
php "$composer" --no-plugins validate --no-check-publish

# By Git (--prefer-source): each module is the commit the lock file names,
# cloned from its repository. Downloads as archives would go through GitHub's
# API, which limits how many an address may make in an hour.
php "$composer" --no-plugins install --no-dev --prefer-source --no-scripts --no-progress

# Git's own data, and what no page loads.
find vendor -name .git -prune -exec rm -rf {} +
for dir in vendor/pear/*/tests vendor/pear/*/docs vendor/pear/*/examples; do
    if [ -d "$dir" ]; then rm -rf "$dir"; fi
done

mkdir -p "$out"
rm -rf "$out/vendor"
cp -R vendor "$out/vendor"
cp composer.json composer.lock "$out/"
chmod -R u=rwX,go=rX "$out"
test -s "$out/vendor/autoload.php"
