#!/usr/bin/perl
# Tests for the no-claims discount: anniversary-based year counting, resets after a claim, the cap,
# half-up premium rounding, and the policy-level summary.
# Throwaway database built from the real schema. Run: perl t/noclaims.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::NoClaims;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/ncd.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('viewer','viewer','VIEWER',?,?)},
         undef, $salt, $hash);
my $viewer = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'VIEWER' };

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Discount','Sam')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'5 Elm Way','Testville','TE5 1AB','STEEL',2001,90000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('NCD-1',?,?,'BOUND',80000000,100001,50000,'2020-03-10','2021-03-10')},
         undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

# Pure year arithmetic.
is(PIMS::NoClaims::_whole_years('2020-03-10', '2020-03-09'), 0, 'day before the first anniversary is zero years');
is(PIMS::NoClaims::_whole_years('2020-03-10', '2021-03-10'), 1, 'on the first anniversary a year is earned');
is(PIMS::NoClaims::_whole_years('2020-03-10', '2023-03-09'), 2, 'two complete years before the third anniversary');
is(PIMS::NoClaims::_whole_years('2020-03-10', '2023-03-10'), 3, 'three years on the third anniversary');

# Steps and cap.
is(PIMS::NoClaims::discount_bp(0), 0, 'no years, no discount');
is(PIMS::NoClaims::discount_bp(2), 2000, 'two years is 20%');
is(PIMS::NoClaims::discount_bp(3), 3000, 'three years reaches the cap');
is(PIMS::NoClaims::discount_bp(9), 3000, 'discount never exceeds the cap');
eval { PIMS::NoClaims::discount_bp('two') };
like($@, qr/whole number/, 'non-numeric years refused');

# Premium rounding: 1,000.01 at 10% off is 900.009 -> discount 100.001 -> 100.00, premium 900.01.
my $p = PIMS::NoClaims::discounted_premium(100001, 1);
is($p->{discount_cents}, 10000, 'discount rounds to the nearest cent');
is($p->{premium_cents}, 90001, 'premium is base less discount');
is(PIMS::NoClaims::discounted_premium(1, 3)->{discount_cents}, 0, 'a one-cent premium rounds its discount to zero');
eval { PIMS::NoClaims::discounted_premium(-1, 1) };
like($@, qr/whole number of cents/, 'negative base premium refused');

# Claim-free years from the database.
my $as_of = '2023-03-10';
is(PIMS::NoClaims::claim_free_years($dbh, $viewer, $prop, $as_of), 3, 'three claim-free years since first start');

# A claim on the property resets the count to its anniversary.
$dbh->do(q{INSERT INTO claims (claim_no, policy_id, loss_date, description, status, reserve_cents)
           VALUES ('CLM-NCD', ?, '2022-06-01', 'Storm damage', 'OPEN', 0)}, undef, $pol);
is(PIMS::NoClaims::claim_free_years($dbh, $viewer, $prop, $as_of), 0,
   'a claim within the last year resets the count to zero');
is(PIMS::NoClaims::claim_free_years($dbh, $viewer, $prop, '2024-06-02'), 2,
   'two years after that claim the count is two');

# A claim after the as-of date is not counted yet.
is(PIMS::NoClaims::claim_free_years($dbh, $viewer, $prop, '2022-05-31'), 2,
   'a later claim does not affect an earlier as-of date');

# Policy summary.
my $s = PIMS::NoClaims::for_policy($dbh, $viewer, $pol, '2024-06-02');
is($s->{years}, 2, 'policy summary reports the years');
is($s->{discount_bp}, 2000, 'policy summary reports the discount');
is($s->{premium_cents}, 100001 - PIMS::NoClaims::discounted_premium(100001, 2)->{discount_cents},
   'policy summary premium is discounted');
eval { PIMS::NoClaims::for_policy($dbh, $viewer, 99999, $as_of) };
like($@, qr/Policy not found/, 'unknown policy refused');

eval { PIMS::NoClaims::claim_free_years($dbh, undef, $prop, $as_of) };
like($@, qr/Not signed in/, 'signed-in user required');

done_testing();
