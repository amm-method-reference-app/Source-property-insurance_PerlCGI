#!/usr/bin/perl
# Tests for customer edit (with duplicate and format checks) and claim search.
# Runs on a throwaway database built from the real schema. Run: perl t/edit_search.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Customer;
use PIMS::Claim;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/edit.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['viewer', 'VIEWER'], ['uw', 'UNDERWRITER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

my $ann = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Edit', first_name => 'Ann', email => 'ann@example.test');
my $ben = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Edit', first_name => 'Ben');

# ---- Customer edit ----
ok(PIMS::Customer::update_customer($dbh, $u{admin}, $ann, last_name => 'Edit', first_name => 'Anne',
   email => 'anne@example.test', phone => '+44 (0)113 555-0100'), 'customer edit saves');
my $c = PIMS::Customer::get_customer($dbh, $u{viewer}, $ann);
is($c->{first_name}, 'Anne', 'forename change persisted');
is($c->{email}, 'anne@example.test', 'email change persisted');
my ($audit) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'customer.update' AND entity_id = ?}, undef, $ann);
is($audit, 1, 'edit is audited');

ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, $ann, last_name => 'Edit', first_name => 'Ben'); 1 },
   'edit cannot take another customer\'s name');
like($@, qr/Another customer already has this name/, 'duplicate refusal explains itself');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, $ann, last_name => '', first_name => 'Anne'); 1 }, 'blank surname refused');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, $ann, last_name => 'Edit', first_name => 'Anne', email => 'bad-email'); 1 },
   'invalid email refused');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, $ann, last_name => 'Edit', first_name => 'Anne', phone => '<script>'); 1 },
   'phone with markup refused');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{viewer}, $ann, last_name => 'Edit', first_name => 'Anne'); 1 },
   'viewer cannot edit a customer');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, 99999, last_name => 'Ghost', first_name => 'Nobody'); 1 },
   'unknown customer refused');
ok(!eval { PIMS::Customer::update_customer($dbh, $u{admin}, "1; DROP", last_name => 'X', first_name => 'Y'); 1 },
   'non-numeric customer id refused');
my $still = PIMS::Customer::get_customer($dbh, $u{viewer}, $ben);
is($still->{first_name}, 'Ben', 'other customers are unchanged by failed edits');

# ---- Claim search ----
my $prop_cust = $ann;
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'5 Search St','Testville','SS5 5SS','MASONRY',2000,50000000)}, undef, $prop_cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-SRCH-9',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $prop_cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
my $cl = PIMS::Claim::open_claim($dbh, $u{admin}, policy_id => $pol, loss_date => '2026-05-01', description => 'Fire');

my $by_claim = PIMS::Claim::search_claims($dbh, $u{viewer}, $cl->{claim_no}, 50);
is(scalar @$by_claim, 1, 'search finds the claim by claim number');
my $by_policy = PIMS::Claim::search_claims($dbh, $u{viewer}, 'POL-SRCH', 50);
is(scalar @$by_policy, 1, 'search finds the claim by policy number');
my $by_name = PIMS::Claim::search_claims($dbh, $u{viewer}, 'Edit', 50);
is(scalar @$by_name, 1, 'search finds the claim by customer surname');
is(scalar @{ PIMS::Claim::search_claims($dbh, $u{viewer}, 'Nothing-Matches', 50) }, 0, 'no match returns an empty list');
ok(!eval { PIMS::Claim::search_claims($dbh, $u{viewer}, 'x', 50); 1 }, 'one-character search refused');
ok(!eval { PIMS::Claim::search_claims($dbh, $u{viewer}, 'a' x 61, 50); 1 }, 'over-long search refused');
ok(!eval { PIMS::Claim::search_claims($dbh, $u{viewer}, 'Edit', 0); 1 }, 'zero limit refused');
ok(!eval { PIMS::Claim::search_claims($dbh, { user_id => 9, role => 'NOBODY' }, 'Edit', 50); 1 }, 'unknown role refused');

$dbh->disconnect;
done_testing();
