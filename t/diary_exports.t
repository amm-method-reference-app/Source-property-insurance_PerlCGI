#!/usr/bin/perl
# Tests for the diary (own-entries rule, due dates) and the complaints and reconciliation exports.
# Throwaway database built from the real schema. Run: perl t/diary_exports.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Complaints;
use PIMS::Reconciliation;
use PIMS::Diary;
use PIMS::Report;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/diary.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['alice', 'CLAIMS'], ['bob', 'CLAIMS'], ['billing', 'BILLING']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1], username => $spec->[0] };
}
$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Diary','Dee')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');

# ---- Diary ----
my $d1 = PIMS::Diary::add_entry($dbh, $u{alice}, entity => 'CUSTOMER', entity_id => $cust,
                                follow_up_on => '2026-06-10', note => 'Call about renewal');
ok($d1, 'diary entry added');
PIMS::Diary::add_entry($dbh, $u{bob}, entity => 'CUSTOMER', entity_id => $cust,
                       follow_up_on => '2026-06-20', note => 'Send reminder');
ok(!eval { PIMS::Diary::add_entry($dbh, $u{alice}, entity => 'PLANET', entity_id => 1, follow_up_on => '2026-06-10', note => 'x'); 1 },
   'unknown entity type refused');
ok(!eval { PIMS::Diary::add_entry($dbh, $u{alice}, entity => 'POLICY', entity_id => 99999, follow_up_on => '2026-06-10', note => 'x'); 1 },
   'entry on a missing policy refused');
ok(!eval { PIMS::Diary::add_entry($dbh, $u{alice}, entity => 'CUSTOMER', entity_id => $cust, follow_up_on => '2026-02-30', note => 'x'); 1 },
   'impossible follow-up date refused');
ok(!eval { PIMS::Diary::add_entry($dbh, $u{alice}, entity => 'CUSTOMER', entity_id => $cust, follow_up_on => '2026-06-10', note => ''); 1 },
   'blank note refused');

my $alice_due = PIMS::Diary::due_entries($dbh, $u{alice}, '2026-06-30');
is(scalar @$alice_due, 1, 'users see only their own due entries');
is($alice_due->[0]{username}, 'alice', 'due entry names its owner');
is(scalar @{ PIMS::Diary::due_entries($dbh, $u{alice}, '2026-06-05') }, 0, 'entry not yet due is not listed');
is(scalar @{ PIMS::Diary::due_entries($dbh, $u{admin}, '2026-06-30') }, 2, 'admin sees every due entry');

ok(!eval { PIMS::Diary::complete_entry($dbh, $u{bob}, $d1); 1 }, 'another user cannot complete an entry');
ok(PIMS::Diary::complete_entry($dbh, $u{alice}, $d1), 'owner completes the entry');
is(scalar @{ PIMS::Diary::due_entries($dbh, $u{alice}, '2026-06-30') }, 0, 'completed entry leaves the due list');
ok(!eval { PIMS::Diary::complete_entry($dbh, $u{alice}, $d1); 1 }, 'a done entry cannot be completed again');
ok(PIMS::Diary::complete_entry($dbh, $u{admin}, PIMS::Diary::due_entries($dbh, $u{bob}, '2026-06-30')->[0]{diary_id}),
   'admin may complete any entry');

# ---- Complaints export ----
my $c = PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $cust, summary => 'Late, "urgent" reply',
                                        received_on => '2026-06-01');
PIMS::Complaints::resolve($dbh, $u{admin}, $c->{complaint_id}, 'UPHELD', '2026-06-05');
my $csv = PIMS::Report::complaints_report($dbh, $u{billing});
my @lines = split /\r\n/, $csv;
is($lines[0], 'Complaint,Surname,Received,Due,Status,Resolved', 'complaints CSV header');
is($lines[1], '1,Diary,2026-06-01,2026-06-15,UPHELD,2026-06-05', 'complaints CSV row');
ok($csv =~ /\r\n\z/, 'CSV ends with CRLF');
ok(!eval { PIMS::Report::complaints_report($dbh, { user_id => 9, role => 'NOBODY' }); 1 }, 'unknown role refused');

# ---- Reconciliation export ----
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'1 Export Rd','Testville','EX1 1EX','MASONRY',2000,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-EX-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,12345,'2026-02-01','OPEN')}, undef, $pol);
PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'EXPORT-1',
    [ { policy_no => 'POL-EX-1', amount => '123.45', value_date => '2026-04-01' },
      { policy_no => 'NO-SUCH', amount => '1.00', value_date => '2026-04-02' } ]);
my $rcsv = PIMS::Report::reconciliation_report($dbh, $u{billing}, 'EXPORT-1');
my @rl = split /\r\n/, $rcsv;
is($rl[0], 'Line,Policy,Amount,ValueDate,Status', 'reconciliation CSV header');
is($rl[1], '1,POL-EX-1,123.45,2026-04-01,MATCHED', 'matched line exported');
is($rl[2], '2,NO-SUCH,1.00,2026-04-02,UNMATCHED', 'unmatched line exported');
is(scalar @rl, 3, 'one row per line, no extras');
ok(!eval { PIMS::Report::reconciliation_report($dbh, $u{billing}, ''); 1 }, 'blank batch reference refused');
is(scalar(split /\r\n/, PIMS::Report::reconciliation_report($dbh, $u{billing}, 'NO-BATCH')), 1,
   'unknown batch gives a header only');

$dbh->disconnect;
done_testing();
