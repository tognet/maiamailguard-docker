<?php
/*
 * Shared by the web container's command-line tools (maia-create-admin,
 * maia-mail-check): error handling, and setting the scene so that Maia's own
 * PHP code loads as it would for a web request under one of the URL paths.
 *
 * Maia's files must be loaded from the top level of the calling script (their
 * settings are global variables), so this file only prepares; the caller does
 *   chdir($root); require_once './core.php'; require_once './maia_db.php';
 */

ini_set('display_errors', 'stderr');
error_reporting(E_ERROR | E_PARSE | E_CORE_ERROR | E_COMPILE_ERROR | E_USER_ERROR | E_RECOVERABLE_ERROR);

function maia_cli_fail(string $message): never
{
    while (ob_get_level() > 0) {
        ob_end_clean();
    }
    fwrite(STDERR, ($GLOBALS['maia_cli_name'] ?? 'maia') . ": $message\n");
    exit(1);
}

function maia_cli_normal_path(string $raw): string
{
    $name = trim($raw, '/');
    if ($name !== '' && !preg_match('/^[A-Za-z0-9_-]+$/', $name)) {
        maia_cli_fail("'$raw' is not a URL path such as /mail");
    }
    return '/' . $name;
}

/**
 * Picks the instance (URL path) to act as and fills $_SERVER for it.
 * $path_arg is the --path argument, or null for the main path.
 * Returns [path, path as a URL prefix ("" for "/"), Maia's directory].
 */
function maia_cli_prepare(?string $path_arg): array
{
    $paths = [maia_cli_normal_path(((string) getenv('MAIA_URL_PATH')) ?: '/maia')];
    foreach (preg_split('/[\s,]+/', (string) getenv('MAIA_EXTRA_PATHS'), -1, PREG_SPLIT_NO_EMPTY) as $extra) {
        $paths[] = maia_cli_normal_path($extra);
    }
    if ($path_arg === null) {
        $path = $paths[0];
    } else {
        $path = maia_cli_normal_path($path_arg);
        if (!in_array($path, $paths, true)) {
            maia_cli_fail("the web interface is not served at $path (it is served at: " . implode(' ', $paths) . ')');
        }
    }
    $prefix = $path === '/' ? '' : $path;
    $root   = rtrim(((string) getenv('MAIA_WEB_ROOT')) ?: '/var/www/maia', '/');

    $_SERVER['SCRIPT_NAME']     = $prefix . '/index.php';
    $_SERVER['PHP_SELF']        = $prefix . '/index.php';
    $_SERVER['SCRIPT_FILENAME'] = $root . '/index.php';
    $_SERVER['HTTP_HOST']       = 'localhost';
    $_SERVER['SERVER_NAME']     = 'localhost';

    return [$path, $prefix, $root];
}
