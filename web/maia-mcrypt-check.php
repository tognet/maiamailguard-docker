<?php
/*
 * Run when the image is built: can this PHP decrypt mail that maiad stored
 * encrypted ($key_file)? Maia's web interface uses mcrypt_decrypt(): the mcrypt
 * extension's if PHP has it (WITH_MCRYPT=1), and otherwise the one phpseclib's
 * mcrypt_compat provides (Debian's php-phpseclib3, and mcrypt_compat's
 * lib/mcrypt.php at phpseclib/mcrypt_compat/mcrypt.php on the include path,
 * where upstream's supply-mcrypt.sh puts it). Maia's encrypt.php loads it the
 * same way; this check does not need Maia's code, so it works for any Maia
 * source the image is built from.
 *
 * The test vector is Blowfish in CBC mode with a 56-byte key, as maiad stores
 * mail, made with PyCryptodome.
 */
if (!function_exists('mcrypt_decrypt')) {
    spl_autoload_register(function ($class) {
        if (strncmp($class, 'phpseclib3\\', 11) == 0
            && ($file = stream_resolve_include_path(str_replace('\\', '/', $class) . '.php')) !== false) {
            require $file;
        }
    });
    require 'phpseclib/mcrypt_compat/mcrypt.php';
}
$plain = mcrypt_decrypt('blowfish', 'maia-web-image-check-key-of-exactly-56-bytes-0123456789a',
                        hex2bin('678a117f529d180f374866f4080e173eda213282a393ca93'), 'cbc', 'maia-iv8');
if ($plain !== 'Maia mcrypt_compat check') {
    fwrite(STDERR, "maia: mcrypt_decrypt() does not decrypt the test vector\n");
    exit(1);
}
echo 'maia: stored mail can be decrypted (', extension_loaded('mcrypt') ? 'mcrypt extension' : "phpseclib's mcrypt_compat", ")\n";
