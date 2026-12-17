#!/usr/bin/perl
# Tests for the integrity checker (each check must fire on bad data and stay quiet on good data),
# global search, and the configuration view. Throwaway database. Run: perl t/integrity_search.t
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
use PIMS::Integrity;
use PIMS::Glossary;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/integ.db", '', '', { RaiseError => 1, PrintError => 0 });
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
$dbh->do(q{INSERT INTO customers (last_name, first_name, email) VALUES ('Integ','Ivy','ivy@example.test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'9 Check Ct','Testville','IC9 9IC','MASONRY',2002,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-IC-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,60000,'2026-02-01','OPEN')}, undef, $pol);
my $inv = $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
PIMS::Billing::record_payment($dbh, $u{billing}, $inv, '100.00');
my $claim = PIMS::Claim::open_claim($dbh, $u{claims}, policy_id => $pol, loss_date => '2026-03-01', description => 'Leak');
PIMS::Claim::set_reserve($dbh, $u{claims}, $claim->{claim_id}, '900.00', 'estimate');
PIMS::Claim::pay($dbh, $u{claims}, $claim->{claim_id}, '300.00', $cfg);

# ---- Integrity: clean data ----
my $clean = PIMS::Integrity::run_all($dbh, $u{admin});
is($clean->{ok}, 1, 'a consistent database reports clean');
is($clean->{checks}, scalar(PIMS::Integrity::check_names()), 'every check runs');
ok(!eval { PIMS::Integrity::run_all($dbh, $u{viewer}); 1 }, 'viewer cannot run integrity checks');

# Each check must fire on bad data. Corrupt one thing at a time, then restore it.
sub fires {
    my ($name, $corrupt, $restore) = @_;
    $corrupt->();
    my $r = PIMS::Integrity::run_all($dbh, $u{admin});
    my ($hit) = grep { $_->{check} eq $name } @{ $r->{problems} };
    $restore->();
    return $hit ? 1 : 0;
}
my $cid = $claim->{claim_id};
ok(fires('claim_paid_differs_from_payments',
         sub { $dbh->do(q{UPDATE claims SET paid_cents = 1 WHERE claim_id = ?}, undef, $cid) },
         sub { $dbh->do(q{UPDATE claims SET paid_cents = 30000 WHERE claim_id = ?}, undef, $cid) }),
   'paid total that disagrees with payments is detected');
ok(fires('claims_paid_over_reserve',
         sub { $dbh->do(q{UPDATE claims SET paid_cents = 99999999 WHERE claim_id = ?}, undef, $cid) },
         sub { $dbh->do(q{UPDATE claims SET paid_cents = 30000 WHERE claim_id = ?}, undef, $cid) }),
   'paid over reserve on an open claim is detected');
ok(fires('invoice_paid_but_balance_open',
         sub { $dbh->do(q{UPDATE invoices SET status = 'PAID' WHERE invoice_id = ?}, undef, $inv) },
         sub { $dbh->do(q{UPDATE invoices SET status = 'OPEN' WHERE invoice_id = ?}, undef, $inv) }),
   'a PAID invoice with money outstanding is detected');
ok(fires('overpaid_invoice',
         sub { $dbh->do(q{INSERT INTO payments (invoice_id, amount_cents, entered_by) VALUES (?,999999,?)}, undef, $inv, $u{billing}{user_id}) },
         sub { $dbh->do(q{DELETE FROM payments WHERE amount_cents = 999999}) }),
   'an overpaid invoice is detected');
ok(fires('fraud_flag_without_open_review',
         sub { $dbh->do(q{UPDATE claims SET fraud_flag = 1 WHERE claim_id = ?}, undef, $cid) },
         sub { $dbh->do(q{UPDATE claims SET fraud_flag = 0 WHERE claim_id = ?}, undef, $cid) }),
   'a fraud flag with no open review is detected');
# The schema itself forbids this row, so the check is exercised by bypassing the constraint for one insert.
ok(fires('complaint_due_before_receipt',
         sub { $dbh->do('PRAGMA ignore_check_constraints = ON');
               $dbh->do(q{INSERT INTO complaints (customer_id, summary, received_on, due_on) VALUES (?,'bad','2026-05-10','2026-05-01')}, undef, $cust);
               $dbh->do('PRAGMA ignore_check_constraints = OFF') },
         sub { $dbh->do(q{DELETE FROM complaints WHERE summary = 'bad'}) }),
   'a complaint due before it was received is detected');
ok(fires('reconciliation_payment_missing',
         sub { $dbh->do(q{INSERT INTO reconciliation_lines (batch_ref, line_no, policy_no, amount_cents, value_date, match_status, payment_id)
                          VALUES ('CHK',1,'POL-IC-1',100,'2026-06-01','MATCHED',NULL)}) },
         sub { $dbh->do(q{DELETE FROM reconciliation_lines WHERE batch_ref = 'CHK'}) }),
   'a matched reconciliation line with no payment is detected');
my $after = PIMS::Integrity::run_all($dbh, $u{admin});
is($after->{ok}, 1, 'after restoring every corruption the database is clean again');
is($dbh->selectrow_array(q{SELECT outcome FROM audit_log WHERE action = 'integrity.run' ORDER BY audit_id DESC LIMIT 1}),
   'OK', 'latest integrity run is audited as OK');

# ---- Global search ----
my $hits = PIMS::Glossary::search_all($dbh, $u{viewer}, 'Integ', 10);
is(scalar @{ $hits->{customers} }, 1, 'search finds the customer by surname');
is($hits->{customers}[0]{label}, 'Integ, Ivy', 'customer label is surname, forename');
my $ph = PIMS::Glossary::search_all($dbh, $u{viewer}, 'POL-IC', 10);
is(scalar @{ $ph->{policies} }, 1, 'search finds the policy by number');
my $ch = PIMS::Glossary::search_all($dbh, $u{viewer}, $claim->{claim_no}, 10);
is(scalar @{ $ch->{claims} }, 1, 'search finds the claim by number');
ok(!eval { PIMS::Glossary::search_all($dbh, $u{viewer}, 'x', 10); 1 }, 'one-character search refused');
ok(!eval { PIMS::Glossary::search_all($dbh, $u{viewer}, 'Integ', 500); 1 }, 'limit above 50 refused');
ok(!eval { PIMS::Glossary::search_all($dbh, { user_id => 9, role => 'NOBODY' }, 'Integ', 5); 1 }, 'unknown role refused');

# ---- Configuration view ----
my $view = PIMS::Glossary::config_view($cfg, $u{admin});
ok(exists $view->{search_limit}, 'configuration view shows search limit');
is($view->{db_marker}, 'PIMS-DEMO-DATABASE', 'configuration view shows the demo marker');
unlike($view->{db_path}, qr{[/\\]}, 'database path is shown as a file name only');
ok(!exists $view->{password}, 'configuration view has no password key');
ok(!eval { PIMS::Glossary::config_view($cfg, $u{viewer}); 1 }, 'viewer cannot see configuration');

$dbh->disconnect;
done_testing();

