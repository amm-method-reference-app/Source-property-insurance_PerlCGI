#!/usr/bin/perl
# Tests for the batch jobs added in this round, the login log, and password history.
# Runs on a throwaway database built from the real schema. Run: perl t/wiring.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Admin;
use PIMS::Jobs;
use PIMS::Collections;
use PIMS::Payouts;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/wiring.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my ($salt, $hash) = PIMS::Security::hash_password('Start-Pass-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('admin','Admin','ADMIN',?,?)},
         undef, $salt, $hash);
my $admin = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'ADMIN', username => 'admin' };

# Fixture: one customer, property, bound policy with an overdue invoice and a commission.
$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Lapse','Test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'2 Test Rd','Testville','TS2 2BB','MASONRY',2000,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-W-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,30000,'2026-02-01','OPEN')}, undef, $pol);
$dbh->do(q{INSERT INTO commissions (policy_id, broker, rate_bp, amount_cents) VALUES (?,'Test Broker',1000,12000)}, undef, $pol);

# ---- Lapse job ----
my $within = PIMS::Jobs::lapse_nonpayment($dbh, '2026-02-20', 30);
is($within->{status}, 'OK', 'lapse job runs');
is($within->{lapsed}, 0, 'nothing lapses within the grace period');
my $lapse = PIMS::Jobs::lapse_nonpayment($dbh, '2026-04-01', 30);
is($lapse->{lapsed}, 1, 'policy past grace lapses');
is($dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $pol), 'LAPSED', 'status is LAPSED');
my $again = PIMS::Jobs::lapse_nonpayment($dbh, '2026-04-01', 30);
is($again->{lapsed}, 0, 'rerunning the lapse job changes nothing more');
my $run = $dbh->selectrow_hashref(q{SELECT status FROM job_runs WHERE job_name = 'lapse_nonpayment' ORDER BY job_run_id DESC LIMIT 1});
is($run->{status}, 'OK', 'lapse job run is logged as OK');

# ---- Commission payout job ----
# The lapsed policy above is no longer BOUND, so the payout uses a fresh bound policy.
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-W-2',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol2 = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO commissions (policy_id, broker, rate_bp, amount_cents) VALUES (?,'Test Broker',1000,12000)}, undef, $pol2);
my $pay = PIMS::Jobs::commission_payout($dbh, '2026-07-01');
is($pay->{status}, 'OK', 'payout job runs');
is($pay->{total_cents}, 12000, 'payout totals commissions on bound policies only');
my $pay2 = PIMS::Jobs::commission_payout($dbh, '2026-07-01');
is($pay2->{status}, 'FAILED', 'repeat payout for a date is refused');
like($pay2->{error}, qr/already ran/, 'refusal says why');
is(scalar @{ PIMS::Payouts::payouts_for($dbh, $admin, '2026-07-01') }, 1, 'one payout row, not doubled');

# ---- Purge job ----
$dbh->do(q{INSERT INTO notifications (user_role, message, run_date, read_flag) VALUES ('BILLING','old read',?,1)}, undef, '2024-01-01');
$dbh->do(q{INSERT INTO notifications (user_role, message, run_date, read_flag) VALUES ('BILLING','old unread',?,0)}, undef, '2024-01-01');
$dbh->do(q{INSERT INTO notifications (user_role, message, run_date, read_flag) VALUES ('BILLING','recent read',?,1)}, undef, '2026-12-01');
my $purge = PIMS::Jobs::purge_notifications($dbh, '2026-12-16', 365);
is($purge->{purged}, 1, 'purge removes only old read notifications');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM notifications}), 2, 'unread and recent notices kept');

# ---- Login log ----
my $ok = PIMS::Security::login($dbh, $cfg, 'admin', 'Start-Pass-2005!');
is($ok->{ok}, 1, 'correct password signs in');
my $bad = PIMS::Security::login($dbh, $cfg, 'admin', 'wrong-password');
is($bad->{ok}, 0, 'wrong password refused');
PIMS::Security::login($dbh, $cfg, 'nobody', 'whatever');
my $outcomes = $dbh->selectall_arrayref(q{SELECT outcome FROM login_log ORDER BY log_id}, { Slice => {} });
is_deeply([ map { $_->{outcome} } @$outcomes ], [qw(OK BAD_PASSWORD UNKNOWN_USER)], 'each attempt is logged with its outcome');
my ($leaked) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM login_log WHERE username = ?}, undef, 'Start-Pass-2005!');
is($leaked, 0, 'a password typed in the username box is not stored as a username');
my ($cols) = $dbh->selectrow_array(q{SELECT group_concat(name) FROM pragma_table_info('login_log')});
unlike($cols, qr/password/i, 'login_log has no password column');

# ---- Password history ----
ok(!eval { PIMS::Admin::change_password($dbh, { user_id => $admin->{user_id}, role => 'ADMIN' }, 'Start-Pass-2005!', 'Start-Pass-2005!'); 1 },
   'same password refused');
ok(eval { PIMS::Admin::change_password($dbh, { user_id => $admin->{user_id}, role => 'ADMIN' }, 'Start-Pass-2005!', 'Second-Pass-2005!'); 1 },
   'new password accepted');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM password_history WHERE user_id = ?}, undef, $admin->{user_id}), 1,
   'outgoing password kept in history');
ok(!eval { PIMS::Admin::change_password($dbh, { user_id => $admin->{user_id}, role => 'ADMIN' }, 'Second-Pass-2005!', 'Start-Pass-2005!'); 1 },
   'reuse of a recent password refused');
ok(eval { PIMS::Admin::change_password($dbh, { user_id => $admin->{user_id}, role => 'ADMIN' }, 'Second-Pass-2005!', 'Third-Pass-2005!'); 1 },
   'a third, new password accepted');

done_testing();
