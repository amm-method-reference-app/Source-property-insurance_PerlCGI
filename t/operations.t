#!/usr/bin/perl
# Tests for subrogation, customer statements and receipts, and the role inbox.
# Runs on a throwaway database built from the real schema. Run: perl t/operations.t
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
use PIMS::Billing;
use PIMS::Subrogation;
use PIMS::Statements;
use PIMS::Inbox;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/ops.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['claims', 'CLAIMS'], ['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1], username => $spec->[0] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name, email) VALUES ('Ops','Olga','olga@example.test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'7 Ops Way','Testville','OP7 7OP','FRAME',1990,60000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-OPS-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

# Two invoices: one paid in part, one fully paid, and one not yet due.
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2026-03-01','OPEN')}, undef, $pol);
my $inv1 = $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2026-06-01','OPEN')}, undef, $pol);
my $inv2 = $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2027-01-01','OPEN')}, undef, $pol);
PIMS::Billing::record_payment($dbh, $u{billing}, $inv1, '200.00');
PIMS::Billing::record_payment($dbh, $u{billing}, $inv2, '600.00');
my $pay_id = $dbh->selectrow_array(q{SELECT payment_id FROM payments WHERE invoice_id = ? ORDER BY payment_id LIMIT 1}, undef, $inv1);

# ---- Statement ----
my $st = PIMS::Statements::statement($dbh, $u{viewer}, $cust, '2026-07-01');
is(scalar @{ $st->{lines} }, 2, 'statement lists invoices due by the as-of date only');
is($st->{billed_cents}, 120000, 'billed total');
is($st->{paid_cents}, 80000, 'paid total');
is($st->{due_cents}, 40000, 'due total');
is(PIMS::Statements::statement($dbh, $u{viewer}, $cust, '2026-01-01')->{due_cents}, 0, 'nothing due before first invoice');
ok(!eval { PIMS::Statements::statement($dbh, $u{viewer}, $cust, '2026-02-30'); 1 }, 'impossible as-of date refused');
ok(!eval { PIMS::Statements::statement($dbh, $u{viewer}, 99999, '2026-07-01'); 1 }, 'unknown customer refused');

# ---- Receipt ----
my $rc = PIMS::Statements::receipt($dbh, $u{viewer}, $pay_id);
is($rc->{amount_text}, '200.00', 'receipt shows the amount as currency text');
is($rc->{policy_no}, 'POL-OPS-1', 'receipt names the policy');
is($rc->{username}, 'billing', 'receipt names who entered the payment');
ok(!eval { PIMS::Statements::receipt($dbh, $u{viewer}, 99999); 1 }, 'unknown receipt refused');

# ---- Subrogation ----
my $claim = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-04-01', description => 'Hit by a van');
my $cid = $claim->{claim_id};
ok(!eval { PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'OPEN', 'Third party identified'); 1 },
   'subrogation needs a payment first');
PIMS::Claim::set_reserve($dbh, $u{claims}, $cid, '2000.00', 'Initial reserve');
PIMS::Claim::pay($dbh, $u{claims}, $cid, '1000.00', PIMS::Config->load);
is(PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'OPEN', 'Third party identified'), 'OPEN', 'subrogation opens once paid');
is(scalar @{ PIMS::Subrogation::work_list($dbh, $u{viewer}) }, 1, 'open subrogation appears on the work list');
ok(!eval { PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'RECOVERED', 'skip ahead'); 1 }, 'cannot skip PURSUING');
is(PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'PURSUING', 'Letter sent to insurer'), 'PURSUING', 'move to pursuing');
is(PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'RECOVERED', 'Insurer paid'), 'RECOVERED', 'move to recovered');
ok(!eval { PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'OPEN', 'reopen'); 1 }, 'recovered is final');
is(scalar @{ PIMS::Subrogation::work_list($dbh, $u{viewer}) }, 0, 'closed subrogation leaves the work list');
my ($notes) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM claim_activity WHERE claim_id = ?}, undef, $cid);
is($notes, 3, 'each subrogation step is written to the claim activity');
ok(!eval { PIMS::Subrogation::move($dbh, $u{viewer}, $cid, 'OPEN', 'x'); 1 }, 'viewer cannot move subrogation');
ok(!eval { PIMS::Subrogation::move($dbh, $u{claims}, $cid, 'BOGUS', 'x'); 1 }, 'unknown subrogation status refused');

# A second claim written off.
my $c2 = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-05-01', description => 'Storm');
PIMS::Claim::set_reserve($dbh, $u{claims}, $c2->{claim_id}, '800.00', 'Initial reserve');
PIMS::Claim::pay($dbh, $u{claims}, $c2->{claim_id}, '500.00', PIMS::Config->load);
PIMS::Subrogation::move($dbh, $u{claims}, $c2->{claim_id}, 'OPEN', 'Insurer unknown');
is(PIMS::Subrogation::move($dbh, $u{claims}, $c2->{claim_id}, 'WRITTEN_OFF', 'No recovery possible'), 'WRITTEN_OFF', 'write off');

# ---- Inbox ----
$dbh->do(q{INSERT INTO tasks (title, assigned_role, due_date) VALUES ('Check claim paperwork','CLAIMS','2026-08-01')});
my $task_id = $dbh->last_insert_id(undef, undef, 'tasks', 'task_id');
$dbh->do(q{INSERT INTO tasks (title, assigned_role, due_date) VALUES ('Reconcile receipts','BILLING','2026-08-02')});
is(scalar @{ PIMS::Inbox::open_tasks_for($dbh, $u{claims}) }, 1, 'claims user sees only claims tasks');
ok(!eval { PIMS::Inbox::complete_task($dbh, $u{billing}, $task_id); 1 }, 'billing cannot complete a claims task');
ok(PIMS::Inbox::complete_task($dbh, $u{claims}, $task_id), 'claims user completes own task');
is(scalar @{ PIMS::Inbox::open_tasks_for($dbh, $u{claims}) }, 0, 'completed task leaves the inbox');
ok(!eval { PIMS::Inbox::complete_task($dbh, $u{claims}, $task_id); 1 }, 'a done task cannot be completed again');
ok(!eval { PIMS::Inbox::complete_task($dbh, $u{claims}, 'abc'); 1 }, 'non-numeric task id refused');

$dbh->do(q{INSERT INTO notifications (user_role, message, run_date) VALUES ('BILLING','Invoice due soon','2026-07-01')});
my $note_id = $dbh->last_insert_id(undef, undef, 'notifications', 'notification_id');
is(scalar @{ PIMS::Inbox::notices_for($dbh, $u{billing}, 1) }, 1, 'billing sees its unread notice');
is(scalar @{ PIMS::Inbox::notices_for($dbh, $u{claims}, 0) }, 0, 'claims does not see billing notices');
ok(!eval { PIMS::Inbox::mark_read($dbh, $u{claims}, $note_id); 1 }, 'claims cannot mark a billing notice read');
ok(PIMS::Inbox::mark_read($dbh, $u{billing}, $note_id), 'billing marks its notice read');
is(scalar @{ PIMS::Inbox::notices_for($dbh, $u{billing}, 1) }, 0, 'read notice leaves the unread list');

$dbh->disconnect;
done_testing();
