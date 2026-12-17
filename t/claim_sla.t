#!/usr/bin/perl
# Tests for claim service levels: day arithmetic across month and leap-year boundaries, first
# response breaches with and without a touch, settlement breaches for open claims only, target
# bounds, summary counts, and access.
# Throwaway database built from the real schema. Run: perl t/claim_sla.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::ClaimSLA;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/sla.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['claims', 'CLAIMS'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Sla','Test')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'1 SLA Street','Testville','SL1 1AA','MASONRY',1990,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('SLA-1',?,?,'BOUND',40000000,100000,50000,'2026-01-01','2027-01-01')},
         undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

sub claim {
    my ($no, $loss, $status, $settled_at) = @_;
    $dbh->do(q{INSERT INTO claims (claim_no, policy_id, loss_date, description, status, reserve_cents, settled_at)
               VALUES (?,?,?,'Synthetic loss',?,100000,?)}, undef, $no, $pol, $loss, $status, $settled_at);
    return $dbh->last_insert_id(undef, undef, 'claims', 'claim_id');
}
sub touch {
    my ($claim, $when) = @_;
    $dbh->do(q{INSERT INTO claim_activity (claim_id, note, user_id, created_at) VALUES (?,'Contacted insured',?,?)},
             undef, $claim, $u{claims}{user_id}, $when);
}

# Day arithmetic across boundaries.
is(PIMS::ClaimSLA::days_between('2026-03-01', '2026-03-31'), 30, 'thirty days across a month');
is(PIMS::ClaimSLA::days_between('2024-02-28', '2024-03-01'), 2, 'leap day counted');
is(PIMS::ClaimSLA::days_between('2026-12-31', '2027-01-01'), 1, 'across a year boundary');
is(PIMS::ClaimSLA::days_between('2026-03-31', '2026-03-01'), -30, 'earlier end date is negative');
eval { PIMS::ClaimSLA::days_between('2026-13-01', '2026-01-01') };
is($@, '', 'month 13 is accepted by the day counter (callers validate dates first)');

# Claims: A untouched and old (breaches both); B touched in time, settled (no breach); C touched late;
# D open and old but touched in time (settlement breach only); E recent (no breach).
my $A = claim('SLA-A', '2026-05-01', 'OPEN');
my $B = claim('SLA-B', '2026-05-01', 'CLOSED', '2026-05-10');
touch($B, '2026-05-03 09:00:00');
my $C = claim('SLA-C', '2026-05-01', 'OPEN');
touch($C, '2026-05-12 09:00:00');
my $D = claim('SLA-D', '2026-01-01', 'OPEN');
touch($D, '2026-01-02 09:00:00');
my $E = claim('SLA-E', '2026-06-25', 'OPEN');

my $as_of = '2026-06-30';
my $rows = PIMS::ClaimSLA::breaches($dbh, $u{claims}, $as_of);
my %by = map { $_->{claim_no} => $_ } @$rows;

ok($by{'SLA-A'}, 'untouched old claim breaches');
is($by{'SLA-A'}{first_response_breach}, 1, 'untouched claim is a response breach');
is($by{'SLA-A'}{age_days}, 60, 'claim lost 2026-05-01 is 60 days old at 2026-06-30');
is($by{'SLA-A'}{days_over_response}, 55, 'untouched claim is 55 days over the five-day target');
is($by{'SLA-A'}{settle_breach}, 0, 'a 60-day-old open claim is within the 90-day settlement target');

ok(!$by{'SLA-B'}, 'claim touched in time and settled is not reported');

ok($by{'SLA-C'}, 'late first touch is reported');
is($by{'SLA-C'}{first_response_breach}, 1, 'late first touch is a response breach');
is($by{'SLA-C'}{days_over_response}, 6, 'first touch on day 11 is six days over');
is($by{'SLA-C'}{settle_breach}, 0, 'claim under 90 days old has no settlement breach');

ok($by{'SLA-D'}, 'old open claim is reported');
is($by{'SLA-D'}{first_response_breach}, 0, 'timely first touch is not a response breach');
is($by{'SLA-D'}{settle_breach}, 1, 'old open claim is a settlement breach');

ok(!$by{'SLA-E'}, 'recent claim within both targets is not reported');

# Settlement breach only applies to OPEN claims.
my $F = claim('SLA-F', '2026-01-05', 'CLOSED', '2026-02-01');
touch($F, '2026-01-06 09:00:00');
my %after = map { $_->{claim_no} => $_ } @{ PIMS::ClaimSLA::breaches($dbh, $u{claims}, $as_of) };
ok(!$after{'SLA-F'}, 'closed claim is never a settlement breach');

# Targets change the result.
my $loose = PIMS::ClaimSLA::breaches($dbh, $u{claims}, $as_of, first_response_days => 60, settle_days => 365);
is(scalar @$loose, 0, 'generous targets remove every breach');

# Claims after the as-of date are excluded.
my %early = map { $_->{claim_no} => $_ } @{ PIMS::ClaimSLA::breaches($dbh, $u{claims}, '2026-05-20') };
ok(!$early{'SLA-E'}, 'a claim not yet lost by the as-of date is excluded');

# Summary.
my $s = PIMS::ClaimSLA::summary($dbh, $u{claims}, $as_of);
is($s->{response_breaches}, 2, 'two response breaches (A untouched, C touched late)');
is($s->{settle_breaches}, 1, 'one settlement breach (D, open 180 days)');
is($s->{worst_claim}, 'SLA-D', 'the oldest breach is the 2026-01-01 claim');
is($s->{total}, scalar @$rows, 'total equals the breach rows');

# Bounds and access.
eval { PIMS::ClaimSLA::breaches($dbh, $u{claims}, $as_of, first_response_days => 0) };
like($@, qr/between 1 and 365/, 'zero response target refused');
eval { PIMS::ClaimSLA::breaches($dbh, $u{viewer}, $as_of) };
like($@, qr/Access denied/, 'viewer cannot read claim service levels');

done_testing();
