<?php
/*
 * Maia Mailguard web interface - container configuration.
 *
 * Settings are layered:
 *   1. config.php.dist             upstream defaults (protection levels, auth_* ...)
 *   2. environment variables       MAIA_* (see docs/settings.md)
 *   3. config.local.php            your own file, for anything else (e.g.
 *                                  LDAP settings, protection levels):
 *                                  /opt/maia/web/config.local.php on the host
 *
 * One copy of the code can be served at several URL paths: MAIA_URL_PATH and,
 * optionally, MAIA_EXTRA_PATHS. A request under an extra path, say /hostedmail,
 * reads MAIA_INSTANCE_HOSTEDMAIL_<SETTING> first and falls back to
 * MAIA_<SETTING>. That is how one path can use IMAP logins and another Maia's
 * own passwords, against the same database.
 */

require __DIR__ . '/config.php.dist';

// --- Which instance is this request for? -----------------------------------
// $maia_instance is the URL path without slashes ("maia", "hostedmail", ...).
$maia_instance          = trim(((string) getenv('MAIA_URL_PATH')) ?: '/maia', '/');
$maia_instance_is_extra = false;
$maia_script            = $_SERVER['SCRIPT_NAME'] ?? '';
foreach (preg_split('/[\s,]+/', (string) getenv('MAIA_EXTRA_PATHS'), -1, PREG_SPLIT_NO_EMPTY) as $maia_path) {
    $maia_path = trim($maia_path, '/');
    if ($maia_path !== '' && strpos($maia_script, '/' . $maia_path . '/') === 0) {
        $maia_instance          = $maia_path;
        $maia_instance_is_extra = true;
        break;
    }
}
$maia_instance_prefix = $maia_instance_is_extra
    ? 'MAIA_INSTANCE_' . strtoupper(strtr($maia_instance, '-', '_')) . '_'
    : null;

$maia_env = static function (string $name, ?string $default = null) use ($maia_instance_prefix): ?string {
    if ($maia_instance_prefix !== null && strncmp($name, 'MAIA_', 5) === 0) {
        $value = getenv($maia_instance_prefix . substr($name, 5));
        if ($value !== false && $value !== '') {
            return $value;
        }
    }
    $value = getenv($name);
    return ($value === false || $value === '') ? $default : $value;
};
$maia_env_bool = static function (string $name, bool $default) use ($maia_env): bool {
    $value = $maia_env($name);
    return $value === null ? $default : in_array(strtolower($value), ['1', 'true', 'yes', 'on'], true);
};

// --- Database (PDO) --------------------------------------------------------
$maia_db_host = $maia_env('MAIA_DB_HOST');
if ($maia_db_host === null) {
    die('Maia: MAIA_DB_HOST is not set for this container.');
}

$maia_db_type = strtolower($maia_env('MAIA_DB_TYPE', 'mysql'));
if (in_array($maia_db_type, ['mysql', 'mariadb'], true)) {
    // Same form as upstream's config.php.dist.
    $maia_sql_dsn = sprintf(
        'mysql:host=%s;port=%d;dbname=%s;charset=utf8mb4',
        $maia_db_host,
        (int) $maia_env('MAIA_DB_PORT', '3306'),
        $maia_env('MAIA_DB_NAME', 'maia')
    );
} elseif (in_array($maia_db_type, ['pgsql', 'pg', 'postgres', 'postgresql'], true)) {
    $maia_sql_dsn = sprintf(
        'pgsql:host=%s;port=%d;dbname=%s',
        $maia_db_host,
        (int) $maia_env('MAIA_DB_PORT', '5432'),
        $maia_env('MAIA_DB_NAME', 'maia')
    );
    if ($maia_env('MAIA_DB_SSLMODE') !== null) {
        // disable | allow | prefer | require | verify-ca | verify-full
        $maia_sql_dsn .= ';sslmode=' . $maia_env('MAIA_DB_SSLMODE');
    }
} else {
    die('Maia: MAIA_DB_TYPE must be mysql (MariaDB, MySQL) or pgsql (PostgreSQL).');
}

$maia_dbuser      = $maia_env('MAIA_DB_USER', 'maia');
$maia_dbuser_pass = $maia_env('MAIA_DB_PASSWORD', '');

// --- General ---------------------------------------------------------------
if (!@date_default_timezone_set($maia_env('TZ', 'UTC'))) {
    date_default_timezone_set('UTC');
}

$default_display_language = $maia_env('MAIA_DEFAULT_LANGUAGE', $default_display_language);
$default_session_timeout  = (int) $maia_env('MAIA_SESSION_TIMEOUT', (string) $default_session_timeout);

// Paths as laid out in the image.
$purifier_cache = '/var/www/cache';

// --- Authentication --------------------------------------------------------
// internal (Maia's own passwords, upstream's default) | imap | pop3 | ldap |
// sql | external. Anything beyond imap and pop3 needs its settings in
// config.local.php. (Microsoft Exchange Server: imap.)
$auth_method = $maia_env('MAIA_AUTH_METHOD', $auth_method);

// What the login page asks for where Maia keeps the passwords (internal):
// "username" ("Username:") or "email" ("E-mail Address:"), for accounts named
// after their addresses. It takes either from whoever logs in.
$auth_internal_login = strtolower($maia_env('MAIA_INTERNAL_LOGIN', $auth_internal_login ?? 'username'));

// How the e-mail address typed at the login page becomes the mail server login:
// 0 = local part ("joe"), 4 = full address ("joe@example.com"). See config.php.dist
// for 1-3. With 4 a login finds the account by its address, whatever it is
// named; with 0 one password is good for the same name in every domain.
$address_rewriting_type = (int) $maia_env('MAIA_ADDRESS_REWRITING_TYPE', (string) $address_rewriting_type);
$routing_domain         = $maia_env('MAIA_ROUTING_DOMAIN', $routing_domain);

// IMAP ("ssl://host" = IMAPS on 993, plain "host" = STARTTLS on 143).
// The $auth_imap_tls_* / allow_plaintext / timeout settings are read by
// Net/IMAP.php, Maia's own client (files/composer/net-imap in its source).
// A server that offers STARTTLS gets the password encrypted; one that offers
// none gets it as it is, as with PEAR's Net_IMAP, unless
// MAIA_IMAP_ALLOW_PLAINTEXT=0 refuses that. The server's certificate is
// checked unless MAIA_IMAP_TLS_VERIFY=0, for a server on this host too.
if ($maia_env('MAIA_IMAP_HOST') !== null) {
    $auth_imap_host = $maia_env('MAIA_IMAP_HOST');
    $auth_imap_port = (int) $maia_env(
        'MAIA_IMAP_PORT',
        preg_match('#^(ssl|tls)://#i', $auth_imap_host) ? '993' : '143'
    );
}
$auth_imap_tls_ca_file     = $maia_env('MAIA_IMAP_CA_FILE', '');
$auth_imap_tls_peer_name   = $maia_env('MAIA_IMAP_TLS_PEER_NAME', '');
$auth_imap_tls_verify      = $maia_env_bool('MAIA_IMAP_TLS_VERIFY', true);
$auth_imap_allow_plaintext = $maia_env_bool('MAIA_IMAP_ALLOW_PLAINTEXT', true);
$auth_imap_timeout         = (int) $maia_env('MAIA_IMAP_TIMEOUT', '30');

// POP3, through PEAR's Net_POP3 ("ssl://host" = POP3S on 995).
if ($maia_env('MAIA_POP3_HOST') !== null) {
    $auth_pop3_host = $maia_env('MAIA_POP3_HOST');
    $auth_pop3_port = (int) $maia_env(
        'MAIA_POP3_PORT',
        preg_match('#^(ssl|tls)://#i', $auth_pop3_host) ? '995' : '110'
    );
}

// --- A Bayes database for each account ---------------------------------------
// With MAIA_PER_USER_BAYES the statistics page shows how far a user's own Bayes
// database has learned. It needs SpamAssassin's Bayes data in the database
// (MAIA_BAYES_SQL). Sites that changed SpamAssassin's bayes_min_ham_num or
// bayes_min_spam_num set $bayes_min_ham_num and $bayes_min_spam_num to match
// in config.local.php.
$sa_per_user_bayes = $maia_env_bool('MAIA_PER_USER_BAYES', false) && $maia_env_bool('MAIA_BAYES_SQL', true);

// --- Outgoing mail -----------------------------------------------------------
// Without MAIA_SMTP_HOST all mail goes the way upstream sends it: plain SMTP to
// the server in Maia's System Configuration. With it, mail the web interface
// writes itself (new-account passwords) goes through this server, with
// STARTTLS (the default), SSL or no encryption, and an optional login. Rescued
// mail keeps using the System Configuration server. See web-smtp.php.
if ($maia_env('MAIA_SMTP_HOST') !== null) {
    $maia_smtp_security = strtolower($maia_env('MAIA_SMTP_SECURITY', 'starttls'));
    $maia_smtp = [
        'host'      => $maia_env('MAIA_SMTP_HOST'),
        'security'  => $maia_smtp_security,
        'port'      => (int) $maia_env(
            'MAIA_SMTP_PORT',
            ['none' => '25', 'starttls' => '587', 'ssl' => '465'][$maia_smtp_security] ?? '587'
        ),
        'user'      => $maia_env('MAIA_SMTP_USER', ''),
        'password'  => $maia_env('MAIA_SMTP_PASSWORD', ''),
        'verify'    => $maia_env_bool('MAIA_SMTP_TLS_VERIFY', true),
        'ca_file'   => $maia_env('MAIA_SMTP_CA_FILE', ''),
        'peer_name' => $maia_env('MAIA_SMTP_TLS_PEER_NAME', ''),
        'helo'      => $maia_env('MAIA_SMTP_HELO', ''),
        'timeout'   => (int) $maia_env('MAIA_SMTP_TIMEOUT', '30'),
    ];
    unset($maia_smtp_security);
    require_once ((string) getenv('MAIA_LIB_DIR') ?: '/usr/local/lib/maia') . '/web-smtp.php';
}

unset($maia_env, $maia_env_bool, $maia_db_host, $maia_db_type, $maia_script, $maia_path, $maia_instance_prefix);

// --- Local overrides -------------------------------------------------------
// $maia_instance (the URL path name) and $maia_instance_is_extra are available
// here for per-instance settings.
// The first is the copy maia-web's entrypoint makes at start. The others are
// where the file itself is mounted, for commands run without that entrypoint
// (docker compose run maia-web ...).
foreach ([
    '/var/lib/maia/config.local.php',
    '/etc/maia/web/config.local.php',
    '/etc/maia/config.local.php',
] as $maia_local_file) {
    if (is_readable($maia_local_file)) {
        require $maia_local_file;
        break;
    }
}
unset($maia_local_file);
