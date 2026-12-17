#!/usr/bin/perl
# Tests for the newer modules: validation, risk scoring, reserves, fraud holds, letters,
# collections, commission payouts, dashboard and backup. Runs on a throwaway database.
# Run: perl t/modules.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Validate qw(iso_date bounded_int in_list required_text postcode_ok email_ok money_text);
use PIMS::Risk;
use PIMS::Reserves;
use PIMS::Fraud;
use PIMS::Claim;
use PIMS::Correspondence;
use PIMS::Collections;
use PIMS::Payouts;
use PIMS::Backup;
use PIMS::Billing;
use PIMS::Money;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/modules.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['claims', 'CLAIMS'], ['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1], username => $spec->[0] };
}

# ---- Validate ----
ok(eval { iso_date('Date', '2026-02-28'); 1 }, 'valid ISO date accepted');
ok(!eval { iso_date('Date', '2026-02-29'); 1 }, 'non-leap 29 Feb refused');
ok(eval { iso_date('Date', '2028-02-29'); 1 }, 'leap 29 Feb accepted');
ok(!eval { iso_date('Date', '2026-13-01'); 1 }, 'month 13 refused');
ok(eval { bounded_int('Count', 5, 0, 10); 1 }, 'bounded int inside range accepted');
ok(!eval { bounded_int('Count', 11, 0, 10); 1 }, 'bounded int above range refused');
is(in_list('Outcome', 'CLEARED', 'CLEARED', 'CONFIRMED'), 'CLEARED', 'in_list returns allowed value');
ok(!eval { in_list('Outcome', 'MAYBE', 'CLEARED', 'CONFIRMED'); 1 }, 'in_list refuses other values');
ok(!eval { required_text('Note', "   ", 50); 1 }, 'blank required text refused');
ok(!eval { required_text('Note', 'x' x 51, 50); 1 }, 'over-length text refused');
ok(eval { postcode_ok('SW1A 1AA'); 1 }, 'UK-style postcode accepted');
ok(!eval { postcode_ok('<script>'); 1 }, 'postcode with markup refused');
ok(eval { email_ok('a.b@example.test'); 1 }, 'email accepted');
ok(!eval { email_ok('not-an-email'); 1 }, 'email without @ refused');

# ---- Risk ----
my $bad = PIMS::Risk::score(construction => 'FRAME', flood_zone => 'HIGH', alarm => 0,
                            year_built => 1950, roof_year => 1960, as_of_year => 2026, prior_claims => 2);
is($bad->{score}, 19, 'frame/high flood/no alarm/old/2 claims scores 19');
is(PIMS::Risk::band($bad->{score}), 'HIGH', 'score 19 bands HIGH');
my $good = PIMS::Risk::score(construction => 'MASONRY', flood_zone => 'LOW', alarm => 1,
                             year_built => 2015, roof_year => 2015, as_of_year => 2026, prior_claims => 0);
is($good->{score}, 0, 'modern masonry with no claims scores 0');
is(PIMS::Risk::band(0), 'LOW', 'score 0 bands LOW');
is(PIMS::Risk::band(5), 'MEDIUM', 'score 5 bands MEDIUM');
ok(scalar @{ $bad->{reasons} } >= 5, 'reasons list explains each point');
ok(!eval { PIMS::Risk::score(construction => 'WOOD', flood_zone => 'LOW', alarm => 1, as_of_year => 2026); 1 },
   'unknown construction refused');

# ---- Fixture: customer, property, policy, claim ----
$dbh->do(q{INSERT INTO customers (last_name, first_name, email) VALUES ('Tester','Ann','ann@example.test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents, alarm)
           VALUES (?,'1 Test Rd','Testville','TS1 1AA','MASONRY',2000,50000000,1)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-T-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
my $claim = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-03-10', description => 'Water damage');
my $cid = $claim->{claim_id};
ok($cid, 'fixture claim opened');

# ---- Reserves ----
is(PIMS::Reserves::change_reserve($dbh, $u{claims}, $cid, '5000.00', 'Initial estimate'), 500000, 'reserve change returns new cents');
is($dbh->selectrow_array(q{SELECT reserve_cents FROM claims WHERE claim_id = ?}, undef, $cid), 500000, 'reserve stored');
my $hist = PIMS::Reserves::reserve_history($dbh, $u{viewer}, $cid);
is(scalar @$hist, 1, 'reserve history has one row');
is($hist->[0]{new_cents}, 500000, 'history records new amount');
is($hist->[0]{username}, 'claims', 'history names the user who changed it');
ok(!eval { PIMS::Reserves::change_reserve($dbh, $u{viewer}, $cid, '100.00', 'x'); 1 }, 'viewer cannot change reserves');
ok(!eval { PIMS::Reserves::change_reserve($dbh, $u{claims}, $cid, '-1.00', 'x'); 1 }, 'negative reserve refused');
is(PIMS::Reserves::change_reserve($dbh, $u{claims}, $cid, '5000.00', 'Same'), 500000, 'unchanged reserve is a no-op');
is(scalar @{ PIMS::Reserves::reserve_history($dbh, $u{viewer}, $cid) }, 1, 'no-op writes no history row');

# ---- Fraud hold blocks payment ----
my $rid = PIMS::Fraud::open_review($dbh, $u{claims}, $cid, 'Inconsistent invoices');
ok($rid, 'fraud review opened');
is(PIMS::Fraud::hold_on($dbh, $cid), 1, 'hold is on while review open');
ok(!eval { PIMS::Fraud::open_review($dbh, $u{claims}, $cid, 'again'); 1 }, 'second open review refused');
ok(!eval { PIMS::Claim::pay($dbh, $u{claims}, $cid, '10.00', $cfg); 1 }, 'payment refused while fraud hold open');
ok(!eval { PIMS::Fraud::decide($dbh, $u{claims}, $cid, 'CLEARED', 'ok'); 1 }, 'opener cannot decide own review');
is(PIMS::Fraud::decide($dbh, $u{admin}, $cid, 'CLEARED', 'Documents verified'), 'CLEARED', 'admin clears the review');
is(PIMS::Fraud::hold_on($dbh, $cid), 0, 'hold lifted after clearing');
ok(eval { PIMS::Claim::pay($dbh, $u{claims}, $cid, '10.00', $cfg); 1 }, 'payment allowed after clearing');
is(scalar @{ PIMS::Fraud::open_cases($dbh, $u{viewer}) }, 0, 'no open cases after clearing');

# ---- Settlement ----
ok(!eval { PIMS::Reserves::settle($dbh, $u{claims}, $cid, '9000.00', '2026-06-01'); 1 }, 'settlement above reserve refused');
ok(!eval { PIMS::Reserves::settle($dbh, $u{claims}, $cid, '1.00', '2026-06-01'); 1 }, 'settlement below paid refused');
is(PIMS::Reserves::settle($dbh, $u{claims}, $cid, '4000.00', '2026-06-01'), 400000, 'settlement recorded');
is($dbh->selectrow_array(q{SELECT status FROM claims WHERE claim_id = ?}, undef, $cid), 'CLOSED', 'settlement closes claim');
ok(!eval { PIMS::Reserves::change_reserve($dbh, $u{claims}, $cid, '100.00', 'x'); 1 }, 'closed claim reserve cannot change');

# Confirmed fraud closes a second claim as fraud.
my $c2 = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-04-01', description => 'Theft');
PIMS::Fraud::open_review($dbh, $u{claims}, $c2->{claim_id}, 'Staged loss suspected');
is(PIMS::Fraud::decide($dbh, $u{admin}, $c2->{claim_id}, 'CONFIRMED', 'Confirmed by investigator'), 'CONFIRMED', 'confirmed fraud decision');
is($dbh->selectrow_array(q{SELECT status FROM claims WHERE claim_id = ?}, undef, $c2->{claim_id}), 'CLOSED', 'confirmed fraud closes claim');

# ---- Correspondence ----
ok(PIMS::Correspondence::add_template($dbh, $u{admin}, 'RENEW_NOTICE', 'Renewal notice', 'Dear {{first_name}} {{last_name}}, policy {{policy_no}} ends {{end_date}}, premium {{premium}}.'),
   'template added');
ok(!eval { PIMS::Correspondence::add_template($dbh, $u{admin}, 'BAD', 'x', 'Hi {{nickname}}'); 1 }, 'unknown placeholder refused on save');
ok(!eval { PIMS::Correspondence::add_template($dbh, $u{admin}, 'lower', 'x', 'Hi'); 1 }, 'lowercase template code refused');
ok(!eval { PIMS::Correspondence::add_template($dbh, $u{claims}, 'OK_CODE', 'x', 'Hi'); 1 }, 'non-admin cannot add template');
my $text = PIMS::Correspondence::render('Hi {{first_name}}', first_name => 'Ann');
is($text, 'Hi Ann', 'render fills token');
ok(!eval { PIMS::Correspondence::render('Hi {{nickname}}', first_name => 'Ann'); 1 }, 'render refuses unknown token');
my $letter = PIMS::Correspondence::generate($dbh, $u{claims}, $cust, 'RENEW_NOTICE');
ok($letter, 'letter generated');
my $body = $dbh->selectrow_array(q{SELECT body FROM letters WHERE letter_id = ?}, undef, $letter);
like($body, qr/Dear Ann Tester, policy POL-T-1 ends 2026-12-31, premium 1,200\.00/, 'letter filled from customer and policy');
is(scalar @{ PIMS::Correspondence::letters_for($dbh, $u{viewer}, $cust) }, 1, 'letters listed for customer');

# ---- Collections ----
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,30000,'2026-02-01','OPEN')}, undef, $pol);
my $arrears = PIMS::Collections::arrears_report($dbh, $u{billing}, '2026-03-01');
is(scalar @$arrears, 1, 'arrears report lists the overdue policy');
is($arrears->[0]{days_late}, 28, 'days late computed');
is(scalar @{ PIMS::Collections::arrears_report($dbh, $u{billing}, '2026-01-15') }, 0, 'nothing overdue before due date');
is(PIMS::Collections::lapse_for_nonpayment($dbh, '2026-03-01', 60)->{lapsed}, 0, 'within grace: no lapse');
is(PIMS::Collections::lapse_for_nonpayment($dbh, '2026-03-01', 14)->{lapsed}, 1, 'past grace: policy lapses');
is($dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $pol), 'LAPSED', 'policy status LAPSED');
ok(!eval { PIMS::Collections::reinstate_if_paid($dbh, $u{billing}, $pol); 1 }, 'reinstatement refused while invoice open');
my ($inv) = $dbh->selectrow_array(q{SELECT invoice_id FROM invoices WHERE policy_id = ? AND status = 'OPEN'}, undef, $pol);
PIMS::Billing::record_payment($dbh, $u{billing}, $inv, '300.00');
is(PIMS::Collections::reinstate_if_paid($dbh, $u{billing}, $pol), 'BOUND', 'reinstated once paid');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM policy_history WHERE policy_id = ? AND to_status = 'LAPSED'}, undef, $pol), 1,
   'lapse written to policy history');

# ---- Payouts and dashboard ----
$dbh->do(q{INSERT INTO commissions (policy_id, broker, rate_bp, amount_cents) VALUES (?,'Harbour Brokers',1000,12000)}, undef, $pol);
my $run = PIMS::Payouts::run_commission_payout($dbh, $u{billing}, '2026-07-01');
is($run->{total_cents}, 12000, 'payout total is the sum of commissions');
is($run->{brokers}, 1, 'one broker paid');
ok(!eval { PIMS::Payouts::run_commission_payout($dbh, $u{billing}, '2026-07-01'); 1 }, 'payout cannot run twice for a date');
is(scalar @{ PIMS::Payouts::payouts_for($dbh, $u{viewer}, '2026-07-01') }, 1, 'payout rows recorded');
ok(!eval { PIMS::Payouts::run_commission_payout($dbh, $u{viewer}, '2026-07-02'); 1 }, 'viewer cannot run payouts');
my $dash = PIMS::Payouts::dashboard($dbh, $u{viewer}, '2026-03-01');
is($dash->{bound_policies}, 1, 'dashboard counts bound policies');
is($dash->{open_claims}, 0, 'dashboard counts open claims (both fixture claims closed by settlement and fraud decision)');

# ---- Backup ----
my $demo = "$dir/pims_demo_backup_src.db";
my $src = DBI->connect("dbi:SQLite:dbname=$demo", '', '', { RaiseError => 1 });
$src->do('PRAGMA foreign_keys = ON');
$src->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$src->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
$src->disconnect;
my $bdir = "$dir/backups";
my $rec = PIMS::Backup::take_backup($dbh, $u{admin}, $demo, 'PIMS-DEMO-DATABASE', $bdir);
ok(-f $rec->{file}, 'backup file created');
is(length $rec->{sha256}, 64, 'sha256 recorded');
ok($rec->{table_count} >= 30, 'backup reports table count');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM backups WHERE verified = 1}), 1, 'backup row recorded as verified');
ok(!eval { PIMS::Backup::take_backup($dbh, $u{viewer}, $demo, 'PIMS-DEMO-DATABASE', $bdir); 1 }, 'viewer cannot take backup');
ok(!eval { PIMS::Backup::take_backup($dbh, $u{admin}, $demo, 'WRONG-MARKER', $bdir); 1 }, 'backup refused for wrong marker');
ok(!eval { PIMS::Backup::restore($u{admin}, $rec->{file}, "$dir/pims_demo_target.db", 'PIMS-DEMO-DATABASE', 'nope'); 1 },
   'restore refused without phrase');
ok(!eval { PIMS::Backup::restore($u{admin}, $rec->{file}, "$dir/production.db", 'PIMS-DEMO-DATABASE', 'RESTORE-DEMO-DATABASE'); 1 },
   'restore refused for non-demo target path');
ok(eval { PIMS::Backup::restore($u{admin}, $rec->{file}, "$dir/pims_demo_target.db", 'PIMS-DEMO-DATABASE', 'RESTORE-DEMO-DATABASE'); 1 },
   'restore succeeds with phrase and demo path');

done_testing();
