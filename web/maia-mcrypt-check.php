<?php
/*
 * Run when the image is built: can this PHP decrypt mail that maiad stored
 * encrypted ($key_file)? Maia's web interface uses mcrypt_decrypt() from PHP's
 * mcrypt extension, which the image installs (php8.x-mcrypt from
 * packages.sury.org, or Debian's php-mcrypt). This check does not need Maia's
 * code, so it works for any Maia source the image is built from.
 *
 * The test vector is Blowfish in CBC mode with a 56-byte key, as maiad stores
 * mail, made with PyCryptodome.
 */
if (!extension_loaded('mcrypt')) {
    fwrite(STDERR, "maia: PHP has no mcrypt extension\n");
    exit(1);
}
$plain = mcrypt_decrypt('blowfish', 'maia-web-image-check-key-of-exactly-56-bytes-0123456789a',
                        hex2bin('678a117f529d180f374866f4080e173eda213282a393ca93'), 'cbc', 'maia-iv8');
if ($plain !== 'Maia mcrypt_compat check') {
    fwrite(STDERR, "maia: mcrypt_decrypt() does not decrypt the test vector\n");
    exit(1);
}
echo 'maia: stored mail can be decrypted (mcrypt extension ', phpversion('mcrypt'), ")\n";
