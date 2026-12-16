#!/bin/sh
# install-modules.sh COMPOSER.PHAR PROJECT OUT
#
# Image build only, in a stage of its own: installs the PEAR modules the web
# interface loads with Composer, from the lock file, and leaves in OUT what
# the image takes: vendor/, composer.json and composer.lock.
#
#   COMPOSER.PHAR  Composer, already checked against its checksum
#   PROJECT        the folder holding composer.json and composer.lock
#   OUT            where the result goes
#
# The same script builds the Linux and the FreeBSD image, so both get the
# same files from the same lock file.
set -eu

composer=$1
project=$2
out=$3

# No questions, no plugins or scripts of the packages, and no call to
# Packagist: with a lock file Composer needs none, and its report of what was
# installed is switched off in composer.json (notify-on-install).
export COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_NO_INTERACTION=1 COMPOSER_NO_AUDIT=1
export COMPOSER_HOME=/tmp/maia-composer-home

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
