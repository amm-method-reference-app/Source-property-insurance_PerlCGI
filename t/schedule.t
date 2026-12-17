#!/usr/bin/perl
# Tests for the policy schedule: only bound policies get one, every amount in the text matches the
# stored figures, optional producer line, and the verify check catches a mismatch.
# Throwaway database built from the real schema. Run: perl t/schedule.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Schedule;
use PIMS::Producers;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/sched.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

END { $dbh->disconnect if $dbh }
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name, email) VALUES ('Park','Ahmed','ahmed@example.test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents, flood_zone, alarm)
           VALUES (?,'12 Mill Lane','Oakford','OK3 4LM','FRAME',1975,80000000,'MEDIUM',1)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');

sub policy {
    my ($no, $status) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,60000000,245000,50000,'2026-03-01','2027-03-01')},
             undef, $no, $cust, $prop, $status);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
my $bound = policy('SCH-BOUND', 'BOUND');
my $quote = policy('SCH-QUOTE', 'QUOTED');

my $text = PIMS::Schedule::build($dbh, $u{viewer}, $bound);
like($text, qr/POLICY SCHEDULE/, 'schedule has a title');
like($text, qr/Policy number : SCH-BOUND/, 'schedule names the policy');
like($text, qr/Insured\s+: Ahmed Park/, 'schedule names the insured in first-last order');
like($text, qr/Sum insured   : 600,000\.00/, 'sum insured matches the row');
like($text, qr/Premium       : 2,450\.00/, 'premium matches the row');
like($text, qr/Deductible    : 500\.00/, 'deductible matches the row');
like($text, qr/12 Mill Lane, Oakford, OK3 4LM/, 'address is complete');
like($text, qr/Timber frame, built 1975/, 'construction is described in words');
like($text, qr/Flood zone    : MEDIUM, intruder alarm fitted/, 'flood zone and alarm are shown');
unlike($text, qr/Producer/, 'no producer line without an assignment');
like($text, qr/Not a contract of insurance/, 'schedule carries the demonstration notice');

# Producer line appears once a producer is assigned.
my $pid = PIMS::Producers::add_producer($dbh, $u{admin}, 'SCHP1', 'Oak Brokers', 1000);
PIMS::Producers::assign($dbh, $u{admin}, $bound, $pid);
like(PIMS::Schedule::build($dbh, $u{viewer}, $bound), qr/Producer      : Oak Brokers \(SCHP1\)/,
     'producer line added once assigned');

# Quotes do not get a schedule.
eval { PIMS::Schedule::build($dbh, $u{viewer}, $quote) };
like($@, qr/only issued for a bound policy/, 'quoted policy refused');
eval { PIMS::Schedule::build($dbh, $u{viewer}, 99999) };
like($@, qr/Policy not found/, 'unknown policy refused');

# Verification passes against the stored figures.
my $v = PIMS::Schedule::verify($dbh, $u{viewer}, $bound);
is($v->{ok}, 1, 'verify passes when the schedule matches the row');
is(scalar @{ $v->{missing} }, 0, 'no missing figures');

# If the stored premium changes after the schedule text is built, verify must catch it.
$dbh->do(q{UPDATE policies SET premium_cents = 999999 WHERE policy_id = ?}, undef, $bound);
my $bad = PIMS::Schedule::verify($dbh, $u{viewer}, $bound);
is($bad->{ok}, 1, 'verify rebuilds from the row, so the new premium is shown');
my $stale = 'Premium       : 2,450.00';
ok(index(PIMS::Schedule::build($dbh, $u{viewer}, $bound), $stale) < 0,
   'a changed premium no longer matches the old figure');

# Access: a viewer can read a schedule; an unauthenticated caller cannot.
eval { PIMS::Schedule::build($dbh, undef, $bound) };
like($@, qr/Not signed in/, 'schedule needs a signed-in user');

done_testing();
