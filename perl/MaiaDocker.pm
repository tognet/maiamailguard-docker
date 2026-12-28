package MaiaDocker;
# Settings shared by the container's own Perl tools (maia-write-conf,
# maia-db-init, maia-db-check): reading MAIA_* environment variables the same
# way everywhere.
use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(env_value env_bool env_integer env_secret db_settings perl_quote write_private
                    local_file host_path key_file_copy
                    spamassassin_etc sa_learn
                    schema_file schema_tables present_tables sa_user_names
                    perl_problem shared_check);

# SpamAssassin's own folder, where it reads its settings and plugins: the
# same place as MAIA_SPAMASSASSIN_ETC in /usr/local/lib/maia/platform.sh.
sub spamassassin_etc {
    return $^O eq 'freebsd' ? '/usr/local/etc/mail/spamassassin' : '/etc/spamassassin';
}

# SpamAssassin's sa-learn, for $sa_learn in maia.conf (maiadbtool.pl runs it).
# FreeBSD's packages put it in /usr/local/bin.
sub sa_learn {
    return $^O eq 'freebsd' ? '/usr/local/bin/sa-learn' : '/usr/bin/sa-learn';
}

# shared_check WHAT ARGS...: one of the checks Maia's ./install --check has too
# (upgrade/check.pl in its source, maia-check.pl here): its lines, each
# [WORD, TEXT]. None with a Maia source from before them.
sub shared_check {
    my @args = @_;
    my $program = '/usr/local/lib/maia/maia-check.pl';
    return () unless -s $program;
    open(my $out, '-|', $^X, $program, @args) or return ();
    my @lines = map { /^(ok|warn|bad|note|do) (.*)/ ? [ $1, $2 ] : () } <$out>;
    close($out);
    return @lines;
}

# perl_problem CODE NAME [, BEFORE]: what Perl has to say of settings it cannot
# read, by their lines in the file NAME; nothing when it can. They are not
# run. BEFORE is Perl that comes first: what the program that reads them has
# declared by then.
sub perl_problem {
    my ($code, $name, $before) = @_;
    require File::Temp;
    $name =~ s/["\r\n]//g;
    my $file = File::Temp->new();
    print $file (defined $before ? "$before\n" : '') . qq{# line 1 "$name"\n$code\n;\n1;\n};
    close($file);
    my $pid = open(my $said, '-|');
    die "maia: cannot start perl: $!\n" unless defined $pid;
    if (!$pid) {
        open(STDERR, '>&', \*STDOUT);
        exec($^X, '-c', $file->filename) or exit 127;
    }
    my $text = do { local $/; <$said> } // '';
    return undef if close($said);
    $text =~ s/^.* had compilation errors\.\n//m;
    return length $text ? $text : "maia: perl stopped at $name\n";
}

# env_value NAME [, DEFAULT]: an unset or empty variable gives the default.
sub env_value {
    my ($name, $default) = @_;
    my $v = $ENV{$name};
    return (defined $v && $v ne '') ? $v : $default;
}

sub env_bool {
    my ($name, $default) = @_;
    my $v = env_value($name);
    return $default unless defined $v;
    return scalar($v =~ /^(?:1|true|yes|on)$/i);
}

sub env_integer {
    my ($name, $default) = @_;
    my $v = env_value($name, $default);
    die "maia: $name must be a whole number (got '$v')\n" unless $v =~ /^\d+$/;
    return $v;
}

# env_secret NAME: the value of NAME, or else the contents of the file named by
# NAME_FILE (Docker-secret style), or else undef.
sub env_secret {
    my ($name) = @_;
    my $value = env_value($name);
    return $value if defined $value;
    my $file = env_value("${name}_FILE");
    return undef unless defined $file;
    open(my $fh, '<', $file) or die "maia: cannot read ${name}_FILE ($file): $!\n";
    local $/;
    $value = <$fh>;
    close($fh);
    $value =~ s/[\r\n]+\z//;
    return $value;
}

# local_file FOLDER, NAME [, OLDNAME]: the path of your own file NAME, in the
# folder mounted at /etc/maia/FOLDER (/opt/maia/FOLDER on the host), or else
# /etc/maia/OLDNAME, where such a file was mounted by itself before the
# folders existed. undef when there is neither.
sub local_file {
    my ($folder, $name, $old) = @_;
    my $etc = env_value('MAIA_ETC_DIR', '/etc/maia');
    for my $path ("$etc/$folder/$name", defined $old ? "$etc/$old" : ()) {
        return $path if -f $path;
    }
    return undef;
}

# host_path PATH: a path in one of those folders as the person running Docker
# knows it, under MAIA_DIR on the host. Any other path is returned as it is.
# For messages and comments.
# key_file_copy: where maiad, process-quarantine.pl and the web interface read
# the key for mail stored encrypted (MAIA_KEY_FILE): each container's private
# copy, made by maia_install_key in its entrypoint. undef without MAIA_KEY_FILE.
sub key_file_copy {
    return defined(env_value('MAIA_KEY_FILE')) ? '/run/maia-key/blowfish.key' : undef;
}

sub host_path {
    my ($path) = @_;
    my $etc  = env_value('MAIA_ETC_DIR', '/etc/maia');
    my $host = env_value('MAIA_DIR');
    return $path unless defined $host;
    $host =~ s{/+\z}{};
    $path =~ s{^\Q$etc\E/(?=(?:web|cron|scan|mx|templates|spamassassin|tls|keys)(?:/|\z))}{$host/};
    return $path;
}

# Perl single-quoted string literal.
sub perl_quote {
    my ($s) = @_;
    return 'undef' unless defined $s;
    $s =~ s/([\\'])/\\$1/g;
    return "'$s'";
}

# Writes a file only root and the maia group can read (it holds the password).
sub write_private {
    my ($path, $content) = @_;
    my $gid = getgrnam('maia');
    die "maia: group maia not found\n" unless defined $gid;
    my $tmp   = "$path.tmp";
    my $umask = umask(0027);
    open(my $out, '>', $tmp) or die "maia: cannot write $tmp: $!\n";
    print $out $content;
    close($out) or die "maia: cannot write $tmp: $!\n";
    umask($umask);
    chown(0, $gid, $tmp) or die "maia: chown $tmp: $!\n";
    chmod(0640, $tmp);
    rename($tmp, $path) or die "maia: rename $tmp: $!\n";
}

# db_settings(): the database this container uses, as a hash reference:
#   type      "mysql" (MariaDB, MySQL) or "pgsql" (PostgreSQL)
#   host port name user password sslmode socket
#   dsn       Perl DBI data source name
# The password may come from MAIA_DB_PASSWORD or from the file named by
# MAIA_DB_PASSWORD_FILE.
sub db_settings {
    my %types = (
        mysql => 'mysql', mariadb => 'mysql',
        pgsql => 'pgsql', pg      => 'pgsql', postgres => 'pgsql', postgresql => 'pgsql',
    );
    my $type = $types{ lc env_value('MAIA_DB_TYPE', 'mysql') }
        or die "maia: MAIA_DB_TYPE must be mysql (MariaDB, MySQL) or pgsql (PostgreSQL), not '$ENV{MAIA_DB_TYPE}'\n";

    # MAIA_DB_SOCKET: a MariaDB server in this same container, reached through
    # its socket file (the maia-database image's own first-time setup).
    my $socket = env_value('MAIA_DB_SOCKET');
    die "maia: MAIA_DB_SOCKET is only for MariaDB\n" if defined $socket && $type ne 'mysql';
    my $host = env_value('MAIA_DB_HOST', defined $socket ? 'localhost' : undef);
    die "maia: MAIA_DB_HOST is not set for this container\n" unless defined $host;
    my $name = env_value('MAIA_DB_NAME', 'maia');
    for my $part ($host, $name) {
        die "maia: database host and name may not contain ';' or spaces\n" if $part =~ /[;\s]/;
    }

    my $password = env_secret('MAIA_DB_PASSWORD');
    die "maia: MAIA_DB_PASSWORD is still change-this-password, the example from .env.example,\n"
      . "      which anyone can read. Run ./maia-setup: it makes up a password and writes it to .env.\n"
        if defined $password && $password eq 'change-this-password';

    my %db = (
        type     => $type,
        host     => $host,
        port     => env_integer('MAIA_DB_PORT', $type eq 'mysql' ? 3306 : 5432),
        name     => $name,
        user     => env_value('MAIA_DB_USER', 'maia'),
        password => defined $password ? $password : '',
        sslmode  => env_value('MAIA_DB_SSLMODE'),
        socket   => $socket,
    );

    # maiad and Maia's scripts tell the database type from the driver name in
    # the DSN ("mysql" or "Pg"), so those two spellings matter.
    if (defined $socket) {
        $db{dsn} = "DBI:mysql:database=$db{name};mysql_socket=$socket";
    } elsif ($type eq 'mysql') {
        $db{dsn} = "DBI:mysql:database=$db{name};host=$db{host};port=$db{port}";
    } else {
        $db{dsn} = "DBI:Pg:dbname=$db{name};host=$db{host};port=$db{port}";
        $db{dsn} .= ";sslmode=$db{sslmode}" if defined $db{sslmode};
    }
    return \%db;
}

# schema_file TYPE: upstream's schema for "mysql" or "pgsql", as the image has it.
sub schema_file {
    my ($type) = @_;
    return '/usr/share/maia/schema/' . ($type eq 'mysql' ? 'maia-mysql.sql' : 'maia-pgsql.sql');
}

# schema_tables TYPE: the names of the tables in upstream's schema, lowercase.
sub schema_tables {
    my ($type) = @_;
    my $schema = schema_file($type);
    open(my $fh, '<', $schema) or die "maia: cannot read $schema: $!\n";
    my @tables;
    while (my $line = <$fh>) {
        push @tables, lc $1 if $line =~ /^\s*CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[`"]?(\w+)/i;
    }
    close($fh);
    die "maia: found no CREATE TABLE statements in $schema\n" unless @tables;
    return @tables;
}

# present_tables DBH, TYPE: the tables the database holds, as name => 1. On
# PostgreSQL, those in the schemas on the search path, where Maia finds them.
sub present_tables {
    my ($dbh, $type) = @_;
    my $rows = $dbh->selectcol_arrayref(
        $type eq 'mysql'
            ? "SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE()"
            : "SELECT tablename FROM pg_catalog.pg_tables WHERE schemaname = ANY (current_schemas(false))"
    );
    return map { lc($_) => 1 } @$rows;
}

# sa_user_names(): the names SpamAssassin files its site-wide data under in
# the Maia database, as maia-write-conf writes them: (Bayes, TxRep).
# MAIA_TXREP_USER is MAIA_BAYES_USER's unless set.
sub sa_user_names {
    my $bayes = env_value('MAIA_BAYES_USER', 'maia');
    my $txrep = env_value('MAIA_TXREP_USER', $bayes);
    for (['MAIA_BAYES_USER', $bayes], ['MAIA_TXREP_USER', $txrep]) {
        die "maia: $_->[0] may only contain letters, digits and . _ \@ -\n"
            unless $_->[1] =~ /^[A-Za-z0-9._\@-]+\z/;
    }
    return ($bayes, $txrep);
}

1;
