#!/usr/bin/perl
# Tests for producers: rate limits, assignment to bound policies only, commission maths,
# single posting to the ledger, and refusal to reassign after commission is posted.
# Throwaway database built from the real schema. Run: perl t/producers.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Producers;
use PIMS::Ledger;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/prod.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

END { $dbh->disconnect if $dbh }
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['underw', 'UNDERWRITER'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

# Customer, property, two policies: one bound at 2,500.00 premium, one still quoted.
$dbh->do(q{INSERT INTO customers (last_name, first_name, email, phone) VALUES ('Lane','Ruth','ruth@example.test','0100 000 111')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents, flood_zone, alarm, roof_year)
           VALUES (?,'1 Test Road','Testville','AB1 2CD','MASONRY',1990,50000000,'LOW',0,2005)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
for my $row (['POL-BOUND', 'BOUND', 250000], ['POL-QUOTE', 'QUOTED', 100000]) {
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,40000000,?,50000,'2026-01-01','2027-01-01')},
             undef, $row->[0], $cust, $prop, $row->[1], $row->[2]);
}
my ($bound_id) = $dbh->selectrow_array(q{SELECT policy_id FROM policies WHERE policy_no = 'POL-BOUND'});
my ($quote_id) = $dbh->selectrow_array(q{SELECT policy_id FROM policies WHERE policy_no = 'POL-QUOTE'});

# Producer creation and validation.
my $pid = PIMS::Producers::add_producer($dbh, $u{admin}, 'abc123', 'Alpha Agency', 1500);
ok($pid, 'producer added');
is($dbh->selectrow_array(q{SELECT producer_code FROM producers WHERE producer_id = ?}, undef, $pid), 'ABC123',
   'producer code is stored in upper case');
eval { PIMS::Producers::add_producer($dbh, $u{admin}, 'ABC123', 'Duplicate', 1000) };
ok($@, 'duplicate producer code refused');
eval { PIMS::Producers::add_producer($dbh, $u{admin}, 'XY', 'Short Code', 1000) };
like($@, qr/Producer code must be 3-12/, 'producer code shorter than three characters refused');
eval { PIMS::Producers::add_producer($dbh, $u{admin}, 'NEWAG', 'Too Rich', 3001) };
like($@, qr/between 0 and 3000/, 'commission above 30% refused');
eval { PIMS::Producers::add_producer($dbh, $u{underw}, 'NEWAG', 'Denied Agency', 1000) };
like($@, qr/Access denied/, 'underwriter cannot add a producer');

my $second = PIMS::Producers::add_producer($dbh, $u{admin}, 'BETA01', 'Beta Brokers', 1000);
is(PIMS::Producers::set_commission($dbh, $u{admin}, $second, 1250), 1250, 'commission rate changed');

# Assignment rules.
eval { PIMS::Producers::assign($dbh, $u{underw}, $quote_id, $pid) };
like($@, qr/only be assigned to bound policies/, 'producer cannot be assigned to a quoted policy');
PIMS::Producers::assign($dbh, $u{underw}, $bound_id, $pid);
is($dbh->selectrow_array(q{SELECT producer_id FROM policy_producers WHERE policy_id = ?}, undef, $bound_id), $pid,
   'producer assigned to bound policy');
PIMS::Producers::assign($dbh, $u{underw}, $bound_id, $second);
is($dbh->selectrow_array(q{SELECT producer_id FROM policy_producers WHERE policy_id = ?}, undef, $bound_id), $second,
   'reassignment before commission replaces the producer');
PIMS::Producers::assign($dbh, $u{underw}, $bound_id, $pid);

PIMS::Producers::deactivate($dbh, $u{admin}, $second);
eval { PIMS::Producers::assign($dbh, $u{underw}, $bound_id, $second) };
like($@, qr/inactive/, 'inactive producer cannot be assigned');
eval { PIMS::Producers::assign($dbh, $u{underw}, 99999, $pid) };
like($@, qr/Policy not found/, 'unknown policy refused');

# Commission: 2,500.00 premium at 15% is 375.00.
my $c = PIMS::Producers::commission_for_policy($dbh, $u{admin}, $bound_id);
is($c->{cents}, 37500, 'commission is 15% of the premium');
is($c->{producer_code}, 'ABC123', 'commission names the producer');
is(PIMS::Producers::commission_for_policy($dbh, $u{admin}, $quote_id), undef, 'no commission without an assignment');

# Half-up rounding: 1,001 cents at 15% = 150.15 -> 150.
$dbh->do(q{UPDATE policies SET premium_cents = 1001 WHERE policy_id = ?}, undef, $bound_id);
is(PIMS::Producers::commission_for_policy($dbh, $u{admin}, $bound_id)->{cents}, 150, 'commission rounds half-up');
$dbh->do(q{UPDATE policies SET premium_cents = 250000 WHERE policy_id = ?}, undef, $bound_id);

# Posting: once only, to the ledger.
is(PIMS::Producers::post_commission($dbh, $u{admin}, $bound_id, '2026-06-30'), 37500, 'commission posted');
is(PIMS::Ledger::balance($dbh, $u{admin}, 'COMMISSION_EXPENSE', '2026-12-31'), 37500,
   'commission expense posted to the ledger');
is(PIMS::Ledger::balance($dbh, $u{admin}, 'CASH', '2026-12-31'), -37500, 'cash credited for commission');
eval { PIMS::Producers::post_commission($dbh, $u{admin}, $bound_id, '2026-06-30') };
ok($@, 'second commission posting refused by the ledger reference');

# Reassignment after posting is refused, even to an active producer.
$dbh->do(q{UPDATE producers SET active = 1 WHERE producer_id = ?}, undef, $second);
eval { PIMS::Producers::assign($dbh, $u{underw}, $bound_id, $second) };
like($@, qr/Commission has already been posted/, 'reassignment refused after commission is posted');

# Viewer can read the list but cannot add.
my $list = PIMS::Producers::list_producers($dbh, $u{viewer});
is(scalar @$list, 2, 'two producers listed');
my ($abc) = grep { $_->{producer_code} eq 'ABC123' } @$list;
is($abc->{policies}, 1, 'list counts assigned policies');
eval { PIMS::Producers::add_producer($dbh, $u{viewer}, 'VIEW1', 'View Only', 500) };
like($@, qr/Access denied/, 'viewer cannot add a producer');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'producer.assign'}), 3,
   'each assignment is audited');

done_testing();
