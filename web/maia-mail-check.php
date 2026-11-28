<?php
/*
 * maia-mail-check for the web container. Started by the maia-mail-check
 * command, which documents the arguments.
 */

$maia_cli_name = 'maia-mail-check';
require __DIR__ . '/web-cli.php';

$maia_check_usage = "usage: maia-mail-check [--path /URL-PATH] [--send ADDRESS | --send-rescue ADDRESS]";
$maia_check_path  = null;
$maia_check_send  = null;
$maia_check_route = null;
$maia_check_args  = array_slice($argv, 1);
while ($maia_check_args) {
    $arg = array_shift($maia_check_args);
    if ($arg === '-h' || $arg === '--help') {
        echo $maia_check_usage, "\n";
        exit(0);
    } elseif (in_array($arg, ['--path', '--send', '--send-rescue'], true)) {
        if (!$maia_check_args) {
            maia_cli_fail($maia_check_usage);
        }
        $value = array_shift($maia_check_args);
        if ($arg === '--path') {
            $maia_check_path = $value;
        } else {
            $maia_check_send  = $value;
            $maia_check_route = $arg === '--send' ? 'own' : 'rescue';
        }
    } else {
        maia_cli_fail("unexpected argument $arg\n$maia_check_usage");
    }
}
if ($maia_check_send !== null && filter_var($maia_check_send, FILTER_VALIDATE_EMAIL) === false) {
    maia_cli_fail("'$maia_check_send' is not an e-mail address");
}

[$maia_check_path, $maia_check_prefix, $maia_check_root] = maia_cli_prepare($maia_check_path);

chdir($maia_check_root);
ob_start();
require_once './core.php';
require_once './maia_db.php';
ob_end_clean();

try {
    $config = $dbh->query('SELECT admin_email, smtp_server, smtp_port FROM maia_config WHERE id = 0')
                  ->fetch(PDO::FETCH_ASSOC);
} catch (PDOException $e) {
    maia_cli_fail('cannot read Maia\'s configuration from the database: ' . $e->getMessage());
}
if ($config === false) {
    maia_cli_fail('the database has no Maia configuration yet; run maia-db-init first');
}

$problems = 0;
$show = static function (string $label, ?string $value): void {
    printf("%-42s %s\n", $label . ':', ($value === null || $value === '') ? '(not set)' : $value);
};
$problem = static function (string $text) use (&$problems): void {
    $problems++;
    echo "  PROBLEM: $text\n";
};

$from   = trim((string) $config['admin_email']);
$stored = trim((string) $config['smtp_server']) === ''
    ? null
    : $config['smtp_server'] . ' port ' . $config['smtp_port'] . ', no encryption, no login';
$own    = function_exists('maia_container_smtp_describe') ? maia_container_smtp_describe() : null;

echo "Mail settings of the web interface at $maia_check_path\n\n";
$show('Sender address (System Configuration)', $from);
if ($from === '' || filter_var($from, FILTER_VALIDATE_EMAIL) === false) {
    $problem('"Administrator\'s contact e-mail address" must be a full address; new-account mail is sent from it.');
}
$show("Maia's own mail (new-account passwords)", $own !== null ? "$own  [MAIA_SMTP_*]" : ($stored !== null ? "$stored  [System Configuration]" : null));
$show('Rescued mail', $stored !== null ? "$stored  [System Configuration]" : null);
if ($stored === null) {
    $problem('"Downstream SMTP server" is not set in System Configuration; rescued mail cannot be delivered.');
} elseif (preg_match('/^(localhost|127\.|::1$)/i', (string) $config['smtp_server'])) {
    $problem('"Downstream SMTP server" is ' . $config['smtp_server'] . ', which inside a container is the container itself. '
        . 'Set it to your mail server\'s listener that accepts mail without filtering it again.');
}

if ($maia_check_send !== null && $from !== '') {
    $rescue = $maia_check_route === 'rescue';
    echo "\nSending a test message to $maia_check_send, the way ",
         $rescue ? 'rescued mail is delivered' : "Maia's own mail is sent", "\n";
    $domain = substr(strrchr($from, '@') ?: '@localhost', 1);
    $body = implode("\r\n", [
        "To: $maia_check_send",
        "From: Maia Admin <$from>",
        'Date: ' . date('r'),
        'Message-ID: <maia-mail-check.' . time() . '.' . getmypid() . "@$domain>",
        'Subject: Maia mail test (web interface' . ($rescue ? ', rescue route' : '') . ')',
        'MIME-Version: 1.0',
        'Content-Type: text/plain; charset=US-ASCII',
        '',
        'This is a test message from the Maia web container.',
        $rescue
            ? 'It took the route rescued mail takes.'
            : 'It took the route the password mail for a new account takes.',
        '',
    ]);
    $result = trim((string) ($rescue
        ? smtp_send($from, $maia_check_send, $body, 'maia', true)
        : smtp_send($from, $maia_check_send, $body)));
    if (strncmp($result, '2', 1) === 0) {
        echo "  accepted by the server: $result\n";
    } else {
        $problem("the message was not accepted: $result");
    }
}

echo "\n", $problems ? "$problems problem(s) found.\n" : "No problems found.\n";
exit($problems ? 1 : 0);
