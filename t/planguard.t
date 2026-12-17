#!/usr/bin/perl
# Tests for the instalment plan guard: a clean policy is allowed, a policy within the late limit is
# allowed with a note, a policy beyond the limit is refused with the reason, the limit boundary is
# inclusive, paid invoices do not count, and require_allowed dies when refused.
# Throwaway database built from the real schema. Run: perl t/planguard.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::PlanGuard;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/guard.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('billing','billing','BILLING',?,?)},
         undef, $salt, $hash);
my $billing = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'BILLING' };
my $viewer = { user_id => 99, role => 'VIEWER' };

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Guard','Gill')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'7 Plan Place','Guardton','GD7 7PP','FRAME',1988,40000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
sub policy {
    my ($no) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,'BOUND',40000000,120000,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
sub invoice {
    my ($pol, $due, $status) = @_;
    $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,10000,?,?)},
             undef, $pol, $due, $status);
}

my $clean = policy('GRD-CLEAN');
my $late_ok = policy('GRD-OK');
my $late_bad = policy('GRD-BAD');
my $paid_only = policy('GRD-PAID');

invoice($late_ok, '2026-06-01', 'OPEN');        # 2026-06-30 as-of: 29 days late
invoice($late_bad, '2026-05-01', 'OPEN');       # 60 days late
invoice($paid_only, '2026-01-01', 'PAID');      # old but paid

my $as_of = '2026-06-30';

my $c = PIMS::PlanGuard::check($dbh, $billing, $clean, $as_of);
is($c->{allowed}, 1, 'a policy with no invoices is allowed');
is($c->{days_late}, 0, 'no invoices means zero days late');
like($c->{reason}, qr/no overdue invoices/, 'clean reason says so');

my $ok = PIMS::PlanGuard::check($dbh, $billing, $late_ok, $as_of);
is($ok->{allowed}, 1, 'a policy 29 days late is allowed under the default 30-day limit');
is($ok->{days_late}, 29, 'days late is counted from the due date');
is($ok->{open_invoices}, 1, 'open overdue invoices are counted');

my $bad = PIMS::PlanGuard::check($dbh, $billing, $late_bad, $as_of);
is($bad->{allowed}, 0, 'a policy 60 days late is refused');
is($bad->{days_late}, 60, 'refused policy reports its days late');
like($bad->{reason}, qr/collections decision is needed/, 'refusal explains a collections decision is needed');

my $paid = PIMS::PlanGuard::check($dbh, $billing, $paid_only, $as_of);
is($paid->{allowed}, 1, 'a paid invoice never blocks a plan, however old');
is($paid->{open_invoices}, 0, 'paid invoices are not counted as open');

# The limit is inclusive: exactly 30 days late is allowed, 31 is refused.
my $edge = policy('GRD-EDGE');
invoice($edge, '2026-05-31', 'OPEN');           # 30 days late on 2026-06-30
is(PIMS::PlanGuard::check($dbh, $billing, $edge, $as_of)->{allowed}, 1, 'exactly the limit is allowed');
my $over = PIMS::PlanGuard::check($dbh, $billing, $edge, $as_of, 29);
is($over->{allowed}, 0, 'one day over a 29-day limit is refused');

# A tighter configured limit changes the decision.
is(PIMS::PlanGuard::check($dbh, $billing, $late_ok, $as_of, 10)->{allowed}, 0,
   'a 10-day limit refuses a policy 29 days late');

# require_allowed dies on refusal and returns the result when allowed.
eval { PIMS::PlanGuard::require_allowed($dbh, $billing, $late_bad, $as_of) };
like($@, qr/collections decision is needed/, 'require_allowed dies with the reason');
is(PIMS::PlanGuard::require_allowed($dbh, $billing, $clean, $as_of)->{allowed}, 1,
   'require_allowed returns the result when allowed');

# Validation and access.
eval { PIMS::PlanGuard::check($dbh, $billing, $clean, $as_of, -1) };
like($@, qr/Maximum days late must be a whole number/, 'a negative limit is refused');
eval { PIMS::PlanGuard::check($dbh, $billing, $clean, $as_of, 9999) };
like($@, qr/between 0 and 3650/, 'a limit above the 3650-day bound is refused');
eval { PIMS::PlanGuard::check($dbh, $billing, $clean, 'yesterday') };
like($@, qr/As-of date must be a date/, 'a bad as-of date is refused');
eval { PIMS::PlanGuard::check($dbh, $viewer, $clean, $as_of) };
like($@, qr/Access denied/, 'viewer cannot run the plan check');

# Wiring: the instalment plan itself must refuse a policy that is 60 days behind, and must not
# create any invoices when it does.
require PIMS::Extras;
my $behind = policy('GRD-PLAN');
invoice($behind, '2026-05-01', 'OPEN');
my $before = $dbh->selectrow_array(q{SELECT COUNT(*) FROM invoices WHERE policy_id = ?}, undef, $behind);
eval { PIMS::Extras::create_instalment_plan($dbh, $billing, $behind, '1200.00', 4, '2026-06-30') };
like($@, qr/collections decision is needed/, 'a plan on a 60-day-late policy is refused');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM invoices WHERE policy_id = ?}, undef, $behind), $before,
   'a refused plan creates no invoices');

my $fresh = policy('GRD-PLAN2');
my $ids = PIMS::Extras::create_instalment_plan($dbh, $billing, $fresh, '1200.00', 4, '2026-07-01');
is(scalar @$ids, 4, 'a plan on a policy with no overdue invoices is created');

done_testing();
