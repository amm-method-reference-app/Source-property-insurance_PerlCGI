#!/usr/bin/perl
# Tests for the claim and policy detail views, the dashboard figures and the backup command.
# Runs on a throwaway database built from the real schema. Run: perl t/detail.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Claim;
use PIMS::History;
use PIMS::Reserves;
use PIMS::Fraud;
use PIMS::Payouts;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/detail.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['claims', 'CLAIMS'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1], username => $spec->[0] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Detail','Dana')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'3 Detail Ln','Testville','DT3 3DD','STEEL',2005,60000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-D-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2026-03-01','PAID')}, undef, $pol);
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2026-09-01','OPEN')}, undef, $pol);

my $claim = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-05-01', description => 'Burst pipe');
my $cid = $claim->{claim_id};
PIMS::Reserves::change_reserve($dbh, $u{claims}, $cid, '8000.00', 'Plumber estimate');
PIMS::History::add_claim_note($dbh, $u{claims}, $cid, 'Photos received');
PIMS::Fraud::open_review($dbh, $u{admin}, $cid, 'Verify plumber invoice');

# ---- Claim detail ----
my $c = PIMS::History::claim_detail($dbh, $u{viewer}, $cid);
is($c->{claim_no}, $claim->{claim_no}, 'claim detail returns the claim number');
is($c->{policy_no}, 'POL-D-1', 'claim detail names the policy');
is(scalar @{ $c->{reserve_history} }, 1, 'claim detail includes reserve history');
is(scalar @{ $c->{activity} }, 1, 'claim detail includes activity notes');
is($c->{fraud_review}{status}, 'OPEN', 'claim detail shows the open fraud review');
is(PIMS::History::claim_detail($dbh, $u{viewer}, 99999), undef, 'unknown claim returns undef');
ok(!eval { PIMS::History::claim_detail($dbh, { user_id => 9, role => 'NOBODY' }, $cid); 1 }, 'unknown role refused');

# ---- Policy detail ----
my $p = PIMS::History::policy_detail($dbh, $u{viewer}, $pol);
is($p->{policy_no}, 'POL-D-1', 'policy detail returns the policy number');
is($p->{last_name}, 'Detail', 'policy detail names the customer');
is(scalar @{ $p->{invoices} }, 2, 'policy detail lists both invoices');
my @open = grep { $_->{status} eq 'OPEN' } @{ $p->{invoices} };
is(scalar @open, 1, 'one invoice is still open');
is(PIMS::History::policy_detail($dbh, $u{viewer}, 99999), undef, 'unknown policy returns undef');

# ---- Dashboard figures ----
my $d = PIMS::Payouts::dashboard($dbh, $u{viewer}, '2026-10-01');
is($d->{open_claims}, 1, 'dashboard counts the open claim');
is($d->{fraud_holds}, 1, 'dashboard counts the fraud hold');
is($d->{overdue_invoices}, 1, 'dashboard counts the overdue open invoice');
is($d->{bound_policies}, 1, 'dashboard counts the bound policy');
is($d->{open_reserves_cents}, 800000, 'open reserves are reserve less paid');

$dbh->disconnect;
done_testing();
