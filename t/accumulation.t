#!/usr/bin/perl
# Tests for catastrophe accumulation: area extraction, totals per area counting bound policies
# only, over-limit flags, and the headroom check used before binding new cover.
# Throwaway database built from the real schema. Run: perl t/accumulation.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Accumulation;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/acc.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

END { $dbh->disconnect if $dbh }
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['underw', 'UNDERWRITER'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Area','Test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');

# Properties: AB1 (two), M1 (one), plus one property in SW1A.
my %prop;
for my $row (['AB1 2CD', 'Alpha'], ['AB1 9ZZ', 'Beta'], ['M1 1AA', 'Gamma'], ['SW1A 1AA', 'Delta']) {
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,?,'Testville',?,'MASONRY',1990,100000000)}, undef, $cust, $row->[1], $row->[0]);
    $prop{ $row->[1] } = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
}

# Policies: AB1 bound 600m + 500m; M1 bound 200m; SW1A quoted (must be ignored); AB1 cancelled (ignored).
my $n = 0;
for my $p (['Alpha', 'BOUND', 600000000], ['Beta', 'BOUND', 500000000], ['Gamma', 'BOUND', 200000000],
           ['Delta', 'QUOTED', 900000000], ['Beta', 'CANCELLED', 700000000]) {
    $n++;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,?,100000,50000,'2026-01-01','2027-01-01')},
             undef, "ACC-$n", $cust, $prop{ $p->[0] }, $p->[1], $p->[2]);
}

# Area extraction.
is(PIMS::Accumulation::area_of('AB1 2CD'), 'AB1', 'spaced postcode gives its outward code');
is(PIMS::Accumulation::area_of('ab12cd'), 'AB1', 'unspaced lower-case postcode gives its outward code');
is(PIMS::Accumulation::area_of('SW1A 1AA'), 'SW1A', 'four-character outward code is kept whole');
eval { PIMS::Accumulation::area_of('E1') };
like($@, qr/not a full postcode/, 'partial postcode refused');

# Totals: only bound policies count, so SW1A (quoted) is absent and the cancelled 700m is ignored.
my $rows = PIMS::Accumulation::by_area($dbh, $u{admin}, 1000000000);
is(scalar @$rows, 2, 'two areas hold bound cover');
is($rows->[0]{area}, 'AB1', 'largest area first');
is($rows->[0]{policies}, 2, 'AB1 has two bound policies');
is($rows->[0]{sum_insured_cents}, 1100000000, 'AB1 total sums only bound policies');
is($rows->[0]{over_limit}, 1, 'AB1 over the 10m limit is flagged');
is($rows->[1]{area}, 'M1', 'second area is M1');
is($rows->[1]{over_limit}, 0, 'M1 under the limit is not flagged');
ok(!(grep { $_->{area} eq 'SW1A' } @$rows), 'quoted-only area is not reported');

eval { PIMS::Accumulation::by_area($dbh, $u{admin}, 0) };
like($@, qr/positive whole number/, 'zero limit refused');
eval { PIMS::Accumulation::by_area($dbh, $u{viewer}, 1000) };
ok(!$@, 'viewer can read accumulation');

# Headroom before binding: 11,000,000.00 already in AB1; a new 500,000.00 would be 11,500,000.00.
my $h = PIMS::Accumulation::headroom($dbh, $u{underw}, 'AB1 7XX', 50000000, 1000000000);
is($h->{current_cents}, 1100000000, 'headroom reports existing bound cover');
is($h->{after_cents}, 1150000000, 'headroom adds the new sum insured');
is($h->{allowed}, 0, 'binding over the limit is not allowed');

# A small addition within the limit: M1 has 2,000,000.00 bound, adding 1,000.00 is fine.
my $small = PIMS::Accumulation::headroom($dbh, $u{underw}, 'M1 2AA', 100000, 1000000000);
is($small->{allowed}, 1, 'small addition under the limit is allowed');

# A brand-new area has no existing cover.
my $fresh = PIMS::Accumulation::headroom($dbh, $u{underw}, 'EC1A 1BB', 5000000, 1000000000);
is($fresh->{current_cents}, 0, 'new area starts at zero');

eval { PIMS::Accumulation::headroom($dbh, $u{underw}, 'M1 1AA', 0, 1000) };
like($@, qr/must be positive/, 'zero sum insured refused');
eval { PIMS::Accumulation::headroom($dbh, $u{viewer}, 'M1 1AA', 100, 1000) };
like($@, qr/Access denied/, 'viewer cannot test headroom');

done_testing();
