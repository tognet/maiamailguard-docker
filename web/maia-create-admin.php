<?php
/*
 * Creates Maia's first administrator. Started by the maia-create-admin
 * command, which documents the arguments.
 *
 * Upstream's own way is internal-init.php in a browser, which e-mails the new
 * password and therefore needs working mail on day one, followed by a login at
 * login.php?super=register. This does the same database work with upstream's
 * own functions and prints the password instead.
 */

$maia_cli_name = 'maia-create-admin';
require __DIR__ . '/web-cli.php';

// --- arguments ---------------------------------------------------------------
$maia_admin_usage = "usage: maia-create-admin [--path /URL-PATH] EMAIL";
$maia_admin_path  = null;
$maia_admin_email = null;
$maia_admin_args  = array_slice($argv, 1);
while ($maia_admin_args) {
    $arg = array_shift($maia_admin_args);
    if ($arg === '-h' || $arg === '--help') {
        echo $maia_admin_usage, "\n";
        exit(0);
    } elseif ($arg === '--path') {
        if (!$maia_admin_args) {
            maia_cli_fail($maia_admin_usage);
        }
        $maia_admin_path = array_shift($maia_admin_args);
    } elseif (strncmp($arg, '--path=', 7) === 0) {
        $maia_admin_path = substr($arg, 7);
    } elseif ($arg !== '' && $arg[0] === '-') {
        maia_cli_fail("unknown option $arg\n$maia_admin_usage");
    } elseif ($maia_admin_email === null) {
        $maia_admin_email = $arg;
    } else {
        maia_cli_fail($maia_admin_usage);
    }
}
if ($maia_admin_email === null) {
    maia_cli_fail($maia_admin_usage);
}
if (filter_var($maia_admin_email, FILTER_VALIDATE_EMAIL) === false) {
    maia_cli_fail("'$maia_admin_email' is not an e-mail address");
}

// --- load Maia, as a request under that path would ----------------------------
[$maia_admin_path, $maia_admin_url_path, $maia_admin_root] = maia_cli_prepare($maia_admin_path);

chdir($maia_admin_root);
ob_start();
require_once './core.php';
require_once './maia_db.php';
ob_end_clean();

try {
    if ($auth_method !== 'internal') {
        maia_cli_fail(
            "$maia_admin_path logs people in through \"$auth_method\", so there is no Maia password to create.\n"
            . "Log in once at $maia_admin_url_path/login.php?super=register with a mail account;\n"
            . "the first account to do so becomes the administrator."
        );
    }

    try {
        $row = $dbh->query('SELECT admin_email, reminder_login_url FROM maia_config WHERE id = 0')->fetch(PDO::FETCH_ASSOC);
    } catch (PDOException $e) {
        $row = false;
    }
    if ($row === false) {
        maia_cli_fail("the database has no Maia tables yet; run maia-db-init first\n"
            . "(docker compose run --rm maia-cron maia-db-init)");
    }
    $config = $row;

    $super_id = (int) get_superadmin_id();
    if ($super_id > 0) {
        $sth = $dbh->prepare('SELECT user_name FROM maia_users WHERE id = ?');
        $sth->execute([$super_id]);
        $name = $sth->fetchColumn();
        maia_cli_fail("Maia already has an administrator: $name\n"
            . "That account can make others administrators in the web interface.");
    }

    // Same naming as upstream's internal-init.php.
    $login = get_rewritten_email_address($maia_admin_email, $address_rewriting_type);

    $uid      = (int) get_user_id($login, $login);
    $existing = $uid !== 0;
    if (!$existing) {
        $uid = (int) add_user($login, $login);
    }
    if ($uid === 0) {
        maia_cli_fail("could not create the account $login");
    }

    // Maia stores md5(password) for its own logins; the password itself comes
    // from a better random source than upstream's generator, and is longer.
    $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    $password = '';
    for ($i = 0; $i < 16; $i++) {
        $password .= $alphabet[random_int(0, strlen($alphabet) - 1)];
    }
    $sth = $dbh->prepare('UPDATE maia_users SET password = ? WHERE id = ?');
    $sth->execute([md5($password), $uid]);

    if (!set_superadmin_id($uid)) {
        maia_cli_fail('another administrator was created in the meantime; nothing changed');
    }

    // internal_auth: accounts the administrator adds later get a password too.
    $dbh->exec("UPDATE maia_config SET internal_auth = 'Y' WHERE id = 0");
    $sender_note = '';
    if (trim((string) $config['admin_email']) === '') {
        $sth = $dbh->prepare('UPDATE maia_config SET admin_email = ? WHERE id = 0');
        $sth->execute([$maia_admin_email]);
        $sender_note = "Maia had no sender address for its own mail yet; it is now $maia_admin_email\n"
            . "(System Configuration in the web interface changes it).\n\n";
    }
} catch (PDOException $e) {
    maia_cli_fail('database error: ' . $e->getMessage());
}

$where = trim((string) $config['reminder_login_url']);
if ($where === '') {
    $where = "$maia_admin_url_path/login.php on your web address";
}

echo $existing
    ? "$login already had a Maia account. It is now the administrator and has a new password.\n\n"
    : "Administrator created.\n\n";
echo "  Login:     $login\n";
echo "  Password:  $password\n\n";
echo $sender_note;
echo "Log in at $where\n";
echo "The password is not shown again. Change it under Settings after logging in.\n";
