#!/usr/bin/perl
# Tests for the portfolio summary: counts by status, bound sum insured and premium totals, an empty
# portfolio giving zeros, the as-of date carried through, a malformed date refused, and access.
# Throwaway database built from the real schema. Run: perl t/summary2.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Summary2;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/sum.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('viewer','viewer','VIEWER',?,?)},
         undef, $salt, $hash);
my $viewer = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'VIEWER' };
my $nobody = { user_id => 0, role => 'NONE' };

# Empty portfolio first.
my $empty = PIMS::Summary2::portfolio($dbh, $viewer, '2026-06-30');
is($empty->{bound_count}, 0, 'an empty portfolio has no bound policies');
is($empty->{bound_sum_insured}, '0.00', 'an empty portfolio has a zero bound sum insured');
is($empty->{bound_premium}, '0.00', 'an empty portfolio has a zero bound premium');
is_deeply($empty->{by_status}, [], 'an empty portfolio lists no statuses');

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Sum','Sam')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'4 Total Way','Sumtown','ST4 4TW','MASONRY',2000,90000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
sub policy {
    my ($no, $status, $sum, $premium) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,?,?,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop, $status, $sum, $premium);
}
policy('SUM-1', 'BOUND', 50000000, 120000);
policy('SUM-2', 'BOUND', 30000000, 80000);
policy('SUM-3', 'QUOTED', 40000000, 90000);
policy('SUM-4', 'CANCELLED', 20000000, 50000);

my $p = PIMS::Summary2::portfolio($dbh, $viewer, '2026-06-30');
is($p->{as_of}, '2026-06-30', 'the as-of date is carried through');
is($p->{bound_count}, 2, 'two bound policies are counted');
is($p->{bound_sum_insured}, '800,000.00', 'bound sum insured totals only bound policies (500k + 300k)');
is($p->{bound_premium}, '2,000.00', 'bound premium totals only bound policies (1,200 + 800)');

my %by = map { $_->{status} => $_->{n} } @{ $p->{by_status} };
is($by{BOUND}, 2, 'status count for bound');
is($by{QUOTED}, 1, 'status count for quoted');
is($by{CANCELLED}, 1, 'status count for cancelled');
is(scalar @{ $p->{by_status} }, 3, 'one row per status present');

eval { PIMS::Summary2::portfolio($dbh, $viewer, '30/06/2026') };
like($@, qr/As-of date must be a date/, 'a non-ISO as-of date is refused');
eval { PIMS::Summary2::portfolio($dbh, $nobody, '2026-06-30') };
like($@, qr/Access denied/, 'a user without report access is refused');

done_testing();
