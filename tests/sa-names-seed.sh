#!/bin/sh
# tests/sa-names-seed.sh mysql|pgsql
#
# Prints SQL that files SpamAssassin data under several names in an empty
# Maia database, as an older installation can leave it, for the tests of
# maia-db-check --migrate-names (tests/run.sh):
#   Bayes   vscan        3 tokens  10 spam 20 ham  (an older site-wide name)
#           maia         2 tokens   1 spam  2 ham  (the name these images use)
#           old2         1 token    3 spam  0 ham  (a second older one)
#           maia-user-907  1 token    5 spam  5 ham  (an account's own: stays)
#   TxRep   vscan a@ b@, maia a@, old2 c@
# Moved to "maia", the result is: 4 tokens, 14 spam, 22 ham; token 01..
# with 11 spam, 22 ham and the later time of use; 0202.. with 5 spam and 2
# ham; 2 messages seen; senders a@ (3 messages, total score 5), b@ and c@
# with the times they were last seen kept.
set -eu
case "${1:-}" in
    mysql) tok() { printf "UNHEX('%s')" "$1"; } ;;
    pgsql) tok() { printf "decode('%s', 'hex')" "$1"; } ;;
    *) echo "usage: sa-names-seed.sh mysql|pgsql" >&2; exit 2 ;;
esac
cat <<SQL
INSERT INTO bayes_vars (username, spam_count, ham_count, token_count, oldest_token_age, newest_token_age)
  VALUES ('vscan', 10, 20, 3, 100, 300), ('maia', 1, 2, 2, 400, 500),
         ('old2', 3, 0, 1, 50, 50), ('maia-user-907', 5, 5, 1, 9, 9);
SQL
# Each row takes its id from bayes_vars, by name.
for row in "vscan 0101010101 1 2 100" "vscan 0202020202 3 0 200" "vscan 0303030303 0 4 300" \
           "maia 0101010101 10 20 500" "maia 0404040404 1 1 400" \
           "old2 0202020202 2 2 50" "maia-user-907 0101010101 7 7 9"; do
    # shellcheck disable=SC2086 # the row's words
    set -- $row
    echo "INSERT INTO bayes_token (id, token, spam_count, ham_count, atime) SELECT id, $(tok "$2"), $3, $4, $5 FROM bayes_vars WHERE username = '$1';"
done
for row in "vscan msg-a@example.net s" "vscan msg-b@example.net h" "maia msg-a@example.net s"; do
    # shellcheck disable=SC2086 # the row's words
    set -- $row
    echo "INSERT INTO bayes_seen (id, msgid, flag) SELECT id, '$2', '$3' FROM bayes_vars WHERE username = '$1';"
done
cat <<SQL
INSERT INTO txrep (username, email, ip, msgcount, totscore, signedby, last_hit) VALUES
  ('vscan', 'a@example.net', '192.0.2', 2, 4, '', '2026-01-01 00:00:00'),
  ('vscan', 'b@example.net', '192.0.2', 3, 6, '', '2025-06-01 00:00:00'),
  ('maia', 'a@example.net', '192.0.2', 1, 1, '', '2026-06-01 00:00:00'),
  ('old2', 'c@example.net', '192.0.2', 1, -1, '', '2024-01-01 00:00:00');
SQL
