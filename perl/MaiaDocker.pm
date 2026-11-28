package MaiaDocker;
# Settings shared by the container's own Perl tools (maia-write-conf,
# maia-db-init): reading MAIA_* environment variables the same way everywhere.
use strict;
use warnings;
use Exporter 'import';

our @EXPORT_OK = qw(env_value env_bool env_integer env_secret db_settings);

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

# db_settings(): the database this container uses, as a hash reference:
#   type      "mysql" (MariaDB, MySQL) or "pgsql" (PostgreSQL)
#   host port name user password sslmode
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

    my $host = env_value('MAIA_DB_HOST');
    die "maia: MAIA_DB_HOST is not set for this container\n" unless defined $host;
    my $name = env_value('MAIA_DB_NAME', 'maia');
    for my $part ($host, $name) {
        die "maia: database host and name may not contain ';' or spaces\n" if $part =~ /[;\s]/;
    }

    my $password = env_secret('MAIA_DB_PASSWORD');

    my %db = (
        type     => $type,
        host     => $host,
        port     => env_integer('MAIA_DB_PORT', $type eq 'mysql' ? 3306 : 5432),
        name     => $name,
        user     => env_value('MAIA_DB_USER', 'maia'),
        password => defined $password ? $password : '',
        sslmode  => env_value('MAIA_DB_SSLMODE'),
    );

    # maiad and Maia's scripts tell the database type from the driver name in
    # the DSN ("mysql" or "Pg"), so those two spellings matter.
    if ($type eq 'mysql') {
        $db{dsn} = "DBI:mysql:database=$db{name};host=$db{host};port=$db{port}";
    } else {
        $db{dsn} = "DBI:Pg:dbname=$db{name};host=$db{host};port=$db{port}";
        $db{dsn} .= ";sslmode=$db{sslmode}" if defined $db{sslmode};
    }
    return \%db;
}

1;
