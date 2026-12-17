#!/usr/bin/perl
# Command-line backup and restore of the demo database. Synthetic data only.
# Usage:
#   perl bin/backup.pl backup  [--config config/pims.conf] [--as USERNAME]
#   perl bin/backup.pl restore --from FILE --confirm RESTORE-DEMO-DATABASE [--config config/pims.conf] [--as USERNAME]
# The acting user must be an ADMIN account in the demo database; the password is read from the
# PIMS_BACKUP_PASSWORD environment variable and never stored or echoed.
# Exit code: 0 success, 1 refused or failed, 2 usage or configuration error.
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Backup;

my ($conf, $from, $confirm, $as) = ("$Bin/../config/pims.conf", undef, undef, undef);
my $cmd = shift @ARGV // '';
while (@ARGV) {
    my $a = shift @ARGV;
    if    ($a eq '--config')  { $conf = shift @ARGV }
    elsif ($a eq '--from')    { $from = shift @ARGV }
    elsif ($a eq '--confirm') { $confirm = shift @ARGV }
    elsif ($a eq '--as')      { $as = shift @ARGV }
    else { print STDERR "Unknown argument: $a\n"; exit 2 }
}
die_usage("Command must be 'backup' or 'restore'") unless $cmd eq 'backup' || $cmd eq 'restore';
die_usage("--as USERNAME is required") unless defined $as && $as =~ /^[a-z0-9_]{3,32}$/;
my $pw = $ENV{PIMS_BACKUP_PASSWORD};
die_usage("Set PIMS_BACKUP_PASSWORD to the admin password (it is not stored)") unless defined $pw && length $pw;

my $cfg = PIMS::Config->load($conf);
my $db_path = $cfg->get('db_path');
my $marker = $cfg->get('db_marker');
unless (-f $db_path) {
    print STDERR "Database $db_path does not exist. Run bin/init_db.pl first.\n";
    exit 2;
}
my $dbh = DBI->connect("dbi:SQLite:dbname=$db_path", '', '', { RaiseError => 1, PrintError => 0 })
    or do { print STDERR "Cannot open database: $DBI::errstr\n"; exit 2 };
$dbh->do('PRAGMA foreign_keys = ON');

# Sign in as an ADMIN through the normal login path, so lockout and the login log apply.
my $r = PIMS::Security::login($dbh, $cfg, $as, $pw);
unless ($r->{ok}) {
    print STDERR "Sign-in failed: $r->{reason}\n";
    exit 1;
}
my $user = PIMS::Security::current_user($dbh, $r->{session});
unless ($user && $user->{role} eq 'ADMIN') {
    print STDERR "Backups need an ADMIN account.\n";
    exit 1;
}

my $ok = eval {
    if ($cmd eq 'backup') {
        my $res = PIMS::Backup::take_backup($dbh, $user, $db_path, $marker, "$Bin/../data/backups");
        print "Backup written: $res->{file}\n";
        print "  sha256=$res->{sha256} bytes=$res->{size_bytes} tables=$res->{table_count}\n";
    } else {
        die "--from FILE is required for restore\n" unless defined $from;
        $dbh->disconnect;   # release the live database before overwriting it
        PIMS::Backup::restore($user, $from, $db_path, $marker, $confirm);
        print "Restored $db_path from $from\n";
    }
    1;
};
my $err = $@;
$dbh->disconnect if $dbh->{Active};
if (!$ok) {
    print STDERR "Failed: " . ($err || 'unknown error');
    exit 1;
}
exit 0;

sub die_usage {
    print STDERR "$_[0]\n";
    print STDERR "See the usage notes at the top of bin/backup.pl\n";
    exit 2;
}
