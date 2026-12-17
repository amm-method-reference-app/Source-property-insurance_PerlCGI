#!/usr/bin/perl
# Tests for underwriting referrals, reinsurance cessions, documents and tasks.
# Runs on a throwaway database in the temp folder. Run: perl t/areas.t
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
use PIMS::Policy;
use PIMS::Underwriting;
use PIMS::Docs;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/areas.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['uw', 'UNDERWRITER'], ['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

my $cid = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Case', first_name => 'Test');
my $pid = PIMS::Customer::add_property($dbh, $u{admin}, customer_id => $cid, address => '9 Pine', city => 'Bath',
    postcode => 'BA1', construction => 'STEEL', year_built => 2000, replacement_value => '500000');
my $q = PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '100000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);

# ---- Referral workflow ----
$dbh->do(q{UPDATE policies SET status = 'REFERRED' WHERE policy_id = ?}, undef, $q->{policy_id});
my $ref = PIMS::Underwriting::open_referral($dbh, $u{admin}, $q->{policy_id}, 'Premium over threshold');
ok($ref > 0, 'open_referral returns the referral id (not an audit id)');
is($dbh->selectrow_array('SELECT policy_id FROM referrals WHERE referral_id = ?', undef, $ref), $q->{policy_id},
   'returned id points at the referral row for this policy');
is(scalar @{ PIMS::Underwriting::referral_queue($dbh, $u{admin}) }, 1, 'referral appears in the queue');
eval { PIMS::Underwriting::decide($dbh, $u{billing}, $ref, 'APPROVED') };
like($@, qr/Access denied/, 'billing clerk cannot decide a referral');
is(PIMS::Underwriting::decide($dbh, $u{admin}, $ref, 'APPROVED'), 'QUOTED', 'approval moves policy to QUOTED');
eval { PIMS::Underwriting::decide($dbh, $u{admin}, $ref, 'DECLINED') };
like($@, qr/already decided/, 'a referral cannot be decided twice');
PIMS::Policy::bind($dbh, $u{admin}, $q->{policy_id});
is($dbh->selectrow_array('SELECT status FROM policies WHERE policy_id = ?', undef, $q->{policy_id}), 'BOUND',
   'approved policy can be bound');
eval { PIMS::Underwriting::decide($dbh, $u{admin}, 999999, 'APPROVED') };
like($@, qr/not found/, 'deciding an unknown referral is refused');
eval { PIMS::Underwriting::decide($dbh, $u{uw}, $ref, 'MAYBE') };
like($@, qr/APPROVED or DECLINED/, 'invalid decision value refused');

# ---- Declined referral closes the policy ----
my $q2 = PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '90000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
$dbh->do(q{UPDATE policies SET status = 'REFERRED' WHERE policy_id = ?}, undef, $q2->{policy_id});
my $ref2 = PIMS::Underwriting::open_referral($dbh, $u{admin}, $q2->{policy_id}, 'Test decline');
is(PIMS::Underwriting::decide($dbh, $u{uw}, $ref2, 'DECLINED'), 'DECLINED', 'declined referral declines the policy');
eval { PIMS::Policy::bind($dbh, $u{admin}, $q2->{policy_id}) };
like($@, qr/Cannot/, 'declined policy cannot be bound');

# ---- Reinsurance cessions ----
$dbh->do(q{INSERT INTO treaties (reinsurer, share_bp, retention_cents) VALUES ('Alpha Re', 5000, 4000000)});
my $treaty = $dbh->last_insert_id(undef, undef, 'treaties', 'treaty_id');
is(PIMS::Underwriting::cede($dbh, $u{billing}, $q->{policy_id}, $treaty), 3000000,
   'cession is share of sum above retention (50% of 60,000.00)');
eval { PIMS::Underwriting::cede($dbh, $u{billing}, $q->{policy_id}, $treaty) };
like($@, qr/UNIQUE|constraint/i, 'the same policy cannot be ceded to the same treaty twice');
eval { PIMS::Underwriting::cede($dbh, $u{viewer}, $q->{policy_id}, $treaty) };
like($@, qr/Access denied/, 'viewer cannot cede');
$dbh->do(q{INSERT INTO treaties (reinsurer, share_bp, retention_cents, active) VALUES ('Old Re', 1000, 0, 0)});
my $inactive = $dbh->last_insert_id(undef, undef, 'treaties', 'treaty_id');
eval { PIMS::Underwriting::cede($dbh, $u{billing}, $q->{policy_id}, $inactive) };
like($@, qr/not active/, 'inactive treaty refused');

# ---- Documents ----
my $doc = PIMS::Docs::add_document($dbh, $u{admin}, entity => 'CUSTOMER', entity_id => $cid,
    title => 'Welcome', content => 'Synthetic letter');
ok($doc > 0, 'document saved');
is(scalar @{ PIMS::Docs::documents_for($dbh, $u{admin}, 'CUSTOMER', $cid) }, 1, 'document is listed for its customer');
eval { PIMS::Docs::add_document($dbh, $u{viewer}, entity => 'CUSTOMER', entity_id => $cid, title => 'x', content => 'y') };
like($@, qr/Access denied/, 'viewer cannot add documents');
eval { PIMS::Docs::add_document($dbh, $u{admin}, entity => 'POLICY', entity_id => 99999, title => 'x', content => 'y') };
like($@, qr/not found/, 'document must link to an existing entity');
eval { PIMS::Docs::add_document($dbh, $u{admin}, entity => 'CUSTOMER', entity_id => '1 OR 1=1', title => 'x', content => 'y') };
like($@, qr/must be a number/, 'non-numeric entity id refused');
eval { PIMS::Docs::add_document($dbh, $u{admin}, entity => 'CUSTOMER', entity_id => $cid, title => 'x', content => 'a' x 70000) };
like($@, qr/too large/, 'oversized document refused');
eval { PIMS::Docs::add_document($dbh, $u{admin}, entity => 'SHELL', entity_id => $cid, title => 'x', content => 'y') };
like($@, qr/Unknown document entity/, 'unknown entity type refused');

# ---- Tasks ----
PIMS::Docs::add_task($dbh, $u{admin}, 'Review queue', 'UNDERWRITER', '2027-01-31');
is(scalar @{ PIMS::Docs::tasks_for_role($dbh, $u{uw}) }, 1, 'underwriter sees underwriter task');
is(scalar @{ PIMS::Docs::tasks_for_role($dbh, $u{billing}) }, 0, 'billing clerk does not see underwriter task');
eval { PIMS::Docs::add_task($dbh, $u{uw}, 'x', 'VIEWER', '2027-01-31') };
like($@, qr/Access denied/, 'only ADMIN may create tasks');
eval { PIMS::Docs::add_task($dbh, $u{admin}, 'x', 'ROOT', '2027-01-31') };
like($@, qr/Unknown role/, 'unknown task role refused');

$dbh->disconnect;
done_testing();
