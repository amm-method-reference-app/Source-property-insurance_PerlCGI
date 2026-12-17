#!/usr/bin/perl
# Tests for lump-sum payment allocation: oldest invoices settled first, partial last piece, refusal
# over the total owed, a customer with nothing open, atomic failure, and access. Pure planning is
# tested without a database; allocation is tested against the real schema.
# Run: perl t/allocation.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Allocation;

# Pure planning.
my $invs = [ { invoice_id => 1, owed_cents => 5000 }, { invoice_id => 2, owed_cents => 3000 } ];
my $p = PIMS::Allocation::plan($invs, 6000);
is_deeply([ map { [ $_->{invoice_id}, $_->{amount_cents} ] } @{ $p->{pieces} } ], [ [1, 5000], [2, 1000] ],
          'the first invoice is paid in full, the rest goes to the second');
is($p->{unallocated_cents}, 0, 'nothing is left over when the amount fits');
my $small = PIMS::Allocation::plan($invs, 2000);
is_deeply([ map { [ $_->{invoice_id}, $_->{amount_cents} ] } @{ $small->{pieces} } ], [ [1, 2000] ],
          'a small amount pays only the oldest invoice');
eval { PIMS::Allocation::plan($invs, 0) };
like($@, qr/positive whole number/, 'a zero amount is refused in planning');

# Database cases.
my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/alloc.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

sub customer {
    my ($last) = @_;
    $dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES (?,'Pay')}, undef, $last);
    return $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
}
sub policy {
    my ($cust, $no) = @_;
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,'2 Pay Road','Payton','PY2 2PR','FRAME',1990,30000000)}, undef, $cust);
    my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,'BOUND',30000000,80000,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
sub invoice {
    my ($pol, $amount, $due) = @_;
    $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date) VALUES (?,?,?)}, undef, $pol, $amount, $due);
    return $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
}

my $cust = customer('Multi');
my $pol_a = policy($cust, 'ALLOC-A');
my $pol_b = policy($cust, 'ALLOC-B');
my $old = invoice($pol_b, 20000, '2026-01-15');   # oldest, though on a different policy
my $mid = invoice($pol_a, 30000, '2026-02-15');
my $new = invoice($pol_a, 10000, '2026-03-15');

my $open = PIMS::Allocation::open_invoices($dbh, $u{billing}, $cust);
is_deeply([ map { $_->{invoice_id} } @$open ], [ $old, $mid, $new ],
          'open invoices are listed oldest first across the customer\'s policies');

# Allocate 300.00 against 600.00 owed: oldest (200.00) paid, next (100.00) part-paid.
my $r = PIMS::Allocation::allocate($dbh, $u{billing}, $cust, '300.00');
is($r->{total_cents}, 30000, 'allocation total is the amount given');
is($dbh->selectrow_array(q{SELECT status FROM invoices WHERE invoice_id = ?}, undef, $old), 'PAID',
   'the oldest invoice is fully paid');
is($dbh->selectrow_array(q{SELECT status FROM invoices WHERE invoice_id = ?}, undef, $mid), 'OPEN',
   'the next invoice is only part-paid, so it stays open');
is($dbh->selectrow_array(q{SELECT SUM(amount_cents) FROM payments WHERE invoice_id = ?}, undef, $mid), 10000,
   'the part-payment on the second invoice is 100.00');

# Refused over the remaining total owed (300.00 left); nothing is recorded.
my $before = $dbh->selectrow_array('SELECT COUNT(*) FROM payments');
eval { PIMS::Allocation::allocate($dbh, $u{billing}, $cust, '400.00') };
like($@, qr/more than the total owed of 300\.00/, 'an amount over the total owed is refused');
is($dbh->selectrow_array('SELECT COUNT(*) FROM payments'), $before, 'a refused allocation records no payments');

# Clearing everything exactly.
PIMS::Allocation::allocate($dbh, $u{billing}, $cust, '300.00');
my $none = PIMS::Allocation::open_invoices($dbh, $u{billing}, $cust);
is(scalar @$none, 0, 'after the full amount is allocated, nothing is open');
eval { PIMS::Allocation::allocate($dbh, $u{billing}, $cust, '1.00') };
like($@, qr/no open invoices/, 'allocating to a customer with nothing open is refused');

# Access.
my $cust2 = customer('Viewer');
policy($cust2, 'ALLOC-V');
eval { PIMS::Allocation::allocate($dbh, $u{viewer}, $cust2, '1.00') };
like($@, qr/Access denied/, 'viewer cannot allocate payments');

done_testing();
