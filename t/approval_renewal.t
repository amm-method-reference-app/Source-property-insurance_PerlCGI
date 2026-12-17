#!/usr/bin/perl
# Tests for second-person payment approval and renewal pricing.
# Throwaway database built from the real schema. Run: perl t/approval_renewal.t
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
use PIMS::ApprovalQueue;
use PIMS::Renewals;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/appr.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
for my $row (['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100], ['CONSTRUCTION_PCT', 'FRAME', 0, 130],
             ['CONSTRUCTION_PCT', 'STEEL', 0, 90], ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110]) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['claims', 'CLAIMS'], ['claims2', 'CLAIMS'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1], username => $spec->[0] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Appr','Ari')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'6 Approval Ave','Testville','AP6 6AP','FRAME',1970,90000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-AP-1',?,?,'BOUND',60000000,200000,50000,'2026-06-01','2026-07-10')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

my $claim = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-06-05', description => 'Large fire');
my $cid = $claim->{claim_id};
PIMS::Claim::set_reserve($dbh, $u{claims}, $cid, '50000.00', 'Surveyor estimate');

# ---- Approval queue ----
ok(!eval { PIMS::ApprovalQueue::request($dbh, $u{claims}, $cid, '100.00', 'small', $cfg); 1 },
   'a payment under the approval limit is not sent for approval');
like($@, qr/can be paid directly/, 'refusal explains the direct limit');
my $req = PIMS::ApprovalQueue::request($dbh, $u{claims}, $cid, '20000.00', 'Rebuild first stage', $cfg);
ok($req, 'large payment request raised');
is(scalar @{ PIMS::ApprovalQueue::pending($dbh, $u{admin}) }, 1, 'one request is pending');
ok(!eval { PIMS::ApprovalQueue::pending($dbh, $u{viewer}); 1 }, 'viewer cannot see the approval queue');
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{claims}, $req, 'APPROVED', 'self', $cfg); 1 },
   'a claims user cannot approve (needs admin.write)');
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{admin}, $req, 'MAYBE', 'x', $cfg); 1 }, 'unknown outcome refused');
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{admin}, 99999, 'APPROVED', 'x', $cfg); 1 }, 'unknown request refused');

# A payment with an open fraud review must not post when approved: the request stays pending.
$dbh->do(q{INSERT INTO fraud_reviews (claim_id, status, opened_by, note) VALUES (?, 'OPEN', ?, 'Hold for test')},
         undef, $cid, $u{claims}{user_id});
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{admin}, $req, 'APPROVED', 'Looks fine', $cfg); 1 },
   'approval fails while a fraud hold is open');
is($dbh->selectrow_array(q{SELECT status FROM payment_requests WHERE request_id = ?}, undef, $req), 'PENDING',
   'a failed approval leaves the request pending');
is($dbh->selectrow_array(q{SELECT paid_cents FROM claims WHERE claim_id = ?}, undef, $cid), 0, 'no money moved on failure');
$dbh->do(q{UPDATE fraud_reviews SET status = 'CLEARED', decided_by = ?, decided_at = datetime('now') WHERE claim_id = ?},
         undef, $u{admin}{user_id}, $cid);

ok(PIMS::ApprovalQueue::decide($dbh, $u{admin}, $req, 'APPROVED', 'Surveyor confirmed', $cfg), 'admin approves once the hold is clear');
is($dbh->selectrow_array(q{SELECT paid_cents FROM claims WHERE claim_id = ?}, undef, $cid), 2000000, 'approved amount is paid');
is($dbh->selectrow_array(q{SELECT status FROM payment_requests WHERE request_id = ?}, undef, $req), 'APPROVED', 'request marked approved');
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{admin}, $req, 'REJECTED', 'again', $cfg); 1 }, 'a decided request cannot be decided again');

my $req2 = PIMS::ApprovalQueue::request($dbh, $u{claims}, $cid, '15000.00', 'Contents', $cfg);
ok(PIMS::ApprovalQueue::decide($dbh, $u{admin}, $req2, 'REJECTED', 'Not covered', $cfg), 'rejection recorded');
is($dbh->selectrow_array(q{SELECT paid_cents FROM claims WHERE claim_id = ?}, undef, $cid), 2000000, 'rejection moves no money');
ok(!eval { PIMS::ApprovalQueue::request($dbh, $u{claims}, 99999, '20000.00', 'x', $cfg); 1 }, 'request on a missing claim refused');
ok(!eval { PIMS::ApprovalQueue::request($dbh, $u{viewer}, $cid, '20000.00', 'x', $cfg); 1 }, 'viewer cannot request payments');

# Requester cannot approve their own request, even when the approver is also a claims user.
my $req3 = PIMS::ApprovalQueue::request($dbh, $u{claims2}, $cid, '12000.00', 'Stock', $cfg);
ok(!eval { PIMS::ApprovalQueue::decide($dbh, $u{claims2}, $req3, 'APPROVED', 'mine', $cfg); 1 },
   'requester cannot approve their own request');

# ---- Renewals ----
my $n = PIMS::Renewals::price_due($dbh, $u{admin}, '2026-06-20', 30);
is($n, 1, 'one policy ending within 30 days is priced');
my $q = PIMS::Renewals::quotes_for($dbh, $u{viewer}, '2026-06-20');
is(scalar @$q, 1, 'the renewal quote is listed');
is($q->[0]{policy_no}, 'POL-AP-1', 'quote names the policy');
ok($q->[0]{premium_cents} >= 1, 'renewal premium is positive');
ok(grep({ $_->{risk_band} =~ /^(LOW|MEDIUM|HIGH)$/ } @$q), 'risk band is one of LOW, MEDIUM, HIGH');
is(PIMS::Renewals::price_due($dbh, $u{admin}, '2026-06-20', 30), 0, 'rerunning on the same day prices nothing new');
is(PIMS::Renewals::price_due($dbh, $u{admin}, '2026-06-21', 30), 1, 'a later date reprices the policy');
is(scalar @{ PIMS::Renewals::quotes_for($dbh, $u{viewer}, '2026-06-21') }, 1, 'the later quote is listed');
ok(!eval { PIMS::Renewals::price_due($dbh, $u{viewer}, '2026-06-20', 30); 1 }, 'viewer cannot price renewals');
ok(!eval { PIMS::Renewals::price_due($dbh, $u{admin}, '2026-06-20', 0); 1 }, 'zero window refused');
ok(!eval { PIMS::Renewals::price_due($dbh, $u{admin}, '2026-02-31', 30); 1 }, 'impossible pricing date refused');

$dbh->disconnect;
done_testing();
