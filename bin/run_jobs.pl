#!/usr/bin/perl
# Runs the batch jobs against the configured demo database. Intended for Windows Task Scheduler or cron.
# Usage: perl bin/run_jobs.pl [--config config/pims.conf] [--date YYYY-MM-DD] [--job NAME ...]
# With no --job, every job runs in schedule order. Each run is logged in job_runs.
# Exit code: 0 if all jobs succeeded, 1 if any failed, 2 for usage or configuration errors.
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use DBI;
use POSIX qw(strftime);
use PIMS::Config;
use PIMS::Jobs;

my ($conf, $date, @only) = ("$Bin/../config/pims.conf", undef);
while (@ARGV) {
    my $a = shift @ARGV;
    if    ($a eq '--config') { $conf = shift @ARGV }
    elsif ($a eq '--date')   { $date = shift @ARGV }
    elsif ($a eq '--job')    { push @only, shift @ARGV }
    else { print STDERR "Unknown argument: $a\n"; exit 2 }
}
$date //= strftime('%Y-%m-%d', localtime);
die "Date must be YYYY-MM-DD\n" unless $date =~ /^\d{4}-\d{2}-\d{2}$/;

my $cfg = PIMS::Config->load($conf);
my $path = $cfg->get('db_path');
unless (-f $path) {
    print STDERR "Database $path does not exist. Run bin/init_db.pl first.\n";
    exit 2;
}
my $dbh = DBI->connect("dbi:SQLite:dbname=$path", '', '', { RaiseError => 1, PrintError => 0 })
    or do { print STDERR "Cannot open database: $DBI::errstr\n"; exit 2 };
$dbh->do('PRAGMA foreign_keys = ON');
my ($marker) = $dbh->selectrow_array(q{SELECT value FROM pims_meta WHERE key = 'demo_marker'});
unless (defined $marker && $marker eq $cfg->get('db_marker')) {
    print STDERR "Refusing to run: $path is not the labeled demo database.\n";
    exit 2;
}

# Schedule order matters: expire first, then renewal notices and reminders on the remaining policies.
my @schedule = (
    [ expire_policies     => sub { PIMS::Jobs::expire_policies($dbh, $date) } ],
    [ flag_overdue        => sub { PIMS::Jobs::flag_overdue_invoices($dbh, $date) } ],
    [ fraud_review        => sub { PIMS::Jobs::fraud_review($dbh) } ],
    [ renewal_notices     => sub { PIMS::Jobs::renewal_notices($dbh, $date, 60) } ],
    [ payment_reminders   => sub { PIMS::Jobs::payment_reminders($dbh, $date) } ],
    [ reserve_review      => sub { PIMS::Jobs::reserve_review($dbh, $date) } ],
    [ lapse_nonpayment    => sub { PIMS::Jobs::lapse_nonpayment($dbh, $date, $cfg->get('grace_days') // 30) } ],
    [ commission_payout   => sub { PIMS::Jobs::commission_payout($dbh, $date) } ],
    [ lapse_invitations   => sub { PIMS::Jobs::lapse_invitations($dbh, $date) } ],
    [ purge_notifications => sub { PIMS::Jobs::purge_notifications($dbh, $date, 365) } ],
);

my %wanted = map { $_ => 1 } @only;
my $failed = 0;
my $ran = 0;
for my $entry (@schedule) {
    my ($name, $code) = @$entry;
    next if @only && !$wanted{$name};
    $ran++;
    my $r = $code->();
    my $detail = join ' ', map { "$_=$r->{$_}" } grep { !/^(job|status|run_id|error)$/ } sort keys %$r;
    print "$name: $r->{status}" . (length $detail ? " $detail" : '') . ($r->{error} ? " ($r->{error})" : '') . "\n";
    $failed++ if $r->{status} ne 'OK';
}
$dbh->disconnect;

if (@only && $ran == 0) {
    print STDERR "No matching job. Known jobs: " . join(', ', map { $_->[0] } @schedule) . "\n";
    exit 2;
}
exit($failed ? 1 : 0);
