#!/usr/bin/perl
# Tests for customer segmentation: rule precedence, every customer placed exactly once, only bound
# premium counted, quoted policies ignored, claims counted across all policies, summary totals,
# single-customer view, and access.
# Throwaway database built from the real schema. Run: perl t/segments.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Segments;

# Pure rule precedence first.
is(PIMS::Segments::segment_for({ policies => 1, premium_cents => 300000, claims => 3 }), 'HIGH_CLAIMS',
   'three claims beats a high premium');
is(PIMS::Segments::segment_for({ policies => 1, premium_cents => 300000, claims => 0 }), 'PREMIUM_HIGH',
   'high premium with no claims is premium-high');
is(PIMS::Segments::segment_for({ policies => 2, premium_cents => 100, claims => 1 }), 'CLAIMS_ONCE',
   'one claim is claims-once');
is(PIMS::Segments::segment_for({ policies => 1, premium_cents => 100, claims => 0 }), 'STANDARD',
   'ordinary bound policy is standard');
is(PIMS::Segments::segment_for({ policies => 0, premium_cents => 0, claims => 0 }), 'NO_POLICY',
   'customer with no bound policy is no-policy');
is(PIMS::Segments::segment_for({ policies => 0, premium_cents => 0, claims => 2 }), 'CLAIMS_ONCE',
   'claims on a lapsed-only history still count');
is(PIMS::Segments::segment_for({ policies => 1, premium_cents => 299999, claims => 0 }), 'STANDARD',
   'premium one cent under the high threshold is standard');

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/seg.db", '', '', { RaiseError => 1, PrintError => 0 });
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

my $pcount = 0;
sub customer { $dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES (?,?)}, undef, $_[0], $_[1]);
               return $dbh->last_insert_id(undef, undef, 'customers', 'customer_id') }
sub property {
    my ($cust) = @_;
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,'9 Seg Row','Segtown','SG1 1AA','FRAME',1980,60000000)}, undef, $cust);
    return $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
}
sub policy {
    my ($cust, $status, $premium) = @_;
    $pcount++;
    my $prop = property($cust);
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,50000000,?,50000,'2026-01-01','2027-01-01')},
             undef, "SEG-$pcount", $cust, $prop, $status, $premium);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
sub claim {
    my ($pol, $n) = @_;
    for my $i (1 .. $n) {
        $dbh->do(q{INSERT INTO claims (claim_no, policy_id, loss_date, description, status, reserve_cents)
                   VALUES (?,?,'2026-02-01','Synthetic','OPEN',0)}, undef, "SEG-C$pol-$i", $pol);
    }
}

my $c_high_claims = customer('Frequent', 'Fay');
claim(policy($c_high_claims, 'BOUND', 100000), 3);

my $c_premium = customer('Premium', 'Pete');
policy($c_premium, 'BOUND', 400000);

my $c_once = customer('Once', 'Olu');
claim(policy($c_once, 'BOUND', 90000), 1);

my $c_standard = customer('Steady', 'Sam');
policy($c_standard, 'BOUND', 120000);

my $c_none = customer('Nobody', 'Nia');

# Quote-only customer: a QUOTED policy must not count as a bound policy.
my $c_quote = customer('Quoter', 'Qi');
policy($c_quote, 'QUOTED', 250000);

# Lapsed-only customer with a claim: claims still count, no bound policy.
my $c_lapsed = customer('Lapsed', 'Lu');
claim(policy($c_lapsed, 'LAPSED', 80000), 2);

my $sum = PIMS::Segments::summary($dbh, $viewer);
my %by = map { $_->{segment} => $_ } @$sum;
is($by{HIGH_CLAIMS}{customers}, 1, 'one customer in high claims');
is($by{PREMIUM_HIGH}{customers}, 1, 'one customer in premium-high');
is($by{PREMIUM_HIGH}{premium_cents}, 400000, 'premium-high carries its bound premium');
is($by{CLAIMS_ONCE}{customers}, 2, 'two customers in claims-once (one bound, one lapsed with claims)');
is($by{STANDARD}{customers}, 1, 'one standard customer');
is($by{NO_POLICY}{customers}, 2, 'no-policy holds the empty customer and the quote-only customer');

my $total = 0;
$total += $_->{customers} for @$sum;
is($total, 7, 'every customer is placed in exactly one segment');
is(scalar @$sum, 5, 'summary lists all five segments in rule order');
is($sum->[0]{segment}, 'HIGH_CLAIMS', 'first summary row is the highest rule');

my $one = PIMS::Segments::for_customer($dbh, $viewer, $c_quote);
is($one->{segment}, 'NO_POLICY', 'quote-only customer is no-policy, not premium-high');
is($one->{policies}, 0, 'quoted policy is not counted as bound');
my $lapsed = PIMS::Segments::for_customer($dbh, $viewer, $c_lapsed);
is($lapsed->{claims}, 2, 'lapsed customer claims still counted');
eval { PIMS::Segments::for_customer($dbh, $viewer, 99999) };
like($@, qr/Customer not found/, 'unknown customer refused');

eval { PIMS::Segments::summary($dbh, $nobody) };
like($@, qr/Access denied/, 'user without report access refused');

done_testing();
