#!/usr/bin/perl
# Tests for administration fees: the default schedule installs once and never overwrites a changed
# price, a charge creates an invoice and a balanced ledger journal together, fees are refused on
# quoted or lapsed policies, unknown codes are refused, and fee income comes from the ledger.
# Throwaway database built from the real schema. Run: perl t/fees.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Fees;
use PIMS::Ledger;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/fees.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['billing', 'BILLING'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Fee','Fran')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'8 Charge Close','Feeton','FE8 8EE','STEEL',2005,60000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
sub policy {
    my ($no, $status) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,50000000,150000,50000,'2026-01-01','2027-01-01')},
             undef, $no, $cust, $prop, $status);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
my $bound = policy('FEE-B', 'BOUND');
my $quoted = policy('FEE-Q', 'QUOTED');
my $cancelled = policy('FEE-C', 'CANCELLED');

# Schedule installs once.
is(PIMS::Fees::install_schedule($dbh, $u{admin}), 3, 'three default fees installed');
is(PIMS::Fees::install_schedule($dbh, $u{admin}), 0, 'a second install adds nothing');
is(PIMS::Fees::fee_amount($dbh, 'DUPLICATE_SCHEDULE'), 150000, 'duplicate schedule fee is 1,500.00');
is(PIMS::Fees::fee_amount($dbh, 'RETURNED_PAYMENT'), 250000, 'returned payment fee is 2,500.00');
eval { PIMS::Fees::fee_amount($dbh, 'NO_SUCH_FEE') };
like($@, qr/Unknown fee code/, 'unknown fee code refused');
eval { PIMS::Fees::install_schedule($dbh, $u{billing}) };
like($@, qr/Access denied/, 'billing cannot change the fee schedule');

# An administrator's price change survives a later install.
$dbh->do(q{UPDATE lookups SET label = '20.00' WHERE category = 'FEE' AND code = 'ENDORSEMENT_ADMIN'});
PIMS::Fees::install_schedule($dbh, $u{admin});
is(PIMS::Fees::fee_amount($dbh, 'ENDORSEMENT_ADMIN'), 2000, 'a changed fee price is not overwritten by re-install');

# Charge on a bound policy: invoice and balanced journal together.
my $inv = PIMS::Fees::charge($dbh, $u{billing}, $bound, 'DUPLICATE_SCHEDULE', '2026-07-01', '2026-06-01');
ok($inv, 'fee charged on a bound policy');
is($dbh->selectrow_array(q{SELECT amount_cents FROM invoices WHERE invoice_id = ?}, undef, $inv), 150000,
   'invoice carries the fee amount');
is(PIMS::Ledger::balance($dbh, $u{admin}, 'FEE_INCOME', '2026-12-31'), -150000, 'fee income posted as a credit');
is(PIMS::Fees::fee_income($dbh, $u{admin}, '2026-12-31'), 150000, 'fee income reported as a positive figure');
my $tb = PIMS::Ledger::trial_balance($dbh, $u{admin}, '2026-12-31');
is($tb->{balanced}, 1, 'the ledger still balances after a fee');

# Cancelled policies may be charged; quoted ones may not.
ok(PIMS::Fees::charge($dbh, $u{billing}, $cancelled, 'RETURNED_PAYMENT', '2026-07-01', '2026-06-02'),
   'fee charged on a cancelled policy');
eval { PIMS::Fees::charge($dbh, $u{billing}, $quoted, 'DUPLICATE_SCHEDULE', '2026-07-01', '2026-06-03') };
like($@, qr/only be charged on a bound or cancelled/, 'fee refused on a quoted policy');
eval { PIMS::Fees::charge($dbh, $u{billing}, 99999, 'DUPLICATE_SCHEDULE', '2026-07-01', '2026-06-03') };
like($@, qr/Policy not found/, 'fee refused for an unknown policy');
eval { PIMS::Fees::charge($dbh, $u{billing}, $bound, 'NO_SUCH_FEE', '2026-07-01', '2026-06-03') };
like($@, qr/Unknown fee code/, 'unknown fee code refused on charge');

# A failed charge leaves neither an invoice nor a journal behind.
my $inv_before = $dbh->selectrow_array('SELECT COUNT(*) FROM invoices');
my $jr_before = $dbh->selectrow_array('SELECT COUNT(*) FROM ledger_journals');
eval { PIMS::Fees::charge($dbh, $u{billing}, $bound, 'DUPLICATE_SCHEDULE', 'not-a-date', '2026-06-03') };
is($dbh->selectrow_array('SELECT COUNT(*) FROM invoices'), $inv_before, 'a refused charge creates no invoice');
is($dbh->selectrow_array('SELECT COUNT(*) FROM ledger_journals'), $jr_before, 'a refused charge creates no journal');

eval { PIMS::Fees::charge($dbh, $u{viewer}, $bound, 'DUPLICATE_SCHEDULE', '2026-07-01', '2026-06-03') };
like($@, qr/Access denied/, 'viewer cannot charge fees');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'fee.charge'}), 2,
   'each charged fee is audited');

done_testing();
