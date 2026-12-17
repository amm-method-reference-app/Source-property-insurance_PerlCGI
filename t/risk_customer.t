#!/usr/bin/perl
# Tests for risk-based referral at quote time, property risk views, and the customer detail data.
# Runs on a throwaway database built from the real schema. Run: perl t/risk_customer.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Policy;
use PIMS::Customer;
use PIMS::Claim;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/risk.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
for my $row (['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100], ['CONSTRUCTION_PCT', 'FRAME', 0, 130],
             ['CONSTRUCTION_PCT', 'STEEL', 0, 90], ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110], ['AGE_PCT', 'age', 51, 120]) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}
my $cfg = PIMS::Config->load;

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('admin','Admin','ADMIN',?,?)},
         undef, $salt, $hash);
my $admin = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'ADMIN', username => 'admin' };
my ($vsalt, $vhash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('viewer','Viewer','VIEWER',?,?)},
         undef, $vsalt, $vhash);
my $viewer = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'VIEWER', username => 'viewer' };

$dbh->do(q{INSERT INTO customers (last_name, first_name, email) VALUES ('Risk','Riley','riley@example.test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');

sub add_prop {
    my (%p) = @_;
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents,
               flood_zone, alarm, roof_year) VALUES (?,?,?,?,?,?,?,?,?,?)}, undef,
             $cust, $p{address}, 'Testville', $p{postcode}, $p{construction}, $p{year_built}, 50000000,
             $p{flood_zone}, $p{alarm}, $p{roof_year});
    return $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
}

my $safe = add_prop(address => '1 Safe St', postcode => 'AA1 1AA', construction => 'MASONRY', year_built => 2015,
                    flood_zone => 'LOW', alarm => 1, roof_year => 2015);
my $risky = add_prop(address => '9 Risk Rd', postcode => 'BB2 2BB', construction => 'FRAME', year_built => 1950,
                     flood_zone => 'HIGH', alarm => 0, roof_year => 1960);

# ---- Property risk ----
my $r_safe = PIMS::Customer::property_risk($dbh, $admin, $safe);
is($r_safe->{band}, 'LOW', 'modern alarmed masonry property is LOW');
my $r_risky = PIMS::Customer::property_risk($dbh, $admin, $risky);
is($r_risky->{band}, 'HIGH', 'old frame property in high flood zone is HIGH');
ok(scalar @{ $r_risky->{reasons} } >= 4, 'risky property lists its reasons');
is(PIMS::Customer::property_risk($dbh, $admin, 99999), undef, 'unknown property returns undef');
ok(eval { PIMS::Customer::property_risk($dbh, $viewer, $safe); 1 }, 'viewer can read property risk (report.read)');

# ---- Quote: HIGH band refers, LOW band quotes ----
my $q_safe = PIMS::Policy::quote($dbh, $admin, property_id => $safe, sum_insured => '300000', deductible => '250',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
is($q_safe->{status}, 'QUOTED', 'low-risk property is quoted');
is($q_safe->{risk_band}, 'LOW', 'quote reports LOW band');
my $stored = $dbh->selectrow_array(q{SELECT risk_score FROM policies WHERE policy_id = ?}, undef, $q_safe->{policy_id});
is($stored, $q_safe->{risk_score}, 'risk score stored on the policy');

my $q_risky = PIMS::Policy::quote($dbh, $admin, property_id => $risky, sum_insured => '300000', deductible => '250',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
is($q_risky->{status}, 'REFERRED', 'HIGH-band property is referred even at a low premium');
is($q_risky->{risk_band}, 'HIGH', 'quote reports HIGH band');
ok(scalar @{ $q_risky->{risk_reasons} } >= 4, 'referred quote carries its reasons');

# ---- Claims history raises the score ----
my $q_claims = PIMS::Policy::quote($dbh, $admin, property_id => $safe, sum_insured => '300000', deductible => '250',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
$dbh->do(q{UPDATE policies SET status = 'BOUND' WHERE policy_id = ?}, undef, $q_claims->{policy_id});
my $before = PIMS::Customer::property_risk($dbh, $admin, $safe)->{score};
PIMS::Claim::open_claim($dbh, $admin, policy_id => $q_claims->{policy_id}, loss_date => '2026-03-01', description => 'Storm damage');
PIMS::Claim::open_claim($dbh, $admin, policy_id => $q_claims->{policy_id}, loss_date => '2026-04-01', description => 'Storm damage again');
my $after = PIMS::Customer::property_risk($dbh, $admin, $safe)->{score};
ok($after > $before, 'prior claims raise the property risk score');

# ---- Customer detail data ----
my $c = PIMS::Customer::get_customer($dbh, $admin, $cust);
is($c->{last_name}, 'Risk', 'customer detail returns the surname');
is(scalar @{ $c->{properties} }, 2, 'customer detail lists both properties');
ok(scalar @{ $c->{policies} } >= 3, 'customer detail lists the policies');
is(PIMS::Customer::get_customer($dbh, $admin, 99999), undef, 'unknown customer returns undef');
ok(!eval { PIMS::Customer::get_customer($dbh, { user_id => 9, role => 'NOBODY' }, $cust); 1 }, 'unknown role refused');

$dbh->disconnect;
done_testing();
