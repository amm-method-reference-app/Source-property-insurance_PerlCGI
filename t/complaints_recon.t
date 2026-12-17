#!/usr/bin/perl
# Tests for complaint deadlines and payment reconciliation.
# Runs on a throwaway database built from the real schema. Run: perl t/complaints_recon.t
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

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/cr.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Recon','Rae')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Other','Oscar')});
my $other = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'8 Recon Rd','Testville','RC8 8RC','MASONRY',2001,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-RC-1',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
           VALUES ('POL-RC-2',?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, $cust, $prop);
my $pol2 = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,50000,'2026-02-01','OPEN')}, undef, $pol);
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,70000,'2026-03-01','OPEN')}, undef, $pol);

# ---- Complaints ----
my $c = PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $cust, summary => 'Slow claim handling',
                                        received_on => '2026-02-20');
is($c->{due_on}, '2026-03-06', 'deadline is 14 days after receipt');
my $c2 = PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $cust, policy_id => $pol,
                                         summary => 'Premium query', received_on => '2026-12-31');
is($c2->{due_on}, '2027-01-14', 'deadline rolls over the year end');
ok(!eval { PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => 99999, summary => 'x', received_on => '2026-01-01'); 1 },
   'unknown customer refused');
ok(!eval { PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $other, policy_id => $pol,
                                           summary => 'x', received_on => '2026-01-01'); 1 },
   'policy of another customer refused');
ok(!eval { PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $cust, summary => '  ', received_on => '2026-01-01'); 1 },
   'blank summary refused');
ok(!eval { PIMS::Complaints::log_complaint($dbh, $u{admin}, customer_id => $cust, summary => 'x', received_on => '2026-13-01'); 1 },
   'impossible receipt date refused');
ok(!eval { PIMS::Complaints::log_complaint($dbh, $u{viewer}, customer_id => $cust, summary => 'x', received_on => '2026-01-01'); 1 },
   'viewer cannot log a complaint');

my $open = PIMS::Complaints::open_complaints($dbh, $u{viewer}, '2026-03-10');
is(scalar @$open, 2, 'both complaints are open');
my ($first) = grep { $_->{complaint_id} == $c->{complaint_id} } @$open;
is($first->{deadline}, 'OVERDUE', 'a complaint past its deadline is overdue');
my ($second) = grep { $_->{complaint_id} == $c2->{complaint_id} } @$open;
is($second->{deadline}, 'ON TIME', 'a complaint before its deadline is on time');

is(PIMS::Complaints::resolve($dbh, $u{admin}, $c->{complaint_id}, 'UPHELD', '2026-03-01'), 'UPHELD', 'resolved on time');
ok(!eval { PIMS::Complaints::resolve($dbh, $u{admin}, $c->{complaint_id}, 'REJECTED', '2026-03-02'); 1 }, 'a resolved complaint cannot be resolved again');
ok(!eval { PIMS::Complaints::resolve($dbh, $u{admin}, $c2->{complaint_id}, 'MAYBE', '2027-01-02'); 1 }, 'unknown outcome refused');
ok(!eval { PIMS::Complaints::resolve($dbh, $u{admin}, $c2->{complaint_id}, 'REJECTED', '2026-01-01'); 1 },
   'resolution before receipt refused');
PIMS::Complaints::resolve($dbh, $u{admin}, $c2->{complaint_id}, 'REJECTED', '2027-01-20');
my $rate = PIMS::Complaints::on_time_rate($dbh, $u{viewer});
is($rate->{resolved}, 2, 'two complaints resolved');
is($rate->{on_time}, 1, 'one of them closed by its deadline');

# ---- Reconciliation ----
my $batch = [
    { policy_no => 'POL-RC-1', amount => '500.00', value_date => '2026-04-01' },   # matches oldest open invoice exactly
    { policy_no => 'POL-RC-1', amount => '123.45', value_date => '2026-04-02' },   # wrong amount for the next invoice
    { policy_no => 'POL-RC-2', amount => '10.00',  value_date => '2026-04-03' },   # no open invoice
    { policy_no => 'POL-NOPE', amount => '10.00',  value_date => '2026-04-04' },   # unknown policy
];
my $r = PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'BANK-2026-04-A', $batch);
is($r->{lines}, 4, 'batch line count');
is($r->{MATCHED}, 1, 'one line matched and recorded');
is($r->{AMOUNT_MISMATCH}, 1, 'one amount mismatch left for a person');
is($r->{NO_OPEN_INVOICE}, 1, 'one line with no open invoice');
is($r->{UNMATCHED}, 1, 'one unknown policy');
my $paid = $dbh->selectrow_array(q{SELECT COUNT(*) FROM payments});
is($paid, 1, 'only the matched line created a payment');
is($dbh->selectrow_array(q{SELECT status FROM invoices WHERE policy_id = ? ORDER BY due_date LIMIT 1}, undef, $pol),
   'PAID', 'the matched invoice is marked paid');
is(scalar @{ PIMS::Reconciliation::exceptions($dbh, $u{viewer}, 'BANK-2026-04-A') }, 3, 'three exceptions listed');
ok(!eval { PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'BANK-2026-04-A', $batch); 1 }, 'the same batch cannot be imported twice');
ok(!eval { PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'bad ref!', $batch); 1 }, 'batch reference with symbols refused');
ok(!eval { PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'BANK-X', []); 1 }, 'empty batch refused');
ok(!eval { PIMS::Reconciliation::import_batch($dbh, $u{billing}, 'BANK-Y', [{ policy_no => 'POL-RC-1', amount => '-5', value_date => '2026-04-01' }]); 1 },
   'negative amount refused');
ok(eval { PIMS::Reconciliation::import_batch($dbh, $u{admin}, 'BANK-Z', [{ policy_no => 'POL-NOPE', amount => '1.00', value_date => '2026-04-05' }]); 1 },
   'admin holds every permission, including billing.pay (by design)');
ok(!eval { PIMS::Reconciliation::import_batch($dbh, $u{viewer}, 'BANK-W', $batch); 1 }, 'viewer refused');

$dbh->disconnect;
done_testing();
