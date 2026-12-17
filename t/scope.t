#!/usr/bin/perl
# Tests for lifecycle, admin, commissions, instalments, recoveries, fraud clearance and moratoriums.
# Runs on a throwaway database in the temp folder. Run: perl t/scope.t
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
use PIMS::Claim;
use PIMS::Lifecycle;
use PIMS::Extras;
use PIMS::Admin;
use PIMS::Money;

# ---- Pure arithmetic ----
is(PIMS::Lifecycle::days_between('2026-01-01', '2027-01-01'), 365, 'days between dates');
is(PIMS::Lifecycle::unearned_cents(premium_cents => 120000, start_date => '2026-01-01',
   end_date => '2027-01-01', cancel_date => '2026-07-02'), 60164, 'pro-rata refund matches independent calculation');
is(PIMS::Lifecycle::unearned_cents(premium_cents => 120000, start_date => '2026-01-01',
   end_date => '2027-01-01', cancel_date => '2026-01-01'), 120000, 'cancelling on day one refunds the whole premium');
eval { PIMS::Lifecycle::unearned_cents(premium_cents => 1, start_date => '2026-01-01',
   end_date => '2027-01-01', cancel_date => '2028-01-01') };
like($@, qr/outside the policy period/, 'cancellation after the term is refused');
is_deeply([PIMS::Extras::instalments(100001, 4)], [25000, 25000, 25000, 25001], 'instalments sum exactly and last absorbs rounding');
eval { PIMS::Extras::instalments(100, 1) }; like($@, qr/between 2 and 12/, 'one instalment is refused');

# ---- Throwaway database ----
my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/scope.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['uw', 'UNDERWRITER'], ['billing', 'BILLING'], ['claims', 'CLAIMS'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

my $cid = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Scope', first_name => 'Case');
my $pid = PIMS::Customer::add_property($dbh, $u{admin}, customer_id => $cid, address => '4 Lane', city => 'York',
    postcode => 'YO1', construction => 'MASONRY', year_built => 1990, replacement_value => '400000');
my $q = PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '300000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
PIMS::Policy::bind($dbh, $u{admin}, $q->{policy_id});

# ---- Lifecycle ----
my $end = PIMS::Lifecycle::cancel_pro_rata($dbh, $u{admin}, $q->{policy_id}, '2026-07-02', $cfg);
is($end->{refund_cents}, 0 + $end->{refund_cents}, 'cancel returns a refund amount');
ok($end->{refund_cents} > 0, 'mid-term cancellation creates a refund');
is($dbh->selectrow_array('SELECT status FROM policies WHERE policy_id = ?', undef, $q->{policy_id}), 'CANCELLED',
   'cancelled policy status is CANCELLED');
my $ref_status = $dbh->selectrow_array('SELECT status FROM refunds WHERE refund_id = ?', undef, $end->{refund_id});
is($ref_status, 'PENDING', 'refund starts PENDING');
eval { PIMS::Lifecycle::approve_refund($dbh, $u{admin}, $end->{refund_id}, $cfg) };
like($@, qr/different person/, 'the refund requester cannot approve their own refund');
eval { PIMS::Lifecycle::approve_refund($dbh, $u{claims}, $end->{refund_id}, $cfg) };
like($@, qr/Access denied/, 'a claims handler cannot approve refunds');
PIMS::Lifecycle::approve_refund($dbh, $u{billing}, $end->{refund_id}, $cfg);
is($dbh->selectrow_array('SELECT status FROM refunds WHERE refund_id = ?', undef, $end->{refund_id}), 'APPROVED',
   'a different billing clerk can approve the refund');

# A second policy: renewal and endorsement
my $q2 = PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '200000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
PIMS::Policy::bind($dbh, $u{admin}, $q2->{policy_id});
my $e = PIMS::Lifecycle::endorse($dbh, $u{admin}, $q2->{policy_id}, sum_insured => '250000');
ok($e->{additional_cents} >= 0, 'endorsement reports an additional premium, never negative');
eval { PIMS::Lifecycle::endorse($dbh, $u{admin}, $q2->{policy_id}, sum_insured => '999999999') };
like($@, qr/cannot exceed replacement value/, 'endorsement above replacement value refused');
my $ren = PIMS::Lifecycle::renew($dbh, $u{admin}, $q2->{policy_id}, '2027-01-01');
is($ren->{status}, 'QUOTED', 'renewal creates a QUOTED successor policy');
is($dbh->selectrow_array('SELECT status FROM policies WHERE policy_id = ?', undef, $q2->{policy_id}), 'EXPIRED',
   'renewed predecessor is EXPIRED');
eval { PIMS::Lifecycle::renew($dbh, $u{admin}, $q2->{policy_id}, '2027-01-01') };
like($@, qr/Only BOUND|already been renewed/, 'a policy cannot be renewed twice');

# ---- Admin ----
eval { PIMS::Admin::create_user($dbh, $u{viewer}, username => 'newbie', full_name => 'New', role => 'VIEWER', password => 'Passw0rd') };
like($@, qr/Access denied/, 'only ADMIN may create users');
eval { PIMS::Admin::create_user($dbh, $u{admin}, username => 'Bad Name', full_name => 'X', role => 'VIEWER', password => 'Passw0rd') };
like($@, qr/Username must/, 'invalid username refused');
eval { PIMS::Admin::create_user($dbh, $u{admin}, username => 'weakpw', full_name => 'X', role => 'VIEWER', password => 'short') };
like($@, qr/at least 8/, 'short password refused');
eval { PIMS::Admin::create_user($dbh, $u{admin}, username => 'nodigit', full_name => 'X', role => 'VIEWER', password => 'onlyletters') };
like($@, qr/letter and a digit/, 'password without a digit refused');
my $nid = PIMS::Admin::create_user($dbh, $u{admin}, username => 'newbie', full_name => 'New User', role => 'VIEWER', password => 'Passw0rd');
ok($nid > 0, 'ADMIN creates a user');
my $login = PIMS::Security::login($dbh, $cfg, 'newbie', 'Passw0rd');
ok($login->{ok} && $login->{must_change_password}, 'new user logs in and is flagged to change password');
eval { PIMS::Admin::set_role($dbh, $u{admin}, $u{admin}{user_id}, 'VIEWER') };
like($@, qr/own role/, 'an admin cannot change their own role');
eval { PIMS::Admin::set_active($dbh, $u{admin}, $u{admin}{user_id}, 0) };
like($@, qr/own account/, 'an admin cannot disable their own account');
PIMS::Admin::set_active($dbh, $u{admin}, $nid, 0);
my $denied = PIMS::Security::login($dbh, $cfg, 'newbie', 'Passw0rd');
ok(!$denied->{ok}, 'a disabled user cannot log in');
PIMS::Admin::set_active($dbh, $u{admin}, $nid, 1);
PIMS::Admin::reset_password($dbh, $u{admin}, $nid, 'Temp1234');
ok(PIMS::Security::login($dbh, $cfg, 'newbie', 'Temp1234')->{must_change_password}, 'admin reset forces a password change');
my $cp = eval { PIMS::Admin::change_password($dbh, { user_id => $nid, role => 'VIEWER' }, 'Temp1234', 'Newer5678') };
ok($cp, 'user can change their own password with the current one');
eval { PIMS::Admin::change_password($dbh, { user_id => $nid, role => 'VIEWER' }, 'wrong', 'Another99') };
like($@, qr/Current password is incorrect/, 'password change needs the current password');

# ---- Commissions, plans, recoveries, fraud, moratoriums ----
my $comm = PIMS::Extras::set_commission($dbh, $u{admin}, $q->{policy_id}, 'Broker A', 1500);
is($comm, PIMS::Money::percent_of($dbh->selectrow_array('SELECT premium_cents FROM policies WHERE policy_id=?', undef, $q->{policy_id}), 1500),
   'commission is the rate applied to the premium');
eval { PIMS::Extras::set_commission($dbh, $u{admin}, $q->{policy_id}, 'Broker A', 5000) };
like($@, qr/0 to 3000/, 'commission above 30% refused');
my $ren_bound = $ren->{new_policy_id};
PIMS::Policy::bind($dbh, $u{admin}, $ren_bound);
my $ids = PIMS::Extras::create_instalment_plan($dbh, $u{billing}, $ren_bound, '1000.00', 4, '2026-03-01');
is(scalar @$ids, 4, 'plan creates four invoices');
my $plan_total = $dbh->selectrow_array('SELECT SUM(amount_cents) FROM invoices WHERE policy_id = ? AND due_date LIKE ?',
                                       undef, $ren_bound, '2026-%');
is($plan_total, 100000, 'plan instalments sum to the total');
eval { PIMS::Extras::create_instalment_plan($dbh, $u{billing}, $q->{policy_id}, '100', 2, '2026-03-01') };
like($@, qr/BOUND/, 'plan on a cancelled policy refused');

my $c = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $ren_bound, loss_date => '2027-02-01', description => 'Fire');
PIMS::Claim::set_reserve($dbh, $u{claims}, $c->{claim_id}, '20000');
PIMS::Claim::pay($dbh, $u{claims}, $c->{claim_id}, '5000', $cfg);
is(PIMS::Extras::record_recovery($dbh, $u{claims}, $c->{claim_id}, 'SUBROGATION', '1000'), 100000,
   'recovery is recorded and totalled');
eval { PIMS::Extras::record_recovery($dbh, $u{claims}, $c->{claim_id}, 'SALVAGE', '999999') };
like($@, qr/cannot exceed/, 'recovery above the amount paid refused');
eval { PIMS::Extras::record_recovery($dbh, $u{billing}, $c->{claim_id}, 'SALVAGE', '1') };
like($@, qr/Access denied/, 'billing cannot record claim recoveries');

$dbh->do(q{UPDATE claims SET fraud_flag = 1 WHERE claim_id = ?}, undef, $c->{claim_id});
eval { PIMS::Extras::clear_fraud_flag($dbh, $u{claims}, $c->{claim_id}, '') };
like($@, qr/reason is required/, 'clearing a fraud flag needs a reason');
PIMS::Extras::clear_fraud_flag($dbh, $u{claims}, $c->{claim_id}, 'Documents verified');
is($dbh->selectrow_array('SELECT fraud_flag FROM claims WHERE claim_id = ?', undef, $c->{claim_id}), 0, 'fraud flag cleared with reason');
eval { PIMS::Extras::clear_fraud_flag($dbh, $u{claims}, $c->{claim_id}, 'again') };
like($@, qr/not flagged/, 'clearing an unflagged claim refused');

PIMS::Extras::set_moratorium($dbh, $u{uw}, 'DM9', 'Flood zone', 1);
is(PIMS::Extras::is_moratorium($dbh, 'DM9 1AB'), 'DM9', 'postcode under an active moratorium is detected');
is(PIMS::Extras::is_moratorium($dbh, 'YO1 1AA'), undef, 'postcode outside moratoriums is not blocked');
PIMS::Extras::set_moratorium($dbh, $u{uw}, 'DM9', 'Flood zone', 0);
is(PIMS::Extras::is_moratorium($dbh, 'DM9 1AB'), undef, 'cleared moratorium no longer blocks');
eval { PIMS::Extras::set_moratorium($dbh, $u{billing}, 'DM9', 'x', 1) };
like($@, qr/Access denied/, 'billing cannot set moratoriums');

$dbh->disconnect;
done_testing();
