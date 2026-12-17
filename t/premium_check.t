#!/usr/bin/perl
# Tests for the premium control: a policy priced by the rating model is not reported, a hand-keyed
# premium is reported with the exact difference, a rating change makes a matching policy show up,
# only bound policies are checked, the age rule, the control never changes a premium, and access.
# Throwaway database built from the real schema. Run: perl t/premium_check.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Policy;
use PIMS::PremiumCheck;

is(PIMS::PremiumCheck::property_age(1990, 2026), 36, 'age is the calendar difference');
is(PIMS::PremiumCheck::property_age(2030, 2026), 0, 'a future build year gives age zero, not negative');
eval { PIMS::PremiumCheck::property_age(undef, 2026) };
like($@, qr/Year built is required/, 'missing year built refused');

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/prem.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['auditor', 'ADMIN'], ['uw', 'UNDERWRITER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

# A complete rating table (the same values as the built-in defaults), loaded before anything is priced.
for my $row (['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100],
             ['CONSTRUCTION_PCT', 'FRAME', 0, 130], ['CONSTRUCTION_PCT', 'STEEL', 0, 90],
             ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110], ['AGE_PCT', 'age', 51, 120]) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Prem','Pat')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');

sub policy {
    my ($no, $status, $sum, $premium, $construction, $year) = @_;
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,'3 Rate Road','Rateton','RT3 3RR',?,?,?)}, undef, $cust, $construction, $year, $sum + 1000000);
    my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,?,?,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop, $status, $sum, $premium);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}

# Price a policy with the model to find what it should cost, then store that figure as correct.
my $sum = 50000000;
my $year = 1995;
my $good_pol = policy('PC-GOOD', 'BOUND', $sum, 1, 'MASONRY', $year);
my $expected = PIMS::PremiumCheck::expected_for($dbh, $u{auditor}, $good_pol, 2026);
$dbh->do(q{UPDATE policies SET premium_cents = ? WHERE policy_id = ?}, undef, $expected, $good_pol);

# A hand-keyed premium that is 10.00 off the model.
my $typo_pol = policy('PC-TYPO', 'BOUND', $sum, $expected + 1000, 'MASONRY', $year);
# A quoted policy is never checked, however wrong its premium.
my $quote_pol = policy('PC-QUOTE', 'QUOTED', $sum, 5, 'MASONRY', $year);

my $mis = PIMS::PremiumCheck::mismatches($dbh, $u{auditor}, 2026);
my %by = map { $_->{policy_no} => $_ } @$mis;
ok(!$by{'PC-GOOD'}, 'a policy priced by the model is not reported');
ok($by{'PC-TYPO'}, 'a hand-keyed premium is reported');
is($by{'PC-TYPO'}{difference_cents}, 1000, 'the reported difference is the exact overcharge');
is($by{'PC-TYPO'}{expected_cents}, $expected, 'the reported expected premium is the model figure');
ok(!$by{'PC-QUOTE'}, 'a quoted policy is not checked');
is(scalar @$mis, 1, 'exactly one bound policy is out of line');

# The control never changes a premium.
is($dbh->selectrow_array(q{SELECT premium_cents FROM policies WHERE policy_id = ?}, undef, $typo_pol),
   $expected + 1000, 'the control leaves the wrong premium exactly as it was');

# A rating change makes the previously correct policy show up. The rating table starts empty, so a
# base-rate row is inserted first; without it the update would change nothing.
$dbh->do(q{UPDATE rating_factors SET value = value + 50 WHERE factor_type = 'BASE_RATE_BP'});
my $after = PIMS::PremiumCheck::mismatches($dbh, $u{auditor}, 2026);
ok((grep { $_->{policy_no} eq 'PC-GOOD' } @$after), 'after a rating change, the old correct premium is reported');
$dbh->do(q{UPDATE rating_factors SET value = value - 50 WHERE factor_type = 'BASE_RATE_BP'});

# A later as-of year ages the property, so the premium changes: the control reports it.
my $older_expected = PIMS::PremiumCheck::expected_for($dbh, $u{auditor}, $good_pol, 2046);
isnt($older_expected, $expected, 'a later as-of year ages the property, so its expected premium changes');
my $older = PIMS::PremiumCheck::mismatches($dbh, $u{auditor}, 2046);
ok((grep { $_->{policy_no} eq 'PC-GOOD' } @$older), 'the policy priced for 2026 is out of line when checked in 2046');

# Validation and access.
eval { PIMS::PremiumCheck::mismatches($dbh, $u{auditor}, 'twenty') };
like($@, qr/four-digit year/, 'a malformed as-of year is refused');
eval { PIMS::PremiumCheck::mismatches($dbh, $u{uw}, 2026) };
like($@, qr/Access denied/, 'an underwriter cannot run the control report');
eval { PIMS::PremiumCheck::expected_for($dbh, $u{auditor}, 99999, 2026) };
like($@, qr/Policy not found/, 'expected premium for an unknown policy refused');
is(PIMS::PremiumCheck::expected_for($dbh, $u{uw}, $good_pol, 2026), $expected,
   'an underwriter can read the expected premium of one policy');

done_testing();
