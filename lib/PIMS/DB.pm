package PIMS::DB;
# Database access. SQLite is the only driver in this compatibility profile.
# Every write path goes through transact(), which commits or rolls back as one unit.
use strict;
use warnings;
use DBI;
use File::Basename qw(dirname);
use File::Path qw(make_path);

sub connect_db {
    my ($cfg) = @_;
    my $path = $cfg->get('db_path');
    my $dir = dirname($path);
    make_path($dir) unless -d $dir;
    my $dbh = DBI->connect(
        "dbi:SQLite:dbname=$path", '', '',
        { RaiseError => 1, PrintError => 0, AutoCommit => 1, sqlite_unicode => 1 },
    ) or die "Cannot connect to database $path: $DBI::errstr\n";
    $dbh->do('PRAGMA foreign_keys = ON');
    $dbh->do('PRAGMA busy_timeout = 5000');
    return $dbh;
}

# Runs $code inside a transaction. Rolls back and rethrows on any failure.
sub transact {
    my ($dbh, $code) = @_;
    # Nested call: join the enclosing transaction so the outer caller controls commit/rollback.
    return $code->($dbh) unless $dbh->{AutoCommit};
    my $result;
    my $ok = eval {
        $dbh->begin_work;
        $result = $code->($dbh);
        $dbh->commit;
        1;
    };
    if (!$ok) {
        my $err = $@ || 'unknown error';
        eval { $dbh->rollback };
        die $err;
    }
    return $result;
}

# Refuses any database that is not the labeled local demo datastore.
sub assert_demo_database {
    my ($dbh, $marker, $path) = @_;
    die "Refusing: path '$path' is not a local demo database\n"
        unless $path =~ /(pims_demo|test)[^\/\\]*\.db$/i;
    my $found = eval {
        $dbh->selectrow_array(q{SELECT value FROM pims_meta WHERE key = 'demo_marker'});
    };
    die "Refusing: database has no demo marker. Run init_db first.\n" unless defined $found;
    die "Refusing: marker mismatch (expected $marker)\n" unless $found eq $marker;
    return 1;
}

1;
