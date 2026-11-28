<?php
/*
 * Outgoing mail for the Maia web interface when MAIA_SMTP_HOST is set.
 *
 * Upstream's smtp_send() opens a plain SMTP connection, without encryption or
 * login, to the server stored in Maia's System Configuration. That server is
 * normally the mail server's listener that skips the filter, and rescued mail
 * must keep going there. Mail the web interface writes itself (the password
 * mail for a new account) can instead go through the server set with
 * MAIA_SMTP_*, with STARTTLS or SSL and an optional login.
 *
 * The image adds a few lines to upstream's smtp_send() (see maia-apply-fixes):
 * unless the call is a rescue, it asks maia_container_smtp_send() first.
 * config.php loads this file, and fills $maia_smtp, only when MAIA_SMTP_HOST
 * is set; otherwise upstream's code runs unchanged.
 */

/**
 * Sends one message through the MAIA_SMTP_* server.
 *
 * Returns what upstream's smtp_send() returns: the server's last reply,
 * starting with its code (2xx on success), or "550 ..." on failure. Returns
 * null when MAIA_SMTP_HOST is not set, which tells smtp_send() to carry on
 * the way upstream does.
 */
function maia_container_smtp_send($from, $recips, $body, $ehlo = 'maia')
{
    global $maia_smtp, $lang;

    if (empty($maia_smtp['host'])) {
        return null;
    }
    $host     = $maia_smtp['host'];
    $security = $maia_smtp['security'];
    $port     = (int) $maia_smtp['port'];
    $timeout  = (int) $maia_smtp['timeout'];
    $where    = "$host port $port";

    $fail = static function (string $key, string $fallback, string $detail) use ($where, &$lang): string {
        error_log("Maia outgoing mail ($where): $detail");
        $text = (is_array($lang) && isset($lang[$key])) ? $lang[$key] : $fallback;
        return "550 $text: $detail\n";
    };

    if (!in_array($security, ['none', 'starttls', 'ssl'], true)) {
        return $fail('error_connect', 'Could not connect', "MAIA_SMTP_SECURITY must be none, starttls or ssl, not '$security'");
    }

    $tls = [
        'verify_peer'      => (bool) $maia_smtp['verify'],
        'verify_peer_name' => (bool) $maia_smtp['verify'],
        'peer_name'        => $maia_smtp['peer_name'] !== '' ? $maia_smtp['peer_name'] : $host,
    ];
    if ($maia_smtp['ca_file'] !== '') {
        $tls['cafile'] = $maia_smtp['ca_file'];
    }

    $smtp = new Net_SMTP(
        ($security === 'ssl' ? 'ssl://' : '') . $host,
        $port,
        $maia_smtp['helo'] !== '' ? $maia_smtp['helo'] : $ehlo,
        false,
        $timeout,
        ['ssl' => $tls]
    );

    if (PEAR::isError($e = $smtp->connect($timeout))) {
        return $fail('error_connect', 'Could not connect', $e->getMessage());
    }

    if ($security === 'starttls') {
        // Anything but true means the connection is not encrypted: stop, do
        // not carry on in the clear.
        $started = $smtp->starttls();
        if ($started !== true) {
            $detail = PEAR::isError($started) ? $started->getMessage() : 'the server does not offer STARTTLS';
            $smtp->disconnect();
            return $fail('error_connect', 'Could not connect', "STARTTLS failed: $detail");
        }
    }

    if ($maia_smtp['user'] !== '') {
        // Encryption was dealt with above, so auth() must not try STARTTLS itself.
        if (PEAR::isError($e = $smtp->auth($maia_smtp['user'], $maia_smtp['password'], '', false))) {
            $smtp->disconnect();
            return $fail('error_connect', 'Could not connect', 'login as ' . $maia_smtp['user'] . ' failed: ' . $e->getMessage());
        }
    }

    if (PEAR::isError($e = $smtp->mailFrom($from))) {
        $smtp->disconnect();
        return $fail('error_mail', 'Sender refused', $e->getMessage());
    }
    foreach (explode(' ', $recips) as $to) {
        if (PEAR::isError($e = $smtp->rcptTo($to))) {
            $smtp->disconnect();
            return $fail('error_rcpt', 'Recipient refused', $e->getMessage());
        }
    }
    if (PEAR::isError($e = $smtp->data($body))) {
        $smtp->disconnect();
        return $fail('error_body', 'Message refused', $e->getMessage());
    }

    $response = $smtp->getResponse();
    $smtp->disconnect();

    return join(' ', $response);
}

/**
 * One line for people: where Maia's own mail goes, or null without MAIA_SMTP_HOST.
 */
function maia_container_smtp_describe(): ?string
{
    global $maia_smtp;

    if (empty($maia_smtp['host'])) {
        return null;
    }
    $names = ['none' => 'no encryption', 'starttls' => 'STARTTLS', 'ssl' => 'SSL'];
    $text  = $maia_smtp['host'] . ' port ' . $maia_smtp['port'] . ', '
           . ($names[$maia_smtp['security']] ?? "unknown security '" . $maia_smtp['security'] . "'");
    $text .= $maia_smtp['user'] !== '' ? ', login as ' . $maia_smtp['user'] : ', no login';
    if ($maia_smtp['security'] !== 'none' && !$maia_smtp['verify']) {
        $text .= ', certificate not verified';
    }
    return $text;
}
