#!/usr/bin/perl
# Tests for the reinsurance bordereau (rows, CSV, totals) and claims ageing buckets.
# Throwaway database built from the real schema. Run: perl t/bordereau_ageing.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Claim;
use PIMS::Bordereau;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/bord.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO treaties (reinsurer, share_bp, retention_cents, active) VALUES ('Alpha Re', 5000, 1000000000, 1)});
my $t1 = $dbh->last_insert_id(undef, undef, 'treaties', 'treaty_id');
$dbh->do(q{INSERT INTO treaties (reinsurer, share_bp, retention_cents, active) VALUES ('Beta Re', 3000, 1000000000, 1)});
my $t2 = $dbh->last_insert_id(undef, undef, 'treaties', 'treaty_id');

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Bord','Bea')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
my @pols;
for my $i (1 .. 2) {
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,?,'Testville','BD1 1BD','MASONRY',2000,50000000)}, undef, $cust, "$i Bord Rd");
    my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents, deductible_cents, start_date, end_date)
               VALUES (?,?,?,'BOUND',40000000,120000,50000,'2026-01-01','2026-12-31')}, undef, "POL-BD-$i", $cust, $prop);
    push @pols, $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
$dbh->do(q{INSERT INTO cessions (policy_id, treaty_id, ceded_cents) VALUES (?,?,20000000)}, undef, $pols[0], $t1);
$dbh->do(q{INSERT INTO cessions (policy_id, treaty_id, ceded_cents) VALUES (?,?,5000000)}, undef, $pols[1], $t1);
$dbh->do(q{INSERT INTO cessions (policy_id, treaty_id, ceded_cents) VALUES (?,?,1200000)}, undef, $pols[0], $t2);

# ---- Bordereau ----
my $rows = PIMS::Bordereau::bordereau_rows($dbh, $u{viewer});
is(scalar @$rows, 3, 'bordereau lists every cession');
is($rows->[0]{reinsurer}, 'Alpha Re', 'rows are ordered by reinsurer');
my $only1 = PIMS::Bordereau::bordereau_rows($dbh, $u{viewer}, $t1);
is(scalar @$only1, 2, 'bordereau can be limited to one treaty');
ok(!eval { PIMS::Bordereau::bordereau_rows($dbh, $u{viewer}, 'x; DROP'); 1 }, 'non-numeric treaty id refused');
ok(!eval { PIMS::Bordereau::bordereau_rows($dbh, { user_id => 9, role => 'NOBODY' }); 1 }, 'unknown role refused');

my $csv = PIMS::Bordereau::bordereau_csv($dbh, $u{viewer});
my @lines = split /\r\n/, $csv;
is($lines[0], 'Reinsurer,Treaty,Policy,SumInsured,Ceded', 'bordereau CSV header');
is($lines[1], qq{Alpha Re,$t1,POL-BD-1,"400,000.00","200,000.00"}, 'bordereau CSV quotes amounts that contain a comma');

my $tot = PIMS::Bordereau::totals_by_reinsurer($dbh, $u{viewer});
is(scalar @$tot, 2, 'two reinsurers in the totals');
my ($alpha) = grep { $_->{reinsurer} eq 'Alpha Re' } @$tot;
is($alpha->{ceded_cents}, 25000000, 'Alpha Re total is the sum of its cessions');
my ($beta) = grep { $_->{reinsurer} eq 'Beta Re' } @$tot;
is($beta->{ceded_cents}, 1200000, 'Beta Re total is its single cession');

# ---- Claims ageing ----
my $pol = $pols[0];
my @claim_ids;
for my $d (['2026-02-10', 40000], ['2026-03-01', 90000], ['2026-05-20', 25000], ['2026-01-01', 60000]) {
    my $c = PIMS::Claim::open_claim($dbh, $u{admin}, policy_id => $pol, loss_date => $d->[0], description => "Loss $d->[0]");
    PIMS::Claim::set_reserve($dbh, $u{admin}, $c->{claim_id}, PIMS::Money::format_cents($d->[1]), 'estimate');
    push @claim_ids, $c->{claim_id};
}
my $ageing = PIMS::Bordereau::claims_ageing($dbh, $u{viewer}, '2026-06-01');
is(scalar @$ageing, 4, 'four age buckets are always reported');
is($ageing->[0]{label}, '0-30 days', 'first bucket label');
is($ageing->[0]{count}, 1, 'one claim within 30 days (loss 20 May, 12 days old at 1 June)');
is($ageing->[1]{count}, 0, 'no claim 31-60 days old');
is($ageing->[3]{label}, 'Over 90 days', 'last bucket label');
is($ageing->[3]{count}, 3, 'older claims fall in the over-90 bucket');
is($ageing->[0]{outstanding_cents}, 25000, 'outstanding in a bucket is reserve less paid (reserve 250.00 set in setup)');
my $total_count = 0;
$total_count += $_->{count} for @$ageing;
is($total_count, 4, 'every open claim is in exactly one bucket');
ok(!eval { PIMS::Bordereau::claims_ageing($dbh, $u{viewer}, '2026-02-30'); 1 }, 'impossible as-of date refused');
ok(!eval { PIMS::Bordereau::claims_ageing($dbh, { user_id => 9, role => 'NOBODY' }, '2026-06-01'); 1 }, 'unknown role refused');

$dbh->disconnect;
done_testing();
