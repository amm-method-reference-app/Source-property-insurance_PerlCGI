#!/usr/bin/perl
# Tests for the cover limit control: policies paid beyond their sum insured and claims paid beyond
# their reserve are reported with the excess, clean records are not, headroom is never negative,
# the summary totals, and access. Breaches are inserted directly to simulate older records.
# Throwaway database built from the real schema. Run: perl t/limits.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Limits;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/lim.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['auditor', 'ADMIN'], ['claims', 'CLAIMS']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}
# ADMIN holds audit.read; CLAIMS holds claim.write but not audit.read.

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Limit','Lou')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'6 Cap Street','Limitville','LM6 6CS','MASONRY',1992,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');

sub policy {
    my ($no, $sum) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,'BOUND',?,100000,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop, $sum);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
sub claim {
    my ($pol, $no, $reserve, $paid) = @_;
    $dbh->do(q{INSERT INTO claims (claim_no, policy_id, loss_date, description, status, reserve_cents, paid_cents)
               VALUES (?,?,'2026-03-01','Synthetic','OPEN',?,?)}, undef, $no, $pol, $reserve, $paid);
    return $dbh->last_insert_id(undef, undef, 'claims', 'claim_id');
}

my $clean = policy('LIM-CLEAN', 10000000);
claim($clean, 'LIM-C1', 2000000, 1500000);
my $over = policy('LIM-OVER', 10000000);
claim($over, 'LIM-O1', 8000000, 7000000);
claim($over, 'LIM-O2', 6000000, 4000000);       # total paid 11,000,000 against 10,000,000
my $exact = policy('LIM-EXACT', 10000000);
claim($exact, 'LIM-E1', 10000000, 10000000);    # paid exactly the sum insured is not a breach
my $noclaims = policy('LIM-NONE', 5000000);

my $rb = policy('LIM-RB', 10000000);
my $res_over = claim($rb, 'LIM-R1', 1000000, 1400000);   # paid beyond reserve

# Policy breaches.
my $pb = PIMS::Limits::policy_breaches($dbh, $u{auditor});
is(scalar @$pb, 1, 'exactly one policy is over its sum insured');
is($pb->[0]{policy_no}, 'LIM-OVER', 'the over-paid policy is named');
is($pb->[0]{paid_cents}, 1100000 * 10, 'total paid across both claims is summed');
is($pb->[0]{excess_cents}, 1000000, 'excess over the sum insured is reported');
ok(!(grep { $_->{policy_no} eq 'LIM-EXACT' } @$pb), 'paid exactly to the sum insured is not a breach');
ok(!(grep { $_->{policy_no} eq 'LIM-CLEAN' } @$pb), 'a policy within its limit is not reported');
ok(!(grep { $_->{policy_no} eq 'LIM-NONE' } @$pb), 'a policy with no claims is not reported');

# Reserve breaches.
my $rv = PIMS::Limits::reserve_breaches($dbh, $u{auditor});
is(scalar @$rv, 1, 'exactly one claim paid beyond its reserve');
is($rv->[0]{claim_no}, 'LIM-R1', 'the claim paid beyond reserve is named');
is($rv->[0]{excess_cents}, 400000, 'excess over reserve is reported');

# Headroom.
is(PIMS::Limits::headroom_cents($dbh, $u{claims}, $clean), 10000000 - 1500000,
   'headroom is the sum insured less paid to date');
is(PIMS::Limits::headroom_cents($dbh, $u{claims}, $over), 0, 'headroom is zero, not negative, when over-paid');
is(PIMS::Limits::headroom_cents($dbh, $u{claims}, $noclaims), 5000000, 'a policy with no claims has full headroom');
eval { PIMS::Limits::headroom_cents($dbh, $u{claims}, 99999) };
like($@, qr/Policy not found/, 'headroom for an unknown policy refused');

# Summary.
my $s = PIMS::Limits::summary($dbh, $u{auditor});
is($s->{policy_breaches}, 1, 'summary counts policy breaches');
is($s->{reserve_breaches}, 1, 'summary counts reserve breaches');
is($s->{total_excess_cents}, 1000000 + 400000, 'summary totals the excess across both kinds');

# Access: the claims user can read headroom but not the breach report.
eval { PIMS::Limits::policy_breaches($dbh, $u{claims}) };
like($@, qr/Access denied/, 'claims user cannot read the breach report');
eval { PIMS::Limits::headroom_cents($dbh, undef, $clean) };
like($@, qr/Not signed in/, 'headroom needs a signed-in user');

done_testing();
